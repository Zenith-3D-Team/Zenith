-- Trains: what every train near the focus is doing (`tr`), and for machine screens a train's
-- schedule and mode (any of its rolling stock opened) or a train stop's name and limit, with the
-- commands that change them. 2.x keeps a train's schedule in a LuaSchedule (train.get_schedule()).

local registry = require("scripts.registry")
local transport = require("scripts.transport")
local world = require("scripts.world")
local puppet = require("scripts.puppet")
local tracker = require("scripts.tracker")
local rate = require("scripts.rate")
local requests = require("scripts.requests")
local movers = require("scripts.movers")
local interrupts = require("scripts.interrupts")
local schedule_edit = require("scripts.schedule_edit")
local circuit_settings = require("scripts.circuit_settings")
local perf = require("scripts.perf")
local teams = require("scripts.map_teams")

local M = {}

local INTERVAL = 30
local IDLE_INTERVAL = 120
local IDLE_DELAY = 120
local NO_LIMIT = -1

local ROLLING_STOCK = {
  locomotive = true, ["cargo-wagon"] = true, ["fluid-wagon"] = true, ["artillery-wagon"] = true,
}

function M.is_rolling_stock(e)
  return ROLLING_STOCK[e.type] == true
end

function M.is_stop(e)
  return e.type == "train-stop"
end

-- defines.train_state number -> name ("on_the_path", "wait_station", ...), built once.
local STATE_NAMES
local function state_name(train)
  if not STATE_NAMES then
    STATE_NAMES = {}
    for name, value in pairs(defines.train_state) do
      STATE_NAMES[value] = name
    end
  end
  return STATE_NAMES[train.state] or ""
end

local function stop_name(stop)
  return stop and stop.valid and stop.backer_name or ""
end

-- Packs a Factorio Color table into 0xRRGGBB (handling both 0..1 floats and 0..255 ints, matching
-- entity_ui.color_out), or -1 when nil/invalid.
local function pack_color(c)
  if type(c) ~= "table" then
    return -1
  end
  local r, g, b = tonumber(c.r or c[1]), tonumber(c.g or c[2]), tonumber(c.b or c[3])
  if not (r and g and b) then
    return -1
  end
  local scale = (r > 1 or g > 1 or b > 1) and 1 or 255
  local ri = math.max(0, math.min(255, math.floor(r * scale + 0.5)))
  local gi = math.max(0, math.min(255, math.floor(g * scale + 0.5)))
  local bi = math.max(0, math.min(255, math.floor(b * scale + 0.5)))
  return ri * 65536 + gi * 256 + bi
end

-- [id, state, manual 0/1, speed (thousandths of a tile per tick, negative backwards),
--  unit of the stop it is at or 0, name of the stop it is heading for or "", [carriage units], [cols]?]
local function train_record(train)
  local units, cols = {}, {}
  for _, carriage in pairs(train.carriages) do
    units[#units + 1] = carriage.unit_number
    local ok, col = pcall(function() return carriage.color end)
    cols[#cols + 1] = (ok and col) and pack_color(col) or -1
  end
  local station = train.station
  return {
    train.id, state_name(train), train.manual_mode and 1 or 0, math.floor(train.speed * 1000 + 0.5),
    station and station.unit_number or 0, stop_name(train.path_end_stop), units, cols,
  }
end

---------------------------------------------------------------------------------------------
-- Schedules as plain data

-- A record as the client sees it: the game's, with a temporary stop's rail (a LuaEntity) as its
-- position [x, y] (fixed).
local function record_out(rec)
  local out = {}
  for k, v in pairs(rec) do
    if k == "rail" then
      out.rail = { world.fixed(v.position.x), world.fixed(v.position.y) }
    else
      out[k] = v
    end
  end
  return out
end

local function rail_at(surface, xy)
  local x, y = tonumber(xy[1]), tonumber(xy[2])
  if not (x and y) then
    return nil
  end
  -- Several rails cover one point (a turnout, a crossing): the one whose own position it is, else the first.
  local first
  for _, e in pairs(surface.find_entities_filtered({ position = { x / 256, y / 256 } })) do
    if string.find(e.type, "rail", 1, true) and not string.find(e.type, "signal", 1, true) and not teams.hides(e) then
      if world.fixed(e.position.x) == x and world.fixed(e.position.y) == y then
        return e
      end
      first = first or e
    end
  end
  return first
end

local function spot(xy)
  return string.format("%.0f,%.0f", tonumber(xy[1]) or 0, tonumber(xy[2]) or 0)
end

-- `known` ({"x,y" = rail}, fixed): the schedule's own temporary stops' rails, which a position alone can't tell
-- from another rail at the same spot (an elevated one over a ground one).
local function record_in(surface, rec, known)
  local out = {}
  for k, v in pairs(rec) do
    if k == "rail" then
      out.rail = type(v) == "table" and (known and known[spot(v)]
        or rail_at(surface, v)) or nil
    else
      out[k] = v
    end
  end
  return out
end

-- An interrupt as the client sees it: its targets' rails as positions.
local function interrupt_out(int)
  local targets = {}
  for _, rec in pairs(int.targets or {}) do
    targets[#targets + 1] = record_out(rec)
  end
  return { name = int.name or "", conditions = int.conditions or {}, targets = targets,
    inside_interrupt = int.inside_interrupt and true or false }
end

-- {current, records = [...], group, interrupts = [{name, conditions, targets, inside_interrupt}]}.
local function schedule_of(train)
  local schedule = train.get_schedule()
  local records = {}
  for _, rec in pairs(schedule.get_records() or {}) do
    records[#records + 1] = record_out(rec)
  end
  local ok, group = pcall(function() return schedule.group end)
  local interrupts = {}
  local ok2, list = pcall(function() return schedule.get_interrupts() end)
  for _, int in pairs(ok2 and list or {}) do
    interrupts[#interrupts + 1] = interrupt_out(int)
  end
  return { current = schedule.current, records = records, group = ok and group or "", interrupts = interrupts }
end

-- [[name, count, quality?], ...] most first, from get_contents() (2.x: {name, count, quality}).
local function item_list(contents)
  local out = {}
  for _, it in pairs(contents or {}) do
    local rec = { it.name, it.count }
    if it.quality and it.quality ~= "normal" then
      rec[3] = it.quality
    end
    out[#out + 1] = rec
  end
  table.sort(out, function(a, b)
    if a[2] ~= b[2] then
      return a[2] > b[2]
    end
    return a[1] < b[1]
  end)
  return out
end

-- What the whole train carries: items, fluids [[name, amount]], and every locomotive's fuel.
local function cargo_of(train)
  local ok, items = pcall(function() return train.get_contents() end)
  local fluids = {}
  local okf, fl = pcall(function() return train.get_fluid_contents() end)
  for name, amount in pairs(okf and fl or {}) do
    fluids[#fluids + 1] = { name, math.floor(amount + 0.5) }
  end
  table.sort(fluids, function(a, b) return a[2] > b[2] end)
  local fuel, totals = {}, {}
  local okl, locos = pcall(function() return train.locomotives end)
  for _, side in pairs(okl and locos or {}) do
    for _, loco in pairs(side) do
      local okv, inv = pcall(function() return loco.get_fuel_inventory() end)
      if okv and inv then
        for _, it in pairs(inv.get_contents()) do
          local key = it.name .. "/" .. (it.quality or "normal")
          if not totals[key] then
            totals[key] = { name = it.name, count = 0, quality = it.quality }
            fuel[#fuel + 1] = totals[key]
          end
          totals[key].count = totals[key].count + it.count
        end
      end
    end
  end
  return ok and item_list(items) or {}, fluids, item_list(fuel)
end

-- S6: how far the train still has to go on its path, in whole tiles (Factorio's "Heading to X [N m]",
-- LuaRailPath's total less travelled distance); nil without a path (waiting at a station, no path).
local function path_left(train)
  local ok, left = pcall(function()
    if not train.has_path then
      return nil
    end
    local path = train.path
    return path and path.valid and path.total_distance - path.travelled_distance or nil
  end)
  return ok and left and math.max(0, math.floor(left + 0.5)) or nil
end

---------------------------------------------------------------------------------------------
-- S5: how far each wait condition of the stop a train waits at has come, for the schedule's
-- colours (Factorio fills a condition's frame as it is fulfilled, green once it is). The API gives
-- no progress, so the bridge works it out from what it can read: only for the open train, only
-- while it waits at a station.

local WILDCARDS = { ["signal-everything"] = true, ["signal-anything"] = true, ["signal-each"] = true }

-- a <comparator> b, with 2.x's comparator strings.
local function compare(a, op, b)
  if op == ">" then
    return a > b
  elseif op == "<" then
    return a < b
  elseif op == "=" then
    return a == b
  elseif op == ">=" or op == "≥" then
    return a >= b
  elseif op == "<=" or op == "≤" then
    return a <= b
  elseif op == "!=" or op == "≠" then
    return a ~= b
  end
  return nil
end

local function readable(sig)
  return type(sig) == "table" and type(sig.name) == "string" and sig.name ~= "" and not WILDCARDS[sig.name]
    and not string.find(sig.name, "parameter", 1, true)
end

-- Whether a CircuitCondition holds, count(signal) giving a signal's value; nil when it can't be told
-- (no signal, a wildcard or an interrupt's parameter, a value count() can't read).
local function holds(cond, count)
  if type(cond) ~= "table" or not readable(cond.first_signal) then
    return nil
  end
  local a = count(cond.first_signal)
  local b
  if type(cond.second_signal) == "table" and cond.second_signal.name then
    if not readable(cond.second_signal) then
      return nil
    end
    b = count(cond.second_signal)
  else
    b = tonumber(cond.constant) or 0
  end
  if a == nil or b == nil then
    return nil
  end
  return compare(a, cond.comparator or "<", b)
end

local function as_progress(yes)
  if yes == nil then
    return -1
  end
  return yes and 1000 or 0
end

-- Every locomotive of the train.
local function locomotives_of(train)
  local out = {}
  for _, side in pairs(train.locomotives) do
    for _, loco in pairs(side) do
      out[#out + 1] = loco
    end
  end
  return out
end

-- {wagons, full, empty} of the train's cargo and fluid wagons (an artillery wagon's ammo counts in a
-- way the bridge can't tell: nil).
local function cargo_state(train)
  for _, c in pairs(train.carriages) do
    if c.type == "artillery-wagon" then
      return nil
    end
  end
  local wagons, full, empty = 0, true, true
  for _, w in pairs(train.cargo_wagons) do
    local inv = w.get_inventory(defines.inventory.cargo_wagon)
    if inv then
      wagons = wagons + 1
      full = full and inv.is_full()
      empty = empty and inv.is_empty()
    end
  end
  for _, w in pairs(train.fluid_wagons) do
    wagons = wagons + 1
    local amount = w.get_fluid_count()
    full = full and amount >= w.prototype.get_fluid_capacity(w.quality) - 0.001
    empty = empty and amount <= 0
  end
  if wagons == 0 then
    return nil
  end
  return { full = full, empty = empty }
end

-- A character in any of the train's carriages: Factorio's passenger conditions count the bridge's
-- character too, which has no player (checked on 2.1.24), so not train.passengers.
local function has_passenger(train)
  for _, c in pairs(train.carriages) do
    local ok, driver = pcall(function() return c.get_driver() end)
    if ok and driver then
      return true
    end
  end
  return false
end

-- Factorio's "Station is full": every stop of that name is full as the game counts it (TrainStopFilter's
-- is_full: as many trains as its limit, or disabled; a stop without a limit is never full); nil when
-- there is no such stop.
local function station_full(train, name)
  local front = train.front_stock
  local filter = { station_name = name, surface = front.surface, force = front.force }
  local stops = #game.train_manager.get_train_stops(filter)
  if stops == 0 then
    return nil
  end
  filter.is_full = true
  return #game.train_manager.get_train_stops(filter) == stops
end

local function fuel_holds(train, cond, all)
  local locos = locomotives_of(train)
  if #locos == 0 then
    return nil
  end
  local any = false
  for _, loco in pairs(locos) do
    local inv = loco.get_fuel_inventory()
    if not inv then
      return nil
    end
    local yes = holds(cond, function(sig)
      return inv.get_item_count({ name = sig.name, quality = sig.quality or "normal" })
    end)
    if yes == nil then
      return nil
    end
    any = any or yes
    if all and not yes then
      return false
    end
  end
  return all or any
end

-- One condition's progress in thousandths (1000: fulfilled), -1 when the bridge can't tell.
local function progress_of(train, schedule, w, now)
  local t = w.type
  if t == "time" or t == "inactivity" then
    local need = tonumber(w.ticks) or 0
    local have = t == "time" and schedule.ticks_in_station or now - schedule.tick_of_last_activity
    if need <= 0 then
      return 1000
    end
    return math.max(0, math.min(1000, math.floor(have * 1000 / need)))
  elseif t == "full" or t == "empty" or t == "not_empty" then
    local state = cargo_state(train)
    if not state then
      return -1
    end
    if t == "full" then
      return as_progress(state.full)
    end
    return as_progress((t == "empty") == state.empty)
  elseif t == "item_count" then
    return as_progress(holds(w.condition, function(sig)
      if sig.type and sig.type ~= "item" then
        return nil
      end
      return train.get_item_count({ name = sig.name, quality = sig.quality or "normal" })
    end))
  elseif t == "fluid_count" then
    return as_progress(holds(w.condition, function(sig)
      return sig.type == "fluid" and train.get_fluid_count(sig.name) or nil
    end))
  elseif t == "circuit" then
    -- The signals at the stop it waits at, red and green (a temporary stop on a rail has none).
    local stop = train.station
    if not stop then
      return -1
    end
    return as_progress(holds(w.condition, function(sig)
      return stop.get_signal(sig, defines.wire_connector_id.circuit_red, defines.wire_connector_id.circuit_green)
    end))
  elseif t == "fuel_item_count_all" or t == "fuel_item_count_any" then
    return as_progress(fuel_holds(train, w.condition, t == "fuel_item_count_all"))
  elseif t == "fuel_full" then
    local locos = locomotives_of(train)
    local full = #locos > 0 or nil
    for _, loco in pairs(locos) do
      local inv = loco.get_fuel_inventory()
      if not inv then
        return -1
      end
      full = full and inv.is_full()
    end
    return as_progress(full)
  elseif t == "passenger_present" or t == "passenger_not_present" then
    return as_progress(has_passenger(train) == (t == "passenger_present"))
  elseif t == "specific_destination_full" or t == "specific_destination_not_full" then
    if type(w.station) ~= "string" or w.station == "" then
      return -1
    end
    local full = station_full(train, w.station)
    if full == nil then
      return -1
    end
    return as_progress(full == (t == "specific_destination_full"))
  elseif t == "at_station" or t == "not_at_station" then
    local here = train.station ~= nil and train.station.backer_name == w.station
    return as_progress(here == (t == "at_station"))
  end
  -- destination_full_or_no_path, damage_taken, robots_inactive and the platforms' request waits:
  -- nothing the bridge reads tells them.
  return -1
end

-- The progress of each wait condition of the record the train waits at, or nil when it isn't
-- waiting at a station.
function M.wait_progress(train)
  if train.state ~= defines.train_state.wait_station then
    return nil
  end
  local schedule = train.get_schedule()
  local rec = schedule.get_record({ schedule_index = schedule.current })
  if not rec then
    return nil
  end
  local now = game.tick
  local out = {}
  for i, w in ipairs(rec.wait_conditions or {}) do
    local ok, p = pcall(progress_of, train, schedule, w, now)
    out[i] = ok and p or -1
  end
  return out
end

-- The names of the force's train stops on a surface, sorted, each once (for "go to station" and
-- new schedule records), and how many stops have each name (every name, past the list's cap).
local MAX_STOP_NAMES = 400
local function stop_names(surface, force)
  local ok, stops = pcall(function()
    return game.train_manager.get_train_stops({ surface = surface, force = force })
  end)
  local counts, out = {}, {}
  for _, stop in pairs(ok and stops or {}) do
    local name = stop.backer_name or ""
    if name ~= "" then
      if not counts[name] and #out < MAX_STOP_NAMES then
        out[#out + 1] = name
      end
      counts[name] = (counts[name] or 0) + 1
    end
  end
  table.sort(out)
  return out, counts
end

-- {name = [stops, disabled ones]} for the names with a stop disabled by the circuit network (the
-- schedule's "All 2 stops are disabled." when every one is), or nil when none is.
local function disabled_stops(surface, force, counts)
  local ok, off = pcall(function()
    return game.train_manager.get_train_stops({ surface = surface, force = force, is_disabled = true })
  end)
  local out
  for _, stop in pairs(ok and off or {}) do
    local name = stop.backer_name or ""
    if name ~= "" then
      out = out or {}
      out[name] = out[name] or { counts[name] or 1, 0 }
      out[name][2] = out[name][2] + 1
    end
  end
  return out
end

-- The schedule's stations that no stop of the force has (Factorio's red "No stops with this name
-- exist."), each once, or nil.
local function missing_stops(sched, counts)
  local out, seen
  for _, rec in ipairs(sched and sched.records or {}) do
    local name = rec.station
    if type(name) == "string" and name ~= "" and not counts[name] and not (seen and seen[name]) then
      out, seen = out or {}, seen or {}
      seen[name] = true
      out[#out + 1] = name
    end
  end
  return out
end

-- For the gui of an open rolling stock: {id, state, manual, station, dest, sched}.
function M.train_info(e)
  local train = e.train
  if not train then
    return nil
  end
  local info = {
    id = train.id, state = state_name(train), manual = train.manual_mode and 1 or 0,
    station = stop_name(train.station), dest = stop_name(train.path_end_stop),
  }
  local ok, sched = pcall(schedule_of, train)
  info.sched = ok and sched or nil
  info.cargo, info.fluids, info.fuel = cargo_of(train)
  local counts
  info.stops, counts = stop_names(e.surface, e.force)
  info.sx = missing_stops(info.sched, counts)
  info.sd = disabled_stops(e.surface, e.force, counts)
  -- The force's train interrupts by name, for "+ Add interrupt" (interrupts.lua).
  local oki, ints = pcall(interrupts.names, e.force, "train")
  info.ints = oki and ints or nil
  info.speed = math.floor(train.speed * 1000 + 0.5)
  local okn, name = pcall(function() return e.backer_name end)
  info.name = okn and name or nil
  if e.type == "locomotive" then
    local okc, copy = pcall(function() return e.copy_color_from_train_stop end)
    info.ctc = okc and copy and 1 or 0
  end
  -- The force's train groups with their train counts ([[name, count], ...]): Factorio's "[2]" after
  -- the group's name and its "Change train group" list.
  local okg, groups = pcall(M.groups, e.force)
  if okg then
    info.groups = groups
    local mine = info.sched and info.sched.group or ""
    for _, g in ipairs(groups) do
      if g[1] == mine and mine ~= "" then
        info.gc = g[2]
      end
    end
  end
  local okf, front = pcall(function() return train.front_stock end)
  if okf and front and front.valid then
    info.pos = { world.fixed(front.position.x), world.fixed(front.position.y) }
  end
  -- S6: the tiles left to go ("Heading to X [N m]"); S5: how far the wait at its stop has come.
  info.dist = path_left(train)
  local okw, progress = pcall(M.wait_progress, train)
  info.wp = okw and progress or nil
  return info
end

local MAX_STOP_TRAINS = 30

-- For the gui of an open train stop: {name, limit (-1 for none), count (trains heading there),
-- named (stops with this name), ...}.
-- 2.1 reads no limit as the largest uint32 rather than nil.
function M.stop_info(e)
  local limit = e.trains_limit
  if limit and limit >= 4294967295 then
    limit = nil
  end
  local ok, count = pcall(function() return e.trains_count end)
  local info = { name = e.backer_name or "", limit = limit or NO_LIMIT, count = ok and count or 0 }
  local okp, priority = pcall(function() return e.train_stop_priority end)
  info.pri = okp and priority or 50
  -- named: how many of the force's stops on this surface have this name, this one too (the stop
  -- window's "[3]", Factorio's "The number of stops with this name.").
  local okn, named = pcall(function()
    return #game.train_manager.get_train_stops({ force = e.force, surface = e.surface, station_name = info.name })
  end)
  info.named = okn and named or 1
  info.cb = M.stop_circuit(e)
  local okt, stopped = pcall(function() return e.get_stopped_train() end)
  info.train = okt and stopped and stopped.id or 0
  -- The trains with this stop in their schedule, for the window's train cards: [[id, state,
  -- heading here (0/1), its front stock's unit, tiles left on its path (-1 none), the stop it is
  -- heading for or at ("" none)], ...].
  local oks, list = pcall(function() return e.get_train_stop_trains() end)
  info.trs = {}
  for _, t in ipairs(oks and list or {}) do
    if #info.trs >= MAX_STOP_TRAINS then
      break
    end
    -- Heading here, or standing here (path_end_stop is nil once it has arrived): what trains_count counts.
    local here = (t.path_end_stop and t.path_end_stop == e) or (t.station and t.station == e)
    local front = t.front_stock
    local dest = stop_name(t.path_end_stop)
    info.trs[#info.trs + 1] = { t.id, state_name(t), here and 1 or 0, front and front.unit_number or 0,
      path_left(t) or -1, dest ~= "" and dest or stop_name(t.station) }
  end
  return info
end

-- The stop's circuit settings as Factorio's train stop window shows them: {wired (on a circuit
-- network), en (enable/disable), cond (its condition), send (send to train), read (read train
-- contents), stopped (read stopped train) + stopped_sig, limit (set trains limit) + limit_sig,
-- count (read trains count) + count_sig, pri (set priority) + pri_sig}.
local STOP_FLAGS = { send = "send_to_train", read = "read_from_train", stopped = "read_stopped_train",
  limit = "set_trains_limit", count = "read_trains_count", pri = "set_priority" }
local STOP_SIGNALS = { stopped_sig = "stopped_train_signal", limit_sig = "trains_limit_signal",
  count_sig = "trains_count_signal", pri_sig = "priority_signal" }
M.STOP_SIGNALS = STOP_SIGNALS

-- {type, name, quality? (when not normal)}, nil when unset. The client sends a condition back whole.
local function signal_out(sig)
  local out = circuit_settings.signal_out(sig)
  return out.name and out or nil
end

function M.stop_circuit(e)
  -- Without a control behavior the stop has Factorio's defaults: only "send to train" is on.
  local out = { wired = 0, en = 0, send = 1, read = 0, stopped = 0, limit = 0, count = 0, pri = 0 }
  local okw, red = pcall(function() return e.get_circuit_network(defines.wire_connector_id.circuit_red) end)
  local okg, green = pcall(function() return e.get_circuit_network(defines.wire_connector_id.circuit_green) end)
  out.wired = ((okw and red) or (okg and green)) and 1 or 0
  local ok, cb = pcall(function() return e.get_control_behavior() end)
  if not (ok and cb) then
    return out
  end
  pcall(function() out.en = cb.circuit_enable_disable and 1 or 0 end)
  pcall(function()
    local c = cb.circuit_condition
    if c then
      out.cond = { first_signal = signal_out(c.first_signal), second_signal = signal_out(c.second_signal),
        constant = c.constant, comparator = c.comparator }
    end
  end)
  for k, key in pairs(STOP_FLAGS) do
    pcall(function() out[k] = cb[key] and 1 or 0 end)
  end
  for k, key in pairs(STOP_SIGNALS) do
    pcall(function() out[k] = signal_out(cb[key]) end)
  end
  return out
end

-- {key = value} from the client's stop window: flags 0/1, signals {type, name, quality?} ({} clears), en,
-- cond {first_signal, comparator, constant | second_signal}.
local function set_stop_circuit(e, cb_in)
  local cb = e.get_or_create_control_behavior()
  if not cb then
    return puppet.refuse_any("That stop has no circuit settings")
  end
  for k, v in pairs(cb_in) do
    if STOP_FLAGS[k] then
      cb[STOP_FLAGS[k]] = v == 1 or v == true
    elseif STOP_SIGNALS[k] then
      cb[STOP_SIGNALS[k]] = circuit_settings.signal_in(v)
    elseif k == "en" then
      cb.circuit_enable_disable = v == 1 or v == true
    elseif k == "cond" and type(v) == "table" then
      cb.circuit_condition = circuit_settings.condition_in(v)
    end
  end
end

---------------------------------------------------------------------------------------------
-- Commands, on the open screen's entity (screens.lua checks it is open and in reach)

-- {records}: the train's new schedule records, in the shape `gui.tr.sched.records` has. Only what differs is changed:
-- the train goes on to the stop it was going to, without stopping or waiting again (schedule_edit.lua).
function M.set_schedule(e, cmd)
  if type(cmd.records) ~= "table" then
    return puppet.refuse_any("That isn't a schedule")
  end
  local known = {}
  pcall(function()
    for _, rec in pairs(e.train.get_schedule().get_records() or {}) do
      local rail = rec.rail
      if rail and rail.valid then
        local at = record_out({ rail = rail }).rail
        known[spot(at)] = rail
      end
    end
  end)
  local records = {}
  for _, rec in ipairs(cmd.records) do
    if type(rec) == "table" then
      records[#records + 1] = record_in(e.surface, rec, known)
    end
  end
  local ok, err = pcall(function() schedule_edit.apply(e.train.get_schedule(), e.train, "manual_mode", records) end)
  if not ok then
    puppet.refuse_any("Can't set the schedule: " .. tostring(err))
  end
end

-- {i, keep?}: send the train to its schedule's record i, which puts it in automatic. keep 1: the client only
-- means the stop it was going to anyway, moved by its set_schedule just before, which has seen to that.
function M.go_to(e, cmd)
  if cmd.keep == 1 then
    return
  end
  local i = math.floor(tonumber(cmd.i) or 0)
  local ok, err = pcall(function() e.train.get_schedule().go_to_station(i) end)
  if not ok then
    puppet.refuse_any("Can't go there: " .. tostring(err))
  end
end

-- [[group, trains in it], ...] of the force's trains, by name; "" counts the trains in no group
-- (Factorio's "[No group assigned]" row).
function M.groups(force)
  local counts = {}
  for _, train in pairs(game.train_manager.get_trains({ force = force })) do
    local g = train.group or ""
    counts[g] = (counts[g] or 0) + 1
  end
  local out = {}
  for g, n in pairs(counts) do
    out[#out + 1] = { g, n }
  end
  table.sort(out, function(a, b) return a[1] < b[1] end)
  return out
end

-- {g, all? (0/1)}: Factorio's "Change train group": the train joins group g ("" leaves its group;
-- a new name makes a group of it). all = 1 (Ctrl while submitting) renames the train's whole group.
function M.set_group(e, cmd)
  local train = e.train
  local name = type(cmd.g) == "string" and cmd.g:sub(1, 200) or ""
  local old = train.group or ""
  if cmd.all == 1 and old ~= "" then
    for _, t in pairs(game.train_manager.get_trains({ force = e.force })) do
      if t.group == old then
        t.group = name
      end
    end
  else
    train.group = name
  end
end

-- {auto?, ctc?}: auto 1 automatic (follow the schedule), 0 manual; ctc 1 / 0: the locomotive copies
-- its colour from the stop it is bound for ("Use destination train stop color").
function M.set_mode(e, cmd)
  if cmd.auto ~= nil then
    e.train.manual_mode = not (cmd.auto == 1 or cmd.auto == true)
  end
  if cmd.ctc ~= nil and e.type == "locomotive" then
    e.copy_color_from_train_stop = cmd.ctc == 1 or cmd.ctc == true
  end
end

-- {name?, all?, limit? (-1 for none)}: rename a train stop or change its trains limit.
function M.set_stop(e, cmd)
  if type(cmd.name) == "string" and cmd.name ~= "" then
    -- all = 1 (Ctrl while submitting, Factorio's "rename all stops with this name"): every stop of
    -- the force that has this one's name, and the schedules follow, as Factorio's window has them do then only.
    local old = e.backer_name
    local all = cmd.all == 1 and old ~= cmd.name
    local ok, bound = pcall(function() return all and e.get_train_stop_trains() end)
    if all then
      for _, stop in pairs(game.train_manager.get_train_stops({ force = e.force })) do
        if stop.valid and stop.backer_name == old and stop ~= e then
          stop.backer_name = cmd.name
        end
      end
    end
    e.backer_name = cmd.name
    if all then
      schedule_edit.rename_station(e.force, old, e.backer_name, ok and bound or nil)
    end
  end
  local limit = tonumber(cmd.limit)
  if limit then
    if limit < 0 then
      e.trains_limit = nil
    else
      e.trains_limit = math.floor(limit)
    end
  end
  local priority = tonumber(cmd.pri)
  if priority then
    e.train_stop_priority = math.max(0, math.min(255, math.floor(priority)))
  end
  if type(cmd.cb) == "table" then
    local ok, err = pcall(set_stop_circuit, e, cmd.cb)
    if not ok then
      puppet.refuse_any("Can't change the circuit settings: " .. tostring(err))
    end
  end
  tracker.changed(e)
end

-- {interrupts: [{name, conditions, targets, inside_interrupt}]}: the train's interrupts, in the
-- shape `gui.tr.sched.interrupts` has. They are the force's (interrupts.lua): one the force has
-- already is added as it is, and a change is made for every train that has it.
function M.set_interrupts(e, cmd)
  if type(cmd.interrupts) ~= "table" then
    return puppet.refuse_any("Those aren't interrupts")
  end
  local list = {}
  for _, int in ipairs(cmd.interrupts) do
    if type(int) == "table" then
      local targets = {}
      for _, rec in ipairs(type(int.targets) == "table" and int.targets or {}) do
        if type(rec) == "table" then
          targets[#targets + 1] = record_in(e.surface, rec)
        end
      end
      list[#list + 1] = { name = tostring(int.name or ""), conditions = type(int.conditions) == "table" and int.conditions or {},
        targets = targets, inside_interrupt = int.inside_interrupt == true or int.inside_interrupt == 1 }
    end
  end
  local ok, err = pcall(function() interrupts.set(e.train.get_schedule(), e.force, "train", list) end)
  if not ok then
    puppet.refuse_any("Can't set the interrupts: " .. tostring(err))
  end
end

-- {old, new}: Factorio's "Edit interrupt name", for every train of the force that has it.
function M.rename_interrupt(e, cmd)
  local ok, refused = pcall(function() return interrupts.rename(e.train.get_schedule(), e.force, "train", cmd.old, cmd.new) end)
  if not ok or refused then
    puppet.refuse_any(ok and refused or ("Can't rename the interrupt: " .. tostring(refused)))
  end
end

-- A temporary stop's wait: Factorio's train_temporary_stop_wait_time (utility constants, 300 ticks)
-- of "time", as its GUI's Ctrl+click gives one (LuaSchedule.add_record gives a record sent without
-- one no wait at all, checked on a 2.1.24 server: the train would only pass through).
local TEMPORARY_WAIT = 300
local function temporary_waits()
  local ok, ticks = pcall(function() return prototypes.utility_constants.train_temporary_stop_wait_time end)
  return { { type = "time", compare_type = "and", ticks = ok and tonumber(ticks) or TEMPORARY_WAIT } }
end

-- Every kind of rail a train can stand on (no signals or supports).
local RAIL_TYPES = { "straight-rail", "half-diagonal-rail", "curved-rail-a", "curved-rail-b", "legacy-straight-rail",
  "legacy-curved-rail", "elevated-straight-rail", "elevated-half-diagonal-rail", "elevated-curved-rail-a",
  "elevated-curved-rail-b", "rail-ramp" }
local MAX_CLICK_RADIUS = 16

-- A click from the map or the train's camera ({rail or x, y: fixed; r: fixed radius; si?}): its
-- position in tiles and the radius, or nil when it is on another surface than the train's.
local function click_of(e, cmd)
  local xy = type(cmd.rail) == "table" and cmd.rail or { cmd.x, cmd.y }
  local x, y = tonumber(xy[1]), tonumber(xy[2])
  if not (x and y) or (cmd.si ~= nil and tonumber(cmd.si) ~= e.surface.index) then
    return nil
  end
  local r = math.max(0.5, math.min(MAX_CLICK_RADIUS, (tonumber(cmd.r) or 512) / 256))
  return { x = x / 256, y = y / 256 }, r
end

-- The nearest of `found` to `at`.
local function nearest(found, at)
  local best, best_d
  for _, f in pairs(found) do
    local d = (f.position.x - at.x) ^ 2 + (f.position.y - at.y) ^ 2
    if not best_d or d < best_d then
      best, best_d = f, d
    end
  end
  return best
end

local function stop_near(e, at, r)
  return nearest(e.surface.find_entities_filtered({ position = at, radius = r, type = "train-stop", force = e.force }), at)
end

-- Whether the train can get to any of `goals` from where it is (LuaTrainManager.request_train_path).
local function reachable(train, goals)
  if #goals == 0 then
    return false
  end
  local ok, res = pcall(function()
    return game.train_manager.request_train_path({ type = "any-goal-accessible", train = train, goals = goals })
  end)
  return not ok or (res and res.found_path) == true
end

-- {station? (a stop's name) | rail? [x, y] (fixed)}: Factorio's "go to": a temporary record after the
-- current one with Factorio's 5 s wait, and the train goes there now, in automatic. With `r` (a fixed
-- radius) it is a Ctrl+click on the map or the train's camera at `rail`: a stop there (else the nearest
-- rail) within r; Factorio's "No rail nearby" when there is none, "No path to destination" when the
-- train can't get there.
function M.temp_stop(e, cmd)
  local data = { temporary = true, wait_conditions = temporary_waits() }
  if cmd.r ~= nil then
    local at, r = click_of(e, cmd)
    local stop = at and stop_near(e, at, r)
    local goals = {}
    if stop then
      data.station = stop.backer_name
      for _, s in pairs(game.train_manager.get_train_stops({ surface = e.surface, force = e.force,
          station_name = stop.backer_name, is_connected_to_rail = true })) do
        goals[#goals + 1] = s
      end
    else
      data.rail = at and nearest(teams.known(e.surface.find_entities_filtered({ position = at, radius = r, type = RAIL_TYPES }),
        e.surface, { { at.x - r, at.y - r }, { at.x + r, at.y + r } }), at)
      if not data.rail then
        return puppet.refuse_any("No rail nearby")
      end
      goals = { { rail = data.rail, direction = defines.rail_direction.front },
        { rail = data.rail, direction = defines.rail_direction.back } }
    end
    if not reachable(e.train, goals) then
      return puppet.refuse_any("No path to destination")
    end
  elseif type(cmd.station) == "string" and cmd.station ~= "" then
    data.station = cmd.station
  elseif type(cmd.rail) == "table" then
    data.rail = rail_at(e.surface, cmd.rail)
    if not data.rail then
      return puppet.refuse_any("No rail there")
    end
  else
    return puppet.refuse_any("Go where?")
  end
  local ok, err = pcall(function()
    local schedule = e.train.get_schedule()
    local at = math.min((schedule.current or 0) + 1, schedule.get_record_count() + 1)
    data.index = { schedule_index = at }
    schedule.add_record(data)
    schedule.go_to_station(at)
  end)
  if not ok then
    puppet.refuse_any("Can't go there: " .. tostring(err))
  end
end

-- Wait conditions as the client sent them (a new record's defaults), or none.
local function waits_in(list)
  local out = {}
  for _, w in ipairs(type(list) == "table" and list or {}) do
    if type(w) == "table" and type(w.type) == "string" then
      out[#out + 1] = w
    end
  end
  return out
end

-- {station | x, y, r (fixed), si?; waits?}: a stop added at the end of the schedule with `waits`
-- (the client's new record), from "Add station" (by name) or a Shift+click on the map or the train's
-- camera (the force's stop within r of x, y; nothing happens where there is none).
function M.add_stop(e, cmd)
  local name = type(cmd.station) == "string" and cmd.station ~= "" and cmd.station or nil
  if not name then
    local at, r = click_of(e, cmd)
    local stop = at and stop_near(e, at, r)
    name = stop and stop.backer_name or nil
  end
  if not name then
    return
  end
  local ok, err = pcall(function()
    e.train.get_schedule().add_record({ station = name, wait_conditions = waits_in(cmd.waits) })
  end)
  if not ok then
    puppet.refuse_any("Can't add the station: " .. tostring(err))
  end
end

-- Record i of `schedule` goes to `name`, keeping its wait conditions (Factorio's "Change station").
-- The record the train was heading for stays its destination, and a manual train stays manual.
function M.change_station(schedule, i, name, train)
  local rec = schedule.get_record({ schedule_index = i })
  if not rec then
    error("no record " .. tostring(i))
  end
  local manual = train.manual_mode
  schedule_edit.replace(schedule, i, { station = name, wait_conditions = rec.wait_conditions, temporary = rec.temporary,
    created_by_interrupt = rec.created_by_interrupt, allows_unloading = rec.allows_unloading })
  if train.manual_mode ~= manual then
    train.manual_mode = manual
  end
end

-- {i, station}: Factorio's "Change station" on record i of the open train's schedule.
function M.set_station(e, cmd)
  local i = math.floor(tonumber(cmd.i) or 0)
  if type(cmd.station) ~= "string" or cmd.station == "" then
    return puppet.refuse_any("Which station?")
  end
  local ok, err = pcall(M.change_station, e.train.get_schedule(), i, cmd.station, e.train)
  if not ok then
    puppet.refuse_any("Can't change the station: " .. tostring(err))
  end
end

-- {}: "Add station"'s list: which stops the open train can get to from where it is (Factorio's
-- "All 2 stops are inaccessible from current position.", "Only 1 out of 3 stops is accessible.").
-- Sends `tra` {u, l = [[name, accessible, stops], ...]} for the names not every stop of which is
-- reachable. One pathfinder search for every stop at once, capped: a search the cap cut off sends
-- nothing (unknown is not "inaccessible"). Queued as a request (session.lua), asked when the window
-- opens.
local ACCESS_GOALS = 1000
local ACCESS_STEPS = 200000
function M.access(e, cmd)
  local goals, names, totals = {}, {}, {}
  for _, s in pairs(game.train_manager.get_train_stops({ surface = e.surface, force = e.force })) do
    local name = s.backer_name or ""
    if name ~= "" then
      totals[name] = (totals[name] or 0) + 1
      if s.connected_rail and #goals < ACCESS_GOALS then
        goals[#goals + 1] = s
        names[#goals] = name
      end
    end
  end
  local reached = {}
  if #goals > 0 then
    local ok, res = pcall(function()
      return game.train_manager.request_train_path({ type = "all-goals-accessible", train = e.train, goals = goals,
        steps_limit = ACCESS_STEPS })
    end)
    if not (ok and res) or (res.steps_count or 0) >= ACCESS_STEPS then
      return
    end
    for i, yes in ipairs(res.accessible or {}) do
      if yes then
        reached[names[i]] = (reached[names[i]] or 0) + 1
      end
    end
  end
  local l = {}
  for name, total in pairs(totals) do
    if (reached[name] or 0) < total then
      l[#l + 1] = { name, reached[name] or 0, total }
    end
  end
  table.sort(l, function(a, b) return a[1] < b[1] end)
  transport.send_now({ t = "tra", u = e.unit_number, l = l })
end

---------------------------------------------------------------------------------------------
-- Factorio's trains overview: every train of the force, on every surface

local TRAINS_PER_MESSAGE = 40

-- Factorio's Trains tab lists the trains by route ("Coal Base -> Coal Mine #1 [2]", "[Empty]"):
-- the names of the schedule's stops in order, temporary ones and rails left out, at most
-- ROUTE_STOPS of them and ROUTE_BYTES of names (the client writes "..." when the count says more),
-- and how many named stops the schedule has. Trains of a group share their group's schedule: read
-- once per group (`by_group`, one listing's).
local ROUTE_STOPS = 12
local ROUTE_BYTES = 400
local function route_of(train, by_group)
  local okg, group = pcall(function() return train.group end)
  group = okg and group or ""
  if group ~= "" and by_group[group] then
    return by_group[group]
  end
  local names, n, bytes = {}, 0, 0
  pcall(function()
    for _, rec in pairs(train.get_schedule().get_records() or {}) do
      local name = rec.station
      if not rec.temporary and type(name) == "string" and name ~= "" then
        n = n + 1
        if #names < ROUTE_STOPS and bytes + #name <= ROUTE_BYTES then
          names[#names + 1] = name
          bytes = bytes + #name
        end
      end
    end
  end)
  local route = { names, n }
  if group ~= "" then
    by_group[group] = route
  end
  return route
end

-- [id, state, manual 0/1, the stop it is at or heading for ("" none), group, carriages, front
--  unit, x, y (fixed), surface index, speed, [[item, count] x up to 3], [[fluid, amount] x up to 1],
--  tiles left on its path (-1 none), [route's stop names], how many stops the route has]
local function overview_record(train, by_group)
  local okf, front = pcall(function() return train.front_stock end)
  front = okf and front and front.valid and front or nil
  local p = front and front.position or { x = 0, y = 0 }
  local items, fluids = cargo_of(train)
  local top = {}
  for i = 1, math.min(3, #items) do
    top[i] = { items[i][1], items[i][2] }
  end
  local okg, group = pcall(function() return train.group end)
  local here = stop_name(train.station)
  if here == "" and stop_name(train.path_end_stop) == "" then
    -- Factorio's "No path to X" / "Destination full X" name the stop it is bound for, which has no
    -- path (path_end_stop is nil): the current record's.
    local state = state_name(train)
    if state == "no_path" or state == "destination_full" then
      local okr, rec = pcall(function()
        local schedule = train.get_schedule()
        return schedule.get_record({ schedule_index = schedule.current })
      end)
      if okr and rec and rec.station then
        here = rec.station
      end
    end
  end
  local route = route_of(train, by_group)
  return {
    train.id, state_name(train), train.manual_mode and 1 or 0, here ~= "" and here or stop_name(train.path_end_stop),
    okg and group or "", #train.carriages, front and front.unit_number or 0, world.fixed(p.x), world.fixed(p.y),
    front and front.surface.index or 0, math.floor(train.speed * 1000 + 0.5), top, { fluids[1] },
    path_left(train) or -1, route[1], route[2],
  }
end

-- {}: sends `trl`, every train of the character's force, in parts.
function M.list(cmd)
  local c = puppet.get()
  local force = c and c.force or game.forces.player
  local ok, list = pcall(function() return game.train_manager.get_trains({ force = force }) end)
  local records, by_group = {}, {}
  for _, train in pairs(ok and list or {}) do
    if train.valid then
      records[#records + 1] = overview_record(train, by_group)
    end
  end
  table.sort(records, function(a, b) return a[1] < b[1] end)
  local parts = math.max(1, math.ceil(#records / TRAINS_PER_MESSAGE))
  for part = 1, parts do
    local slice = {}
    for i = (part - 1) * TRAINS_PER_MESSAGE + 1, math.min(part * TRAINS_PER_MESSAGE, #records) do
      slice[#slice + 1] = records[i]
    end
    transport.send_now({ t = "trl", part = part, parts = parts, l = slice })
  end
end

-- {id, auto}: the overview's automatic / manual switch, on any train of the force.
function M.set_mode_by_id(cmd)
  local c = puppet.get()
  local ok, train = pcall(function() return game.train_manager.get_train_by_id(math.floor(tonumber(cmd.id) or 0)) end)
  if not (ok and train and train.valid and c) then
    return puppet.refuse_any("No such train")
  end
  local front = train.front_stock
  if not (front and front.force == c.force) then
    return puppet.refuse_any("Not your train")
  end
  train.manual_mode = not (cmd.auto == 1 or cmd.auto == true)
  -- The overview again, queued like `trains_list` (session.lua): listing every train of a big
  -- base straight from the packet cost each switch a whole list, however many came in a tick.
  requests.handler("trains_list")({ t = "trains_list" })
end

---------------------------------------------------------------------------------------------
-- The overview's Stations tab: the force's stops grouped by name

local STATIONS_MAX = 400
local STATIONS_PER_MESSAGE = 100

-- The units of the force's stops passing one more filter (a set), {} if the API refuses it.
local function stops_where(force, key)
  local ok, list = pcall(function()
    return game.train_manager.get_train_stops({ force = force, [key] = true })
  end)
  local set = {}
  for _, stop in pairs(ok and list or {}) do
    set[stop.unit_number] = true
  end
  return set
end

-- {}: sends `tsl`, the character's force's train stops grouped by surface and name, in parts:
-- [surface index, name, stops, trains (their trains_count), limit (the stops' limits added up, -1
-- when none has one), stops without a limit, stops whose limit the circuit network sets, stops the
-- circuit network disables], at most STATIONS_MAX names. Factorio's "Trains: 2 / 3", its "(Note:
-- Some stops do not have a train limit set)" and the circuit-limit and circuit-disabled icons.
function M.stations(cmd)
  local c = puppet.get()
  local force = c and c.force or game.forces.player
  local ok, stops = pcall(function() return game.train_manager.get_train_stops({ force = force }) end)
  local by_circuit = stops_where(force, "limit_set_by_control_behavior")
  local disabled = stops_where(force, "is_disabled")
  local keyed, out = {}, {}
  for _, stop in pairs(ok and stops or {}) do
    local name = stop.backer_name or ""
    local key = stop.surface.index .. "/" .. name
    local rec = keyed[key]
    if not rec and #out < STATIONS_MAX then
      rec = { stop.surface.index, name, 0, 0, -1, 0, 0, 0 }
      keyed[key] = rec
      out[#out + 1] = rec
    end
    if rec then
      rec[3] = rec[3] + 1
      local okc, count = pcall(function() return stop.trains_count end)
      rec[4] = rec[4] + (okc and count or 0)
      local limit = stop.trains_limit
      if limit == nil or limit >= 4294967295 then
        rec[6] = rec[6] + 1
      else
        rec[5] = math.max(rec[5], 0) + limit
      end
      local unit = stop.unit_number
      rec[7] = rec[7] + (by_circuit[unit] and 1 or 0)
      rec[8] = rec[8] + (disabled[unit] and 1 or 0)
    end
  end
  table.sort(out, function(a, b)
    if a[1] ~= b[1] then
      return a[1] < b[1]
    end
    return a[2] < b[2]
  end)
  local parts = math.max(1, math.ceil(#out / STATIONS_PER_MESSAGE))
  for part = 1, parts do
    local slice = {}
    for i = (part - 1) * STATIONS_PER_MESSAGE + 1, math.min(part * STATIONS_PER_MESSAGE, #out) do
      slice[#slice + 1] = out[i]
    end
    transport.send_now({ t = "tsl", part = part, parts = parts, l = slice })
  end
end

---------------------------------------------------------------------------------------------
-- Train paths on the map: Factorio draws the path of the train whose window is open, and hovering
-- a train stop the paths of the trains heading there (FFF-403).

local PATH_RAILS = 400
local STOP_PATHS = 6
local STOP_PATH_RAILS = 1200

-- A rail's two ends (MapPositions), or nil where the API has none (then its middle is used).
local function rail_ends(rail)
  local ok, a, b = pcall(function()
    return rail.get_rail_end(defines.rail_direction.front).location.position,
      rail.get_rail_end(defines.rail_direction.back).location.position
  end)
  if ok and a and b then
    return a, b
  end
  return nil
end

local function far_end(a, b, from)
  local da = (a.x - from.x) ^ 2 + (a.y - from.y) ^ 2
  local db = (b.x - from.x) ^ 2 + (b.y - from.y) ^ 2
  return da >= db and a or b, da >= db and b or a
end

-- Appends a point (fixed) to the flat list `out` (from index `first`), merging a straight run into
-- its two ends: a point in line with the two before it moves the last one instead.
local function add_point(out, first, p)
  local x, y = world.fixed(p.x), world.fixed(p.y)
  local n = #out
  if n >= first + 1 and out[n - 1] == x and out[n] == y then
    return
  end
  if n >= first + 3 then
    local ax, ay, bx, by = out[n - 3], out[n - 2], out[n - 1], out[n]
    local cross = (bx - ax) * (y - by) - (by - ay) * (x - bx)
    local dot = (bx - ax) * (x - bx) + (by - ay) * (y - by)
    if dot > 0 and math.abs(cross) <= 4 * math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2) then
      out[n - 1], out[n] = x, y
      return
    end
  end
  out[#out + 1] = x
  out[#out + 1] = y
end

-- [train id, x, y, x, y...]: the rails ahead of the train (from LuaRailPath.current, at most
-- `budget`) as the joints between them (fixed), straight runs as their two ends; nil without a path.
local function path_of(train, budget)
  local ok, path = pcall(function() return train.path end)
  if not (ok and path and path.valid) then
    return nil, 0
  end
  local okr, rails, from, size = pcall(function() return path.rails, path.current, path.size end)
  if not okr or not rails then
    return nil, 0
  end
  from = math.max(1, from or 1)
  local last = math.min(size or 0, from + budget - 1)
  local out = { train.id }
  local prev = nil
  for i = from, last do
    local rail = rails[i]
    if rail and rail.valid then
      local a, b = rail_ends(rail)
      if not a then
        add_point(out, 2, rail.position)
        prev = rail.position
      else
        if not prev then
          -- The first rail: in from the end away from the next rail.
          local next_rail = i < last and rails[i + 1] or nil
          local toward = next_rail and next_rail.valid and next_rail.position or b
          local start, finish = far_end(a, b, toward)
          add_point(out, 2, start)
          add_point(out, 2, finish)
          prev = finish
        else
          local finish = far_end(a, b, prev)
          add_point(out, 2, finish)
          prev = finish
        end
      end
    end
  end
  if #out < 5 then
    return nil, 0
  end
  return out, last - from + 1
end

-- The train stop `unit` at x, y (fixed) on surface si (else the character's): train stops can't
-- be found by their unit number alone (no get-by-unit-number flag).
local function stop_at(cmd, c)
  local x, y = tonumber(cmd.x), tonumber(cmd.y)
  local si = tonumber(cmd.si)
  local surface = si and si >= 1 and game.get_surface(math.floor(si)) or c.surface
  if not (x and y and surface) then
    return nil
  end
  local at = { x / 256, y / 256 }
  for _, e in pairs(surface.find_entities_filtered({ area = { { at[1] - 1, at[2] - 1 }, { at[1] + 1, at[2] + 1 } }, type = "train-stop" })) do
    if e.unit_number == math.floor(tonumber(cmd.u) or 0) then
      return e
    end
  end
  return nil
end

-- {id} (a train of the force: the open locomotive's) or {u, x, y, si?} (a train stop: the trains
-- heading there): sends `tpath` {id, u, si, l: [[train id, x, y, ...], ...]}, nothing for a train
-- or stop that isn't the character's force's.
function M.path(cmd)
  local c = puppet.get()
  if not c then
    return
  end
  local id, unit = math.floor(tonumber(cmd.id) or 0), math.floor(tonumber(cmd.u) or 0)
  local list, si = {}, 0
  if id > 0 then
    local ok, train = pcall(function() return game.train_manager.get_train_by_id(id) end)
    local front = ok and train and train.valid and train.front_stock or nil
    if not (front and front.force == c.force) then
      return
    end
    si = front.surface.index
    list[1] = path_of(train, PATH_RAILS)
  elseif unit > 0 then
    local stop = stop_at(cmd, c)
    if not (stop and stop.valid and stop.force == c.force) then
      return
    end
    si = stop.surface.index
    local left = STOP_PATH_RAILS
    local oks, trains = pcall(function() return stop.get_train_stop_trains() end)
    for _, t in ipairs(oks and trains or {}) do
      if #list >= STOP_PATHS or left <= 0 then
        break
      end
      if t.valid and t.path_end_stop == stop then
        local p, used = path_of(t, math.min(PATH_RAILS, left))
        if p then
          list[#list + 1] = p
          left = left - used
        end
      end
    end
  else
    return
  end
  transport.send_now({ t = "tpath", id = id, u = unit, si = si, l = list })
end

---------------------------------------------------------------------------------------------

-- Q20: request an immediate `tr` send on the next tick (e.g. rolling stock recoloured or
-- copy_color_from_train_stop) instead of waiting up to INTERVAL ticks.
function M.mark_dirty()
  local s = storage.f3d
  if s then
    s.trains_dirty = true
    s.trains_now = true
    s.tr_idle = nil
    s.tr_active_tick = game.tick
  end
end

function M.register()
  script.on_event(defines.events.on_entity_renamed, function(event)
    tracker.changed(event.entity)
  end)
  script.on_event(defines.events.on_train_changed_state, function(event)
    local s = storage.f3d
    if s then
      s.trains_ver = (s.trains_ver or 0) + 1
      s.trains_dirty = true
      -- A train near the focus that comes to stand at a stop or leaves it is sent at once: the client's wagon
      -- doors go by it. (Near only: a big network changes states every tick. Slowed down, it waits its turn.)
      local waits, train, f = defines.train_state.wait_station, event.train, s.focus
      if f and train and train.valid and (event.old_state == waits or train.state == waits) and rate.level() < 2 then
        local front = train.front_stock
        local at = front and front.surface_index == s.surface_index and front.position
        if at and math.abs(at.x - f.x) <= f.r and math.abs(at.y - f.y) <= f.r then
          s.trains_now = true
        end
      end
      s.tr_idle = nil
      s.tr_active_tick = game.tick
    end
  end)
  tracker.listeners[#tracker.listeners + 1] = function(entity)
    if entity and entity.valid and ROLLING_STOCK[entity.type] then
      local s = storage.f3d
      if s then
        s.trains_dirty = true
        s.tr_idle = nil
        s.tr_active_tick = game.tick
      end
    end
  end
  tracker.on_stock_recoloured = M.mark_dirty
end

-- (event_gate_exact) The list last sent, by client state: {sig, tick}. Module-local, deciding only whether a
-- packet goes: the movers' list may differ on a peer that joined, so it must not be stored.
local sent_lists = setmetatable({}, { __mode = "k" })

-- Everything a `tr` list says, as one string (event_gate_exact).
local function list_signature(list)
  local parts = {}
  for i, rec in ipairs(list) do
    parts[i] = table.concat({ rec[1], rec[2], rec[3], rec[4], rec[5], tostring(rec[6]), table.concat(rec[7], "/"),
      table.concat(rec[8], "/") }, ":")
  end
  return table.concat(parts, ",")
end

function M.tick()
  local s = storage.f3d
  local gate = perf.on("event_gate")
  local mv_tr = s.mv_scan and s.mv_scan.kinds and s.mv_scan.kinds.tr
  if gate and mv_tr ~= nil and s.tr_last_count ~= nil and mv_tr ~= s.tr_last_count then
    s.trains_dirty = true
    s.tr_idle = nil
    s.tr_active_tick = game.tick
  end
  local interval = INTERVAL
  -- (A train starting off by hand changes no train state: not while the player is in one or drives one from afar.)
  local c = puppet.get()
  local vehicle = c and c.vehicle
  local driving = (vehicle and ROLLING_STOCK[vehicle.type]) or (s.remote_drive and s.remote_drive.loco)
  -- (event_gate_exact: idle trains are looked at as often as ever; an unchanged list goes at the idle interval.)
  local exact = gate and perf.on("event_gate_exact")
  local hush = false
  if gate and not driving and s.tr_idle and not s.trains_dirty
      and game.tick - (s.tr_active_tick or game.tick) >= IDLE_DELAY then
    if exact then
      hush = true
    else
      interval = IDLE_INTERVAL
    end
  end
  local urgent = s.trains_now == true
  if not urgent and not rate.due("tr", interval) then
    return
  end
  s.trains_dirty = nil
  s.trains_now = nil
  local f = s.focus
  local types = registry.rolling_stock_types()
  if #types == 0 then
    rate.read("tr", 0)
    if gate then
      s.tr_idle = true
      s.tr_active_tick = s.tr_active_tick or game.tick
      s.tr_last_count = 0
    end
    return
  end
  -- (one_search: the rolling stock the movers' search found; its count from storage.)
  local surface = world.surface()
  local found, n = movers.found("tr", surface)
  if not found then
    found = surface.find_entities_filtered({
      area = { { f.x - f.r, f.y - f.r }, { f.x + f.r, f.y + f.r } },
      type = types,
    })
  end
  local count = n or #found
  rate.read("tr", count)
  s.tr_last_count = count
  local seen, list = {}, {}
  local moving = false
  local hidden = teams.filter()
  for _, e in pairs(found) do
    local train = not (hidden and hidden(e)) and e.train
    if train and not seen[train.id] then
      seen[train.id] = true
      if train.speed ~= 0 then
        moving = true
      end
      list[#list + 1] = train_record(train)
    end
  end
  -- The movers' list is module-local: a peer that joined searched again and may hold other stock than the
  -- host (one made with no event since the search). Whether the trains are idle goes into storage, so with
  -- the movers' count it is asked of the stock storage kept from that search. (A save from before it kept
  -- none: taken to be moving until the next search.)
  if n then
    local kept = s.mv_scan.tr
    moving = kept == nil
    for _, e in ipairs(kept or {}) do
      local train = e.valid and not (hidden and hidden(e)) and e.train
      if train and train.speed ~= 0 then
        moving = true
        break
      end
    end
  end
  if moving then
    s.tr_idle = nil
    s.tr_active_tick = game.tick
  else
    s.tr_idle = true
    s.tr_active_tick = s.tr_active_tick or game.tick
  end
  table.sort(list, function(a, b) return a[1] < b[1] end)
  if exact then
    local sig = list_signature(list)
    local last = sent_lists[s]
    if hush and last and sig == last.sig and game.tick - last.tick < IDLE_INTERVAL then
      return
    end
    sent_lists[s] = { sig = sig, tick = game.tick }
  else
    sent_lists[s] = nil
  end
  transport.send_now({ t = "tr", l = list })
end

return M
