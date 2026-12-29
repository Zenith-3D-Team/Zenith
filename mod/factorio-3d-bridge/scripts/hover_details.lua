-- Per-entity hover detail helpers (`hinfo` additive fields) for the optional Tooltips add-on
-- and compact cursor cards. Read-only: never touches `storage`, uses zero-closure pcall helpers,
-- and caps every list read to keep hover UPS overhead negligible.

local M = {}

local function raw_get(obj, field)
  return obj[field]
end

local function raw_call0(obj, method)
  return obj[method]()
end

local function raw_call1(obj, method, arg)
  return obj[method](arg)
end

local function raw_call2(obj, method, a, b)
  return obj[method](a, b)
end

local function try_field(obj, field)
  if obj == nil then
    return nil
  end
  local ok, v = pcall(raw_get, obj, field)
  if ok then
    return v
  end
  return nil
end

local function try_call0(obj, method)
  if obj == nil then
    return nil
  end
  local ok, v = pcall(raw_call0, obj, method)
  if ok then
    return v
  end
  return nil
end

local function try_call1(obj, method, arg)
  if obj == nil then
    return nil
  end
  local ok, v = pcall(raw_call1, obj, method, arg)
  if ok then
    return v
  end
  return nil
end

local function try_call2(obj, method, a, b)
  if obj == nil then
    return nil
  end
  local ok, v = pcall(raw_call2, obj, method, a, b)
  if ok then
    return v
  end
  return nil
end

local function round(v)
  return math.floor(v + 0.5)
end

local function quality_name(q)
  if type(q) == "string" then
    return q ~= "normal" and q or nil
  end
  local name = q and try_field(q, "name")
  if type(name) == "string" and name ~= "" and name ~= "normal" then
    return name
  end
  return nil
end

local function sig_id_name(sig)
  if type(sig) ~= "table" and type(sig) ~= "userdata" then
    return nil
  end
  local n = try_field(sig, "name")
  if type(n) == "string" and n ~= "" then
    return n
  end
  return nil
end

-- `sg`'s [type, quality? (not normal)] of a signal (its type is nil for an item).
local function sig_kind(sig)
  return { tostring(try_field(sig, "type") or "item"), quality_name(try_field(sig, "quality")) }
end

-- A signal's name into out[key], what else it is into out.sg[key]. True when there is one.
local function put_signal(out, key, sig)
  local name = sig_id_name(sig)
  if not name then
    return false
  end
  out[key] = name
  out.sg = out.sg or {}
  out.sg[key] = sig_kind(sig)
  return true
end

local function invert_define(tbl)
  local out = {}
  if type(tbl) == "table" then
    for k, v in pairs(tbl) do
      if type(v) == "number" and type(k) == "string" then
        out[v] = k
      end
    end
  end
  return out
end

local rocket_status_names = nil
local signal_state_names = nil
local chain_state_names = nil
local plat_state_names = nil

local function ensure_names()
  if not rocket_status_names then
    rocket_status_names = invert_define(try_field(defines, "rocket_silo_status"))
  end
  if not signal_state_names then
    signal_state_names = invert_define(try_field(defines, "signal_state"))
  end
  if not chain_state_names then
    chain_state_names = invert_define(try_field(defines, "chain_signal_state"))
  end
  if not plat_state_names then
    plat_state_names = invert_define(try_field(defines, "space_platform_state"))
  end
end

local SLOT_INV_NAMES = {
  container = { "chest" },
  ["logistic-container"] = { "chest" },
  ["linked-container"] = { "chest" },
  ["infinity-container"] = { "chest" },
  ["cargo-wagon"] = { "cargo_wagon" },
  ["cargo-landing-pad"] = { "cargo_landing_pad_main" },
  ["space-platform-hub"] = { "hub_main" },
  car = { "car_trunk" },
  ["spider-vehicle"] = { "spider_trunk" },
}

local function define_of(names)
  local inv_defs = try_field(defines, "inventory")
  if type(inv_defs) ~= "table" then
    return nil
  end
  for i = 1, #names do
    local idx = inv_defs[names[i]]
    if idx then
      return idx
    end
  end
  return nil
end

local function slot_fill(inv)
  if not inv then
    return nil
  end
  local ok_len, total = pcall(function() return #inv end)
  if not ok_len or type(total) ~= "number" or total <= 0 then
    return nil
  end
  local usable = total
  if try_call0(inv, "supports_bar") then
    local bar = try_call0(inv, "get_bar")
    if type(bar) == "number" and bar >= 1 and bar <= total then
      usable = bar - 1
    end
  end
  local empty = try_call2(inv, "count_empty_stacks", true, false)
  if type(empty) ~= "number" then
    empty = try_call0(inv, "count_empty_stacks")
  end
  if type(empty) ~= "number" then
    return nil
  end
  local used = math.max(0, math.min(total, usable - empty))
  if usable ~= total then
    return { used, usable, total }
  end
  return { used, total, total }
end

local function compact_cond(c)
  if not c then
    return nil
  end
  local out = {}
  put_signal(out, "s1", try_field(c, "first_signal"))
  local cmp = try_field(c, "comparator")
  if type(cmp) == "string" and cmp ~= "" then
    out.cmp = cmp
  end
  if not put_signal(out, "s2", try_field(c, "second_signal")) then
    local cv = try_field(c, "constant")
    if type(cv) == "number" then
      out.c = math.floor(cv)
    end
  end
  local ful = try_field(c, "fulfilled")
  if type(ful) == "boolean" then
    out.ok = ful and 1 or 0
  end
  if next(out) then
    return out
  end
  return nil
end

local function fill_crafter(msg, e)
  local ok, _, rqual = pcall(raw_call0, e, "get_recipe")
  if not ok or not rqual then
    if e.type == "furnace" then
      local prev = try_field(e, "previous_recipe")
      rqual = prev and try_field(prev, "quality")
    end
  end
  local qn = quality_name(rqual)
  if qn then
    msg.recq = qn
  end
end

local function fill_rocket_silo(msg, e, proto)
  ensure_names()
  local parts = try_field(e, "rocket_parts")
  local need = proto and try_field(proto, "rocket_parts_required")
  if type(parts) ~= "number" or type(need) ~= "number" or need <= 0 then
    return
  end
  local rk = {
    p = math.max(0, math.floor(parts)),
    n = math.max(1, math.floor(need)),
  }
  local st = try_field(e, "rocket_silo_status")
  if type(st) == "number" and rocket_status_names[st] then
    rk.s = rocket_status_names[st]
  end
  local auto = try_field(e, "send_to_orbit_automatically")
  if type(auto) == "boolean" then
    rk.a = auto and 1 or 0
  end
  local rinv_idx = define_of({ "rocket_silo_rocket" })
  local rinv = rinv_idx and try_call1(e, "get_inventory", rinv_idx)
  if rinv then
    local used_g = 0
    local ok_len, nslots = pcall(function() return #rinv end)
    if ok_len and type(nslots) == "number" then
      for i = 1, math.min(nslots, 40) do
        local stck = rinv[i]
        if stck and try_field(stck, "valid_for_read") then
          local cnt = try_field(stck, "count") or 0
          local sp = try_field(stck, "prototype")
          local w = sp and try_field(sp, "weight") or 0
          if type(w) == "number" and type(cnt) == "number" then
            used_g = used_g + math.floor(cnt * w)
          end
        end
      end
    end
    local lift = 1000000
    local uc = try_field(prototypes, "utility_constants")
    local lw = uc and try_field(uc, "default_rocket_lift_weight")
    if type(lw) == "number" and lw > 0 then
      lift = math.floor(lw)
    end
    if used_g > 0 then
      rk.w = used_g
      rk.l = lift
    end
  end
  msg.rk = rk
end

local function fill_mining_drill(msg, e, proto)
  local target = try_field(e, "mining_target")
  if not (target and try_field(target, "valid")) then
    return
  end
  local tproto = try_field(target, "prototype")
  local inf = tproto and try_field(tproto, "infinite_resource")
  local tamt = try_field(target, "amount")
  local md = {}
  if inf then
    local norm = tproto and try_field(tproto, "normal_resource_amount")
    if type(norm) == "number" and norm > 0 and type(tamt) == "number" then
      md.y = math.max(0, round(tamt / norm * 100))
    end
    if type(tamt) == "number" then
      md.a = math.max(0, math.floor(tamt))
    end
  else
    local total = type(tamt) == "number" and math.floor(tamt) or 0
    local rad = (proto and try_call1(proto, "get_mining_drill_radius", try_field(e, "quality")))
      or (proto and try_field(proto, "mining_drill_radius"))
    local surf = try_field(e, "surface")
    local pos = try_field(e, "position")
    if surf and pos and type(rad) == "number" and rad > 0 then
      local box = {
        { pos.x - rad, pos.y - rad },
        { pos.x + rad, pos.y + rad },
      }
      local ok_f, ents = pcall(raw_call1, surf, "find_entities_filtered", {
        area = box,
        type = "resource",
        name = try_field(target, "name"),
        limit = 256,
      })
      if ok_f and type(ents) == "table" and #ents > 0 then
        local sum = 0
        for i = 1, #ents do
          local a = try_field(ents[i], "amount")
          if type(a) == "number" then
            sum = sum + math.floor(a)
          end
        end
        if sum > 0 then
          total = sum
        end
      end
    end
    md.a = math.max(0, total)
  end
  local dr = proto and try_field(proto, "resource_drain_rate_percent")
  if type(dr) == "number" then
    local q = try_field(e, "quality")
    local qmul = q and try_field(q, "mining_drill_resource_drain_multiplier")
    local eff = type(qmul) == "number" and round(dr * qmul) or math.floor(dr)
    if eff > 0 and eff < 100 then
      md.dr = eff
    end
  end
  if next(md) then
    msg.md = md
  end
end

local function fill_ag_tower(msg, e)
  local owned = try_field(e, "owned_plants")
  if type(owned) ~= "table" then
    return
  end
  local n = #owned
  if n == 0 then
    msg.ag = { p = 0, r = 0, g = 0 }
    return
  end
  local tick = game and game.tick or 0
  local ready, sum_g, pname = 0, 0, nil
  for i = 1, math.min(n, 64) do
    local plant = owned[i]
    if plant and try_field(plant, "valid") then
      if not pname then
        pname = try_field(plant, "name")
      end
      local grown = try_field(plant, "tick_grown")
      local pproto = try_field(plant, "prototype")
      local gticks = pproto and try_field(pproto, "growth_ticks")
      if type(grown) == "number" and grown <= tick then
        ready = ready + 1
        sum_g = sum_g + 1
      elseif type(grown) == "number" and type(gticks) == "number" and gticks > 0 then
        local frac = math.max(0, math.min(1, 1 - (grown - tick) / gticks))
        sum_g = sum_g + frac
      end
    end
  end
  local ag = { p = n, r = ready, g = round(sum_g / math.min(n, 64) * 1000) }
  if type(pname) == "string" and pname ~= "" then
    ag.n = pname
  end
  msg.ag = ag
end

local function fill_asteroid_collector(msg, e, proto)
  local idx = define_of({ "asteroid_collector_output" })
  local inv = idx and try_call1(e, "get_inventory", idx)
  local used, cap = 0, 0
  if inv then
    local u = try_call0(inv, "get_item_count")
    if type(u) == "number" then
      used = math.max(0, math.floor(u))
    end
    local ok_len, c = pcall(function() return #inv end)
    if ok_len and type(c) == "number" then
      cap = math.max(0, math.floor(c))
    end
  end
  local arms = 0
  local base = proto and try_field(proto, "arm_count_base")
  if type(base) == "number" then
    arms = math.floor(base)
    local q = try_field(e, "quality")
    local lvl = q and try_field(q, "level") or 0
    local scale = proto and try_field(proto, "arm_count_quality_scaling") or 0
    if type(lvl) == "number" and type(scale) == "number" then
      arms = arms + math.floor(lvl * scale)
    end
  end
  local ac = { u = used, c = cap, a = arms }
  local flt = {}
  for i = 1, 8 do
    local f = try_call1(e, "get_filter", i)
    local fname = type(f) == "table" and f.name or (type(f) == "string" and f or nil)
    if type(fname) == "string" and fname ~= "" then
      flt[#flt + 1] = fname
    end
  end
  if #flt > 0 then
    ac.f = flt
  end
  msg.ac = ac
end

local function fill_electric_pole(msg, e)
  local net = try_field(e, "electric_network")
  if not net then
    return
  end
  if try_field(net, "object_name") == "LuaElectricSubNetwork" then
    local parent = try_field(net, "parent_network")
    if parent then
      net = parent
    end
  end
  local f = try_field(net, "flow_last_tick")
  if not f then
    return
  end
  local sat = tonumber(try_field(f, "consumption_satisfaction")) or 0
  local max_dem = tonumber(try_field(f, "maximum_consumption")) or 0
  local max_prod = tonumber(try_field(f, "maximum_production")) or 0
  local prod_sat = tonumber(try_field(f, "production_satisfaction")) or 0
  local ae = tonumber(try_field(f, "accumulator_energy")) or 0
  local ac = tonumber(try_field(f, "accumulator_capacity")) or 0
  msg.en = {
    sat = math.max(0, math.min(1000, round(sat * 1000))),
    dem = math.max(0, round(max_dem * 60)),
    prod = math.max(0, round(max_prod * 60 * prod_sat)),
    cap = math.max(0, round(max_prod * 60)),
    ae = math.max(0, round(ae)),
    ac = math.max(0, round(ac)),
  }
end

local function fill_platform(msg, e)
  local surf = try_field(e, "surface")
  local p = surf and try_field(surf, "platform")
  if not p then
    return
  end
  ensure_names()
  local plat = {}
  local st = try_field(p, "state")
  if type(st) == "number" and plat_state_names[st] then
    plat.st = plat_state_names[st]
  end
  local loc = try_field(p, "space_location")
  local loc_name = loc and try_field(loc, "name")
  if type(loc_name) == "string" and loc_name ~= "" then
    plat.loc = loc_name
  end
  local conn = try_field(p, "space_connection")
  if conn then
    local to_loc = try_field(conn, "to")
    local to_name = to_loc and try_field(to_loc, "name")
    if type(to_name) == "string" and to_name ~= "" then
      plat.to = to_name
    end
  end
  local dist = try_field(p, "distance")
  if type(dist) == "number" then
    plat.d = math.max(0, math.min(1000, round(dist * 1000)))
  end
  local sp = try_field(p, "speed")
  if type(sp) == "number" and sp > 0 then
    plat.sp = round(sp * 60)
  end
  if next(plat) then
    msg.plat = plat
  end
end

local function fill_radar(msg, e, proto)
  local q = try_field(e, "quality")
  local nr = (proto and try_call1(proto, "get_max_distance_of_nearby_sector_revealed", q))
    or (proto and try_field(proto, "max_distance_of_nearby_sector_revealed")) or 0
  local sr = (proto and try_call1(proto, "get_max_distance_of_sector_revealed", q))
    or (proto and try_field(proto, "max_distance_of_sector_revealed")) or 0
  local rad = { nr = math.max(0, math.floor(nr)), sr = math.max(0, math.floor(sr)) }
  local b = try_call0(e, "get_control_behavior")
  local ch = b and sig_id_name(try_field(b, "universe_channel"))
  if ch then
    rad.ch = ch
  end
  msg.rad = rad
  local prog = try_field(e, "radar_scan_progress")
  if type(prog) == "number" then
    msg.pr = math.max(0, math.min(1000, round(prog * 1000)))
    local eps = proto and try_field(proto, "energy_per_sector")
    local usage = (proto and try_call1(proto, "get_max_energy_usage", q))
      or (proto and try_field(proto, "energy_usage"))
    if type(eps) == "number" and eps > 0 and type(usage) == "number" and usage > 0 then
      local ms = round(eps / (usage * 60) * 1000)
      if ms > 0 then
        msg.ms = ms
        msg.ps = math.max(0, round(1000000 / ms))
      end
    end
  end
end

local function fill_turret(msg, e)
  local tur = {}
  local pt = try_field(e, "priority_targets")
  if type(pt) == "table" and #pt > 0 then
    local list = {}
    for i = 1, math.min(#pt, 4) do
      local entry = pt[i]
      local name = type(entry) == "string" and entry or try_field(entry, "name")
      if type(name) == "string" and name ~= "" then
        list[#list + 1] = name
      end
    end
    if #list > 0 then
      tur.pt = list
    end
  end
  if try_field(e, "ignore_unprioritised_targets") == true then
    tur.ign = 1
  end
  if e.type == "artillery-turret" or e.type == "artillery-wagon" then
    local auto = try_field(e, "artillery_auto_targeting")
    if type(auto) == "boolean" then
      tur.auto = auto and 1 or 0
    end
    local idx = define_of({ e.type == "artillery-turret" and "artillery_turret_ammo" or "artillery_wagon_ammo" })
    local inv = idx and try_call1(e, "get_inventory", idx)
    if inv then
      local ok_len, slots = pcall(function() return #inv end)
      if ok_len and type(slots) == "number" and slots > 0 then
        tur.cap = math.floor(slots)
      end
    end
  elseif e.type == "ammo-turret" then
    local idx = define_of({ "turret_ammo" })
    local inv = idx and try_call1(e, "get_inventory", idx)
    if inv then
      local ok_len, slots = pcall(function() return #inv end)
      if ok_len and type(slots) == "number" and slots > 0 then
        tur.cap = math.floor(slots)
      end
    end
  end
  if next(tur) then
    msg.tur = tur
  end
end

local function fill_combinator(msg, e)
  local b = try_call0(e, "get_control_behavior")
  if not b then
    return
  end
  local etype = e.type
  if etype == "arithmetic-combinator" then
    local p = try_field(b, "parameters")
    if not p then
      return
    end
    local cb = { k = "a", op = tostring(try_field(p, "operation") or "+") }
    if not put_signal(cb, "s1", try_field(p, "first_signal")) then
      cb.c1 = math.floor(tonumber(try_field(p, "first_constant")) or 0)
    end
    if not put_signal(cb, "s2", try_field(p, "second_signal")) then
      cb.c2 = math.floor(tonumber(try_field(p, "second_constant")) or 0)
    end
    local osig = try_field(p, "output_signal")
    if put_signal(cb, "out", osig) then
      local rwire = try_field(try_field(defines, "wire_connector_id"), "combinator_output_red")
      local gwire = try_field(try_field(defines, "wire_connector_id"), "combinator_output_green")
      local ov = 0
      if rwire then
        ov = ov + (tonumber(try_call2(e, "get_signal", osig, rwire)) or 0)
      end
      if gwire then
        ov = ov + (tonumber(try_call2(e, "get_signal", osig, gwire)) or 0)
      end
      if ov ~= 0 then
        cb.ov = math.floor(ov)
      end
    end
    msg.cb = cb
  elseif etype == "decider-combinator" then
    local p = try_field(b, "parameters")
    if not p then
      return
    end
    local cb = { k = "d" }
    local conds = try_field(p, "conditions")
    if type(conds) == "table" and #conds > 0 then
      cb.cn = #conds
      cb.c = compact_cond(conds[1])
    end
    local outs = try_field(p, "outputs")
    if type(outs) == "table" and #outs > 0 then
      cb.on = #outs
      local o1 = outs[1]
      if put_signal(cb, "o", try_field(o1, "signal")) then
        cb.cp = try_field(o1, "copy_count_from_input") == false and 0 or 1
      end
    end
    local rwire = try_field(try_field(defines, "wire_connector_id"), "combinator_output_red")
    local gwire = try_field(try_field(defines, "wire_connector_id"), "combinator_output_green")
    local sigs_r = rwire and try_call1(e, "get_signals", rwire)
    local sigs_g = gwire and try_call1(e, "get_signals", gwire)
    local act = (type(sigs_r) == "table" and #sigs_r > 0) or (type(sigs_g) == "table" and #sigs_g > 0)
    cb.act = act and 1 or 0
    msg.cb = cb
  elseif etype == "selector-combinator" then
    local p = try_field(b, "parameters")
    if not p then
      return
    end
    local cb = { k = "s", op = tostring(try_field(p, "operation") or "select") }
    local sm = try_field(p, "select_max")
    if type(sm) == "boolean" then
      cb.max = sm and 1 or 0
    end
    if not put_signal(cb, "s1", try_field(p, "index_signal"))
        and type(try_field(p, "index_constant")) == "number" then
      cb.c1 = math.floor(p.index_constant)
    end
    put_signal(cb, "out", try_field(p, "count_signal"))
    local ru = try_field(p, "random_update_interval")
    if type(ru) == "number" and ru > 0 then
      cb.c1 = math.floor(ru)
    end
    msg.cb = cb
  elseif etype == "constant-combinator" then
    local enabled = try_field(b, "enabled")
    local cb = { k = "c", on = (enabled == false) and 0 or 1, n = 0 }
    local list, kinds = {}, {}
    local scount = try_field(b, "sections_count") or 0
    for si = 1, math.min(scount, 8) do
      local sec = try_call1(b, "get_section", si)
      if sec and try_field(sec, "active") ~= false then
        if not cb.g then
          local gname = try_field(sec, "group")
          if type(gname) == "string" and gname ~= "" then
            cb.g = gname
          end
        end
        local mul = tonumber(try_field(sec, "multiplier")) or 1
        local filters = try_field(sec, "filters")
        if type(filters) == "table" then
          for fi = 1, #filters do
            local flt = filters[fi]
            local val = flt and try_field(flt, "value")
            local fname = sig_id_name(val)
            if fname then
              cb.n = cb.n + 1
              if #list < 6 then
                local cnt = math.floor((tonumber(try_field(flt, "min")) or 0) * mul)
                local row = { fname, cnt }
                local qn = quality_name(try_field(val, "quality"))
                if qn then
                  row[3] = qn
                end
                list[#list + 1] = row
                kinds[#kinds + 1] = sig_kind(val)
              end
            end
          end
        end
      end
    end
    if #list > 0 then
      cb.s = list
      cb.sg = { s = kinds }
    end
    msg.cb = cb
  end
end

function M.fill_infinity_pipe(msg, e)
  local f = try_call0(e, "get_infinity_pipe_filter")
  if type(f) == "table" and type(f.name) == "string" and f.name ~= "" then
    msg.ip = {
      f.name,
      round((tonumber(f.percentage) or 0) * 100),
      round(tonumber(f.temperature) or 15),
      tostring(f.mode or "at-least"),
    }
  end
end

function M.fill(msg, e, proto, _caps)
  local etype = e.type
  -- The heat of what holds heat (modules.lua's `temp`, whole degrees) in hundredths, as the window has it (gui tc).
  if msg.temp then
    local t = try_field(e, "temperature")
    if type(t) == "number" then
      msg.tc = round(t * 100)
    end
  end
  if etype == "assembling-machine" or etype == "furnace" then
    fill_crafter(msg, e)
  elseif etype == "rocket-silo" then
    fill_rocket_silo(msg, e, proto)
  elseif etype == "mining-drill" then
    fill_mining_drill(msg, e, proto)
  elseif etype == "lab" then
    local dr = proto and try_field(proto, "science_pack_drain_rate_percent")
    if type(dr) == "number" and dr > 0 and dr < 100 then
      msg.dr = math.floor(dr)
    end
  elseif etype == "agricultural-tower" then
    fill_ag_tower(msg, e)
  elseif etype == "asteroid-collector" then
    fill_asteroid_collector(msg, e, proto)
  elseif etype == "reactor" or etype == "fusion-reactor" then
    local nb = try_field(e, "neighbour_bonus")
    if type(nb) == "number" and nb > 0 then
      msg.nb = round(nb * 1000)
    end
  elseif etype == "electric-pole" then
    fill_electric_pole(msg, e)
  elseif etype == "pump" then
    local pf = try_call1(e, "get_fluid_filter", 1)
    local pfname = pf and (type(pf) == "string" and pf or try_field(pf, "name"))
    if type(pfname) == "string" and pfname ~= "" then
      msg.pf = pfname
    end
    local pft = try_field(e, "pumped_last_tick")
    if type(pft) == "number" and pft >= 0 then
      msg.pflow = round(pft * 60 * 1000)
    end
  elseif etype == "heat-interface" then
    local mode = try_field(e, "mode")
    if type(mode) == "string" and mode ~= "" then
      msg.hi = mode
    end
  elseif etype == "lightning-attractor" then
    local q = try_field(e, "quality")
    local rng = (proto and try_call1(proto, "get_range", q)) or (proto and try_field(proto, "range")) or 0
    local eff = proto and try_field(proto, "efficiency") or 0
    if type(rng) == "number" and rng > 0 then
      msg.la = { round(rng), round((tonumber(eff) or 0) * 1000) }
    end
  elseif etype == "linked-container" then
    local lid = try_field(e, "link_id")
    if type(lid) == "number" then
      msg.lc_id = math.floor(lid)
    end
  elseif etype == "inserter" then
    local ins = {}
    local cap = try_field(e, "inserter_target_pickup_count")
    if type(cap) == "number" and cap > 0 then
      ins.cap = math.floor(cap)
    end
    local ov = try_field(e, "inserter_stack_size_override")
    if type(ov) == "number" and ov > 0 then
      ins.ov = math.floor(ov)
    end
    if try_field(e, "use_filters") == true then
      ins.use = 1
      local fm = try_field(e, "inserter_filter_mode")
      if type(fm) == "string" and fm ~= "" then
        ins.fm = fm
      end
    end
    local sp = try_field(e, "inserter_spoil_priority")
    if type(sp) == "string" and sp ~= "" and sp ~= "none" then
      ins.sp = sp
    end
    if next(ins) then
      msg.ins = ins
    end
  elseif etype == "loader" or etype == "loader-1x1" then
    local lt = try_field(e, "loader_type")
    if lt == "input" then
      msg.lt = "i"
    elseif lt == "output" then
      msg.lt = "o"
    end
  elseif etype == "underground-belt" then
    local nb = try_field(e, "underground_belt_neighbour") or try_field(e, "neighbours")
    local maxd = proto and try_field(proto, "max_underground_distance") or 0
    if nb and try_field(nb, "valid") then
      local p1, p2 = try_field(e, "position"), try_field(nb, "position")
      local dist = (p1 and p2) and math.max(0, round(math.max(math.abs(p1.x - p2.x), math.abs(p1.y - p2.y)) - 1)) or 0
      msg.ug = { 1, dist, math.max(0, math.floor(tonumber(maxd) or 0)) }
    else
      msg.ug = { 0, 0, math.max(0, math.floor(tonumber(maxd) or 0)) }
    end
  elseif etype == "linked-belt" then
    local nb = try_field(e, "linked_belt_neighbour")
    msg.ug = { (nb and try_field(nb, "valid")) and 1 or 0 }
  elseif etype == "train-stop" then
    local lim = try_field(e, "trains_limit")
    if type(lim) ~= "number" or lim >= 4294967295 then
      lim = -1
    else
      lim = math.floor(lim)
    end
    msg.ts = {
      c = math.max(0, math.floor(tonumber(try_field(e, "trains_count")) or 0)),
      lim = lim,
      pri = math.max(0, math.floor(tonumber(try_field(e, "train_stop_priority")) or 50)),
    }
  elseif etype == "rail-signal" then
    ensure_names()
    local s = try_field(e, "signal_state")
    if type(s) == "number" and signal_state_names[s] then
      msg.sig = signal_state_names[s]
    end
  elseif etype == "rail-chain-signal" then
    ensure_names()
    local s = try_field(e, "chain_signal_state")
    if type(s) == "number" and chain_state_names[s] then
      msg.sig = chain_state_names[s]
    end
  elseif etype == "radar" then
    fill_radar(msg, e, proto)
  elseif etype == "ammo-turret" or etype == "electric-turret" or etype == "fluid-turret" or etype == "artillery-turret" or etype == "artillery-wagon" then
    fill_turret(msg, e)
  elseif etype == "land-mine" then
    local armed = try_field(e, "armed") == true
    local mine = { arm = armed and 1 or 0 }
    if not armed then
      local left = try_field(e, "timeout")
      local tot = proto and try_field(proto, "timeout")
      if type(left) == "number" and left > 0 then
        mine.left = round(left / 60 * 1000)
      end
      if type(tot) == "number" and tot > 0 then
        mine.tot = round(tot / 60 * 1000)
      end
    end
    msg.mine = mine
  elseif etype == "arithmetic-combinator" or etype == "decider-combinator" or etype == "selector-combinator" or etype == "constant-combinator" then
    fill_combinator(msg, e)
  elseif etype == "lamp" then
    local lp = { ao = try_field(e, "always_on") == true and 1 or 0 }
    local col = try_field(e, "color")
    if type(col) == "table" and col.r then
      lp.col = { round(col.r * 255), round((col.g or 0) * 255), round((col.b or 0) * 255) }
    end
    local b = try_call0(e, "get_control_behavior")
    if b then
      if try_field(b, "circuit_enable_disable") == true then
        lp.cc = 1
      end
      if try_field(b, "use_colors") == true then
        local cm = try_field(b, "color_mode")
        if cm ~= nil then
          lp.cm = tostring(cm)
        end
      end
    end
    msg.lp = lp
  elseif etype == "power-switch" then
    local sw = { on = try_field(e, "power_switch_state") == true and 1 or 0 }
    local b = try_call0(e, "get_control_behavior")
    if b then
      if try_field(b, "circuit_enable_disable") == true then
        sw.cc = compact_cond(try_field(b, "circuit_condition"))
      end
      if try_field(b, "connect_to_logistic_network") == true then
        sw.ln = 1
      end
    end
    msg.sw = sw
  elseif etype == "display-panel" then
    local dp = {}
    local txt = try_field(e, "display_panel_text")
    if type(txt) == "string" and txt ~= "" then
      dp.text = string.sub(txt, 1, 80)
    end
    put_signal(dp, "icon", try_field(e, "display_panel_icon"))
    if try_field(e, "display_panel_always_show") == true then
      dp.show = 1
    end
    if try_field(e, "display_panel_show_in_chart") == true then
      dp.chart = 1
    end
    local b = try_call0(e, "get_control_behavior")
    local recs = b and try_field(b, "records")
    if type(recs) == "table" and #recs > 0 then
      dp.msgs = #recs
    end
    if next(dp) then
      msg.dp = dp
    end
  elseif etype == "programmable-speaker" then
    local spk = {}
    local params = try_field(e, "parameters")
    if params then
      spk.vol = round((tonumber(try_field(params, "playback_volume")) or 1) * 100)
      local mode = try_field(params, "playback_mode")
      if type(mode) == "string" and mode ~= "" then
        spk.mode = mode
      end
    end
    local ap = try_field(e, "alert_parameters")
    if ap then
      if try_field(ap, "show_alert") == true then
        spk.show = 1
      end
      put_signal(spk, "icon", try_field(ap, "icon_signal_id"))
      local amsg = try_field(ap, "alert_message")
      if type(amsg) == "string" and amsg ~= "" then
        spk.msg = string.sub(amsg, 1, 60)
      end
    end
    local b = try_call0(e, "get_control_behavior")
    local cond = b and try_field(b, "circuit_condition")
    if cond then
      local cc = compact_cond(cond)
      if cc then
        spk.cond = cc
        if cc.ok == 1 then
          spk.act = 1
        end
      end
    end
    if next(spk) then
      msg.spk = spk
    end
  elseif etype == "spider-vehicle" then
    local lbl = try_field(e, "entity_label")
    if type(lbl) == "string" and lbl ~= "" then
      msg.lbl = string.sub(lbl, 1, 40)
    end
  end

  if etype == "cargo-bay" then
    local owner = try_field(e, "cargo_bay_connection_owner")
    if owner and try_field(owner, "valid") then
      msg.bay = tostring(try_field(owner, "name") or "")
      local otype = try_field(owner, "type")
      local odefs = SLOT_INV_NAMES[otype]
      if odefs then
        local oidx = define_of(odefs)
        local oinv = oidx and try_call1(owner, "get_inventory", oidx)
        local sf = slot_fill(oinv)
        if sf then
          msg.slots = sf
        end
      end
      if otype == "space-platform-hub" then
        fill_platform(msg, owner)
      end
    else
      msg.bay = ""
    end
  else
    local sdefs = SLOT_INV_NAMES[etype]
    if sdefs then
      local idx = define_of(sdefs)
      local inv = idx and try_call1(e, "get_inventory", idx)
      local sf = slot_fill(inv)
      if sf then
        msg.slots = sf
      end
    end
    if etype == "space-platform-hub" then
      fill_platform(msg, e)
    end
  end
end

return M
