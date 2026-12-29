-- Modules where the hands can't reach, Factorio 2.x's way (owner's F6): a module held and clicked
-- on a building out of reach, on one seen from the remote view (another surface, a platform's hub)
-- or on a ghost asks for it, and the robots (or a platform's hub) bring it. A ghost keeps the
-- request in its insert plan; a building gets an item request proxy, as a player's does. All of it
-- works without a player in 2.1.23 (LuaEntity.insert_plan, item_request_proxy, create_entity of
-- an item-request-proxy with `modules`). Within reach the module goes straight in, as a click does.
--
-- {u, p, x, y (the target, as `open` finds it), item, q? (quality), s? (a module slot from the
-- machine screen, 1-based), clr? (1: take the requests back: slot s's, or all)}.
--
-- Also the hover panel's answer (`hinfo`, M.hover): modules and their effects, beacons, the
-- electricity Factorio's entity info shows, a roboport's links, what is inside (I2), how far a
-- craft and the burning fuel are (I26) and a crafter's ingredients and products a second (J15).

local entity_ui = require("scripts.entity_ui")
local puppet = require("scripts.puppet")
local transport = require("scripts.transport")
local world = require("scripts.world")
local teams = require("scripts.map_teams")
local alt_mode = require("scripts.alt_mode")
local pipelines = require("scripts.pipelines")
local perf = require("scripts.perf")
local hover_details = require("scripts.hover_details")
local products = require("scripts.products")

local M = {}

-- The module inventory a ghost's entity will have (a built one says so itself). crafter_modules is
-- 2.1's name; 2.0 had one per type.
local INVENTORY = {
  ["assembling-machine"] = { "crafter_modules", "assembling_machine_modules" },
  furnace = { "crafter_modules", "furnace_modules" },
  ["rocket-silo"] = { "crafter_modules", "assembling_machine_modules" },
  ["mining-drill"] = { "mining_drill_modules" },
  lab = { "lab_modules" },
  beacon = { "beacon_modules" },
}

local function try(fn)
  local ok, v = pcall(fn)
  if ok then
    return v
  end
  return nil
end

-- Zero-closure pcall helpers to cut Lua 5.2 closure/GC churn in hover reads.
local function raw_get(obj, field)
  return obj[field]
end
local function raw_call0(obj, method)
  return obj[method]()
end
local function raw_call1(obj, method, arg)
  return obj[method](arg)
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

-- Module-local caches for immutable prototype capabilities and defines.inventory indices.
-- Never touches `storage`, so multiplayer peers stay bit-for-bit deterministic.
local BEACON_RECEIVERS = {
  ["assembling-machine"] = true, furnace = true, lab = true, ["mining-drill"] = true, ["rocket-silo"] = true,
}
local HEAT_TEMP_TYPES = {
  boiler = true, generator = true, reactor = true,
  ["fusion-reactor"] = true, ["fusion-generator"] = true,
  ["heat-pipe"] = true, ["heat-interface"] = true,
}
local proto_caps = {}
local hover_inv_idx = {}
local caps_tick = -1

local function sync_caps_epoch()
  local tick = game and game.tick or -1
  if tick < caps_tick then
    proto_caps = {}
    hover_inv_idx = {}
  end
  caps_tick = tick
end

local function round(v)
  return math.floor(v + 0.5)
end

-- Where a prototype's temperatures stand: a heat pipe, reactor or heat interface has a heat buffer, a machine that runs
-- on heat (the heat exchanger) a heat energy source.
local function heat_prototype(proto)
  return proto and (try_field(proto, "heat_buffer_prototype") or try_field(proto, "heat_energy_source_prototype"))
end

local function get_proto_caps(e)
  sync_caps_epoch()
  local proto = try_field(e, "prototype")
  local pname = proto and try_field(proto, "name")
  if pname and proto_caps[pname] then
    return proto_caps[pname]
  end
  local etype = try_field(e, "type") or ""
  local mod_size = proto and try_field(proto, "module_inventory_size") or 0
  local esrc = proto and try_field(proto, "electric_energy_source_prototype")
  local priority = esrc and try_field(esrc, "usage_priority") or ""
  local electric_input = esrc ~= nil and (priority:find("input", 1, true) ~= nil or priority == "lamp")
  local heat_proto = heat_prototype(proto)
  local min_temp = heat_proto and try_field(heat_proto, "min_working_temperature") or nil
  local has_burner = (proto and try_field(proto, "burner_prototype") ~= nil) or (not electric_input)
  local caps = {
    has_modules = type(mod_size) == "number" and mod_size > 0,
    electric_input = electric_input,
    has_heat = heat_proto ~= nil or HEAT_TEMP_TYPES[etype] == true,
    has_burner = has_burner,
    min_temp = type(min_temp) == "number" and min_temp > 15 and round(min_temp) or nil,
  }
  if pname then
    proto_caps[pname] = caps
  end
  return caps
end

-- {speed, productivity, consumption, pollution, quality} in thousandths, or nil without effects.
local EFFECTS = { { "speed", "sp" }, { "productivity", "pr" }, { "consumption", "co" }, { "pollution", "po" }, { "quality", "q" } }
function M.effects_of(e)
  local fx = try_field(e, "effects")
  if type(fx) ~= "table" then
    return nil
  end
  local out, any = {}, false
  for _, pair in ipairs(EFFECTS) do
    local v = fx[pair[1]]
    if type(v) == "table" then
      v = v.bonus -- 1.1's shape
    end
    if type(v) == "number" and v ~= 0 then
      out[pair[2]] = math.floor(v * 1000 + 0.5)
      any = true
    end
  end
  return any and out or nil
end

-- What Factorio's entity info shows under "Consumes electricity" (H20) for something that draws
-- power: {e (joules in its buffer), b (the buffer's size: the Electricity bar is e / b), mx (Max.
-- consumption: the most it uses with its modules and beacons, plus its drain, in watts), mn (Min.
-- consumption: its drain, watts)}; nil for generators, accumulators and what isn't electric.
function M.electricity(e)
  local size = try_field(e, "electric_buffer_size")
  if type(size) ~= "number" or size <= 0 then
    return nil
  end
  local proto = try_field(e, "prototype")
  local source = try_field(proto, "electric_energy_source_prototype")
  local priority = try_field(source, "usage_priority") or ""
  if not (priority:find("input", 1, true) or priority == "lamp") then
    return nil
  end
  local drain = (try_field(e, "electric_drain") or 0) * 60
  local quality = try_field(e, "quality")
  local usage = try_call1(proto, "get_max_energy_usage", quality)
    or try_field(proto, "energy_usage") or 0
  -- Factorio stops a consumption bonus at -80%.
  local bonus = try_field(e, "consumption_bonus") or 0
  return { e = round(e.energy), b = round(size), mx = round(usage * 60 * math.max(0.2, 1 + bonus) + drain), mn = round(drain) }
end

-- The roboports a roboport's logistic cell is joined to (H14: Factorio draws the links when one is
-- hovered): [x, y, ...] in 1/256 tiles, from LuaLogisticCell.neighbours, so the game's own rule
-- decides; nil when it has no cell.
function M.roboport_links(e)
  if not teams.own(e) then
    return nil -- another team's network isn't the player's to see
  end
  local cell = try(function() return e.logistic_cell end)
  local near = cell and try(function() return cell.neighbours end)
  if type(near) ~= "table" then
    return nil
  end
  local out = {}
  for _, n in pairs(near) do
    local owner = try(function() return n.owner end)
    if owner and owner.valid and owner.type == "roboport" then
      out[#out + 1] = world.fixed(owner.position.x)
      out[#out + 1] = world.fixed(owner.position.y)
    end
  end
  return out
end

-- A logistic chest's network, for the coverage shown while it is hovered: its nearest roboport ([x, y, ...]
-- as M.roboport_links), then the ones that one links to (the client follows the links from there, so a big
-- network's cells aren't all read). nil outside any network and for another team's.
function M.chest_roboports(e)
  local net = teams.own(e) and try(function() return e.logistic_network end)
  local cell = net and try(function() return net.find_cell_closest_to(e.position) end)
  local port = cell and try(function() return cell.owner end)
  if not (port and port.valid and port.type == "roboport") then
    return nil
  end
  local out = { world.fixed(port.position.x), world.fixed(port.position.y) }
  for _, v in ipairs(M.roboport_links(port) or {}) do
    out[#out + 1] = v
  end
  return out
end

-- The inventories the hover panel lists (I2), by entity type: {role, {defines.inventory names,
-- the first that exists}}. By type because the defines share numbers (chest and fuel are both 1),
-- so asking a furnace for its "chest" would hand back its fuel. Modules are `m`; fuel, burnt
-- results and a crafter's output are asked for by their own getters below.
local HOVER_INVENTORIES = {
  container = { { "chest", { "chest" } } },
  ["logistic-container"] = { { "chest", { "chest" } }, { "trash", { "logistic_container_trash" } } },
  ["linked-container"] = { { "chest", { "chest" } } },
  ["infinity-container"] = { { "chest", { "chest" } } },
  ["cargo-wagon"] = { { "cargo", { "cargo_wagon" } } },
  ["artillery-wagon"] = { { "ammo", { "artillery_wagon_ammo" } } },
  ["artillery-turret"] = { { "ammo", { "artillery_turret_ammo" } } },
  ["ammo-turret"] = { { "ammo", { "turret_ammo" } } },
  car = { { "trunk", { "car_trunk" } }, { "ammo", { "car_ammo" } } },
  ["spider-vehicle"] = { { "trunk", { "spider_trunk" } }, { "ammo", { "spider_ammo" } } },
  ["assembling-machine"] = { { "input", { "assembling_machine_input", "crafter_input" } } },
  furnace = { { "input", { "furnace_source", "crafter_input" } } },
  ["rocket-silo"] = { { "input", { "rocket_silo_input", "assembling_machine_input", "crafter_input" } }, { "rocket", { "rocket_silo_rocket" } } },
  lab = { { "input", { "lab_input" } } },
  roboport = { { "robots", { "roboport_robot" } }, { "repair", { "roboport_material" } } },
  ["agricultural-tower"] = { { "input", { "agricultural_tower_input" } }, { "output", { "agricultural_tower_output" } } },
  ["asteroid-collector"] = { { "output", { "asteroid_collector_output" } } },
  ["space-platform-hub"] = { { "chest", { "hub_main" } } },
  ["cargo-landing-pad"] = { { "chest", { "cargo_landing_pad_main" } } },
}
local CRAFTERS = { ["assembling-machine"] = true, furnace = true, ["rocket-silo"] = true }
local FLUID_MACHINES = {
  ["assembling-machine"] = true, furnace = true, ["rocket-silo"] = true,
  ["mining-drill"] = true, ["offshore-pump"] = true, pump = true,
  boiler = true, generator = true, reactor = true,
  ["fusion-reactor"] = true, ["fusion-generator"] = true,
  ["fluid-turret"] = true, thruster = true,
}
local TURRET_TYPES = {
  ["ammo-turret"] = true, ["electric-turret"] = true, ["fluid-turret"] = true, ["artillery-turret"] = true,
}
local POWER_TYPES = {
  generator = true, ["burner-generator"] = true, ["solar-panel"] = true, ["fusion-generator"] = true,
  accumulator = true, ["lightning-attractor"] = true, ["electric-energy-interface"] = true,
}
local ROLLING_STOCK = {
  locomotive = true,
  ["cargo-wagon"] = true,
  ["fluid-wagon"] = true,
  ["artillery-wagon"] = true,
}
-- Kinds of item listed per inventory at most: a mixed chest of a hundred kinds stays one panel.
local HOVER_ITEMS = 30

local function define_of(names)
  for _, name in ipairs(names) do
    local index = try_field(defines.inventory, name)
    if index then
      return index
    end
  end
  return nil
end

local function hover_inv_list(etype)
  sync_caps_epoch()
  local cached = hover_inv_idx[etype]
  if cached ~= nil then
    return cached
  end
  local defs = HOVER_INVENTORIES[etype]
  local resolved = false
  if defs then
    resolved = {}
    for i = 1, #defs do
      local index = define_of(defs[i][2])
      if index then
        resolved[#resolved + 1] = { defs[i][1], index }
      end
    end
  end
  hover_inv_idx[etype] = resolved
  return resolved
end

-- [[name, count, quality?], ...] totals per item, or nil when empty.
local function totals(inventory)
  if not inventory then
    return nil
  end
  local out = {}
  for _, it in pairs(try_call0(inventory, "get_contents") or {}) do
    if #out >= HOVER_ITEMS then
      break
    end
    local row = { it.name, it.count }
    local quality = type(it.quality) == "string" and it.quality or (it.quality and it.quality.name)
    if quality and quality ~= "normal" then
      row[3] = quality
    end
    out[#out + 1] = row
  end
  return #out > 0 and out or nil
end

-- Sums item counts across one or more `get_contents()` lists into a `totals`-shaped array, sorted
-- descending by count (ties by name then quality), capped at HOVER_ITEMS; nil when empty.
local function aggregate_items(lists)
  local sums = {}
  for _, list in ipairs(lists) do
    for _, it in pairs(list or {}) do
      if type(it) == "table" and it.name and type(it.count) == "number" and it.count > 0 then
        local quality = type(it.quality) == "string" and it.quality or (it.quality and it.quality.name) or "normal"
        local key = it.name .. "\0" .. quality
        local row = sums[key]
        if row then
          row.count = row.count + it.count
        else
          sums[key] = { name = it.name, count = it.count, quality = quality }
        end
      end
    end
  end
  local rows = {}
  for _, row in pairs(sums) do
    rows[#rows + 1] = row
  end
  if #rows == 0 then
    return nil
  end
  table.sort(rows, function(a, b)
    if a.count ~= b.count then
      return a.count > b.count
    end
    if a.name ~= b.name then
      return a.name < b.name
    end
    return a.quality < b.quality
  end)
  local out = {}
  for i = 1, math.min(#rows, HOVER_ITEMS) do
    local r = rows[i]
    local entry = { r.name, r.count }
    if r.quality ~= "normal" then
      entry[3] = r.quality
    end
    out[#out + 1] = entry
  end
  return out
end

-- Q23: train-wide cargo, artillery ammo, locomotive fuel and burnt results when hovering any
-- rolling stock (`/f3d-perf train_hover_all`).
local function train_hover_inventories(train)
  local out = {}
  local cargo = aggregate_items({ try(function() return train.get_contents() end) })
  if cargo then
    out[#out + 1] = { "cargo", cargo }
  end
  local fuel_lists, burnt_lists, ammo_lists = {}, {}, {}
  local seen_loco = {}
  local fuel_idx = define_of({ "fuel" })
  local burnt_idx = define_of({ "burnt_result" })
  local ammo_idx = define_of({ "artillery_wagon_ammo" })
  local function add_loco(loco)
    if not loco or not try(function() return loco.valid end) then
      return
    end
    local key = try(function() return loco.unit_number end) or loco
    if seen_loco[key] then
      return
    end
    seen_loco[key] = true
    local finv = try(function() return loco.get_fuel_inventory() end)
      or (fuel_idx and try(function() return loco.get_inventory(fuel_idx) end))
    if finv then
      local fc = try(function() return finv.get_contents() end)
      if fc then
        fuel_lists[#fuel_lists + 1] = fc
      end
    end
    local binv = try(function() return loco.get_burnt_result_inventory() end)
      or (burnt_idx and try(function() return loco.get_inventory(burnt_idx) end))
    if binv then
      local bc = try(function() return binv.get_contents() end)
      if bc then
        burnt_lists[#burnt_lists + 1] = bc
      end
    end
  end
  local locos = try(function() return train.locomotives end)
  if type(locos) == "table" then
    for _, loco in ipairs(locos.front_movers or {}) do
      add_loco(loco)
    end
    for _, loco in ipairs(locos.back_movers or {}) do
      add_loco(loco)
    end
  end
  local carriages = try(function() return train.carriages end) or {}
  for _, c in ipairs(carriages) do
    if try(function() return c.valid end) then
      local ctype = try(function() return c.type end)
      if ctype == "locomotive" then
        add_loco(c)
      elseif ctype == "artillery-wagon" and ammo_idx then
        local ainv = try(function() return c.get_inventory(ammo_idx) end)
        if ainv then
          local ac = try(function() return ainv.get_contents() end)
          if ac then
            ammo_lists[#ammo_lists + 1] = ac
          end
        end
      end
    end
  end
  local ammo = aggregate_items(ammo_lists)
  if ammo then
    out[#out + 1] = { "ammo", ammo }
  end
  local fuel = aggregate_items(fuel_lists)
  if fuel then
    out[#out + 1] = { "fuel", fuel }
  end
  local burnt = aggregate_items(burnt_lists)
  if burnt then
    out[#out + 1] = { "burnt", burnt }
  end
  return #out > 0 and out or nil
end

-- A recipe can consume and produce the same fluid. Only trust an unambiguous
-- direction from this live storage's connections, including on flipped machines.
local function fluid_role(e, i)
  local role
  for _, c in pairs(e.get_fluid_box_pipe_connections(i) or {}) do
    local flow = c.flow_direction
    if (flow ~= "input" and flow ~= "output") or (role and role ~= flow) then
      return nil
    end
    role = flow
  end
  return role
end

local function entity_fluids(e, fcount)
  local with_roles = FLUID_MACHINES[e.type]
  local fl = {}
  local n = fcount
  if n == nil then
    n = try_field(e, "fluids_count") or 0
  end
  if n <= 0 then
    return nil
  end
  for i = 1, n do
    local fluid = try_call1(e, "get_fluid", i)
    local cap = try_call1(e, "get_fluid_capacity", i)
    local name = fluid and fluid.name
    if not name and with_roles then
      local filter = try_call1(e, "get_fluid_filter", i)
      name = filter and filter.name
    end
    if name and name ~= "" then
      local ok_r, role = false, nil
      if with_roles then
        ok_r, role = pcall(fluid_role, e, i)
      end
      fl[#fl + 1] = {
        fluid = name,
        amount = fluid and math.floor((fluid.amount or 0) + 0.5) or 0,
        capacity = type(cap) == "number" and math.floor(cap + 0.5) or 0,
        temperature = fluid and math.floor((fluid.temperature or 15) + 0.5) or nil,
        role = ok_r and role or nil,
      }
    end
  end
  return #fl > 0 and fl or nil
end

-- Q23: train-wide fluid totals across all fluid wagons, weighted average temperature per fluid.
local function train_hover_fluids(train)
  local wagons = try(function() return train.fluid_wagons end) or {}
  local by_name, order = {}, {}
  for _, w in ipairs(wagons) do
    if try(function() return w.valid end) then
      local n = try(function() return w.fluids_count end) or 0
      for i = 1, n do
        local fluid = try(function() return w.get_fluid(i) end)
        local cap = try(function() return w.get_fluid_capacity(i) end)
        if fluid and fluid.name then
          local amt = fluid.amount or 0
          local cap_n = type(cap) == "number" and cap or 0
          local temp = fluid.temperature
          local acc = by_name[fluid.name]
          if not acc then
            acc = { fluid = fluid.name, amount = 0, capacity = 0, temp_sum = 0, temp_amt = 0, temp_last = nil }
            by_name[fluid.name] = acc
            order[#order + 1] = acc
          end
          acc.amount = acc.amount + amt
          acc.capacity = acc.capacity + cap_n
          if type(temp) == "number" then
            acc.temp_last = temp
            if amt > 0 then
              acc.temp_sum = acc.temp_sum + temp * amt
              acc.temp_amt = acc.temp_amt + amt
            end
          end
        end
      end
    end
  end
  if #order == 0 then
    return nil
  end
  table.sort(order, function(a, b)
    if a.amount ~= b.amount then
      return a.amount > b.amount
    end
    return a.fluid < b.fluid
  end)
  local fl = {}
  for _, acc in ipairs(order) do
    local avg_temp = acc.temp_amt > 0 and (acc.temp_sum / acc.temp_amt) or (acc.temp_last or 15)
    fl[#fl + 1] = {
      fluid = acc.fluid,
      amount = math.floor(acc.amount + 0.5),
      capacity = math.floor(acc.capacity + 0.5),
      temperature = math.floor(avg_temp + 0.5),
    }
  end
  return fl
end

-- What is inside, as Factorio's entity info lists it (I2): [[role, [[name, count, quality?], ...]],
-- ...] in the panel's order, empty inventories left out; nil when there is nothing. Only the
-- hovered entity is read, about once a second (requests.lua's budget).
function M.hover_inventories(e, skip_burner)
  if perf.on("train_hover_all") and ROLLING_STOCK[e.type] then
    local train = try_field(e, "train")
    if train and try_field(train, "valid") then
      return train_hover_inventories(train)
    end
  end
  local out = {}
  local function add(role, inventory)
    local list = totals(inventory)
    if list then
      out[#out + 1] = { role, list }
    end
  end
  local defs = hover_inv_list(e.type)
  if defs then
    for i = 1, #defs do
      local pair = defs[i]
      add(pair[1], try_call1(e, "get_inventory", pair[2]))
    end
  end
  if CRAFTERS[e.type] then
    add("output", try_call0(e, "get_output_inventory"))
  end
  if not skip_burner then
    add("fuel", try_call0(e, "get_fuel_inventory"))
    add("burnt", try_call0(e, "get_burnt_result_inventory"))
  end
  return #out > 0 and out or nil
end

-- Only group known Factorio states. For example low_power can still advance
-- the craft, and frozen stays unclassified.
local CRAFT_STATE = {
  working = "working", normal = "working", charging = "working", discharging = "working",
  full_output = "full", full_burnt_result_output = "full",
  waiting_for_space_in_destination = "full", fully_charged = "full",
  no_power = "power", not_plugged_in_electric_network = "power",
  no_ingredients = "idle", item_ingredient_shortage = "idle", fluid_ingredient_shortage = "idle",
  no_recipe = "idle", recipe_not_researched = "idle", no_fuel = "idle",
  disabled_by_control_behavior = "idle", disabled_by_script = "idle",
  no_minable_resources = "idle", missing_required_fluid = "idle",
  missing_science_packs = "idle", no_research_in_progress = "idle",
  no_input_fluid = "idle", no_ammo = "idle", no_modules_to_transmit = "idle",
  waiting_for_source_items = "idle", low_temperature = "idle",
  networks_disconnected = "idle", not_connected_to_rail = "idle",
}
local status_names
local function craft_status(e)
  if not status_names then
    status_names = {}
    for name, value in pairs(defines.entity_status) do
      status_names[value] = name
    end
  end
  return status_names[e.status]
end

-- LuaEntity.effects omits quality below zero. Recover only the installed modules'
-- signed penalty on machines with no beacons. Never assume normal effects for a
-- higher-quality module or a partial set when a mod does not expose effects.
local function module_penalty(modules)
  local sum = 0
  for _, row in ipairs(modules) do
    local item = prototypes.item[row[1]]
    local effects = try(function() return item.get_module_effects(row[3] or "normal") end)
    if not effects and not row[3] then
      effects = item.module_effects
    end
    if type(effects) ~= "table" then
      return nil
    end
    sum = sum + (effects.quality or 0) * row[2]
  end
  local q = round(sum * 1000)
  return q < 0 and q or nil
end

local function proto_name(v)
  if type(v) == "table" or type(v) == "userdata" then
    return try(function() return v.name end)
  end
  return type(v) == "string" and v or nil
end

local function quality_name(v)
  local q = proto_name(v)
  return (q and q ~= "" and q ~= "normal") and q or nil
end

-- Read the entity itself: a prototype's base health misses quality, and completed
-- crafts cannot be inferred from the contents of an output an inserter can empty.
local function entity_details(msg, e, caps)
  local ok_st, st_name = pcall(craft_status, e)
  msg.reason = ok_st and st_name or nil
  msg.st = CRAFT_STATE[msg.reason]
  local proto = try_field(e, "prototype")
  if msg.el then
    local epj = try_field(e, "electric_emissions_per_joule")
    local rate = epj and try_field(epj, "pollution")
    if type(rate) == "number" then
      local val = round(rate * (msg.el.mx - msg.el.mn) * 60 * 1000)
      if val ~= 0 then
        msg.pollution = val
      end
    end
  else
    local bp = proto and try_field(proto, "burner_prototype")
    local epj = bp and try_field(bp, "emissions_per_joule")
    local rate = epj and try_field(epj, "pollution")
    local usage = type(rate) == "number" and rate ~= 0 and (
      try_call1(proto, "get_max_energy_usage", try_field(e, "quality"))
      or try_field(proto, "energy_usage")
    ) or nil
    if type(usage) == "number" and usage > 0 then
      local co = msg.eff and msg.eff.co and (msg.eff.co / 1000) or (try_field(e, "consumption_bonus") or 0)
      local po = msg.eff and msg.eff.po and (msg.eff.po / 1000) or (try_field(e, "pollution_bonus") or 0)
      local val = round(rate * usage * 3600 * math.max(0.2, 1 + co) * math.max(0.2, 1 + po) * 1000)
      if val ~= 0 then
        msg.pollution = val
      end
    end
  end
  if CRAFTERS[e.type] then
    local finished = try_field(e, "products_finished")
    if type(finished) == "number" and finished >= 0 then
      msg.finished = math.floor(finished)
    end
  end
  local last_player = try_field(e, "last_user")
  local last = last_player and try_field(last_player, "name")
  if type(last) == "string" and last ~= "" then
    msg.last = last
  end
  local health = try_field(e, "health")
  local maximum = try_field(e, "max_health")
    or (proto and try_call1(proto, "get_max_health", try_field(e, "quality")))
  if type(health) == "number" and type(maximum) == "number" and maximum > 0 then
    msg.hp, msg.maxhp = math.max(0, round(health)), math.max(1, round(maximum))
  end
  if TURRET_TYPES[e.type] then
    local kills = try_field(e, "kills")
    if type(kills) == "number" and kills >= 0 then
      msg.kills = math.floor(kills)
    end
  end
  if e.type == "inserter" then
    local st = try_field(e, "held_stack")
    if st and try_field(st, "valid_for_read") and type(st.name) == "string" and st.name ~= "" then
      local row = { st.name, math.max(1, math.floor(tonumber(st.count) or 1)) }
      local q = quality_name(try_field(st, "quality"))
      if q then
        row[3] = q
      end
      msg.held = row
    end
  end
  if not caps or caps.has_heat then
    local temp = try_field(e, "temperature")
    if type(temp) == "number" then
      local hbp = heat_prototype(proto)
      local tmax = hbp and try_field(hbp, "max_temperature") or 0
      local row = { round(temp), math.max(0, round(type(tmax) == "number" and tmax or 0)) }
      if caps and caps.min_temp then
        row[3] = caps.min_temp
      end
      msg.temp = row
    end
  end
  if POWER_TYPES[e.type] then
    local pw = {}
    local out_j = try_field(e, "power_production")
    local max_j = (proto and try_call1(proto, "get_max_power_output", try_field(e, "quality")))
      or (proto and try_field(proto, "max_power_output"))
    if e.type == "solar-panel" and type(max_j) == "number" and max_j > 0 then
      local surf = try_field(e, "surface")
      local sol_mul = surf and try_field(surf, "solar_power_multiplier")
      if type(sol_mul) == "number" and sol_mul >= 0 then
        max_j = max_j * sol_mul
        if math.abs(sol_mul - 1) > 0.001 then
          pw.sol = round(sol_mul * 1000)
        end
      end
    end
    local max_w = type(max_j) == "number" and max_j > 0 and round(max_j * 60) or 0
    local out_w = type(out_j) == "number" and out_j >= 0 and round(out_j * 60) or nil
    if max_w > 0 then
      pw.max = max_w
    end
    if out_w ~= nil and (max_w > 0 or out_w > 0) then
      pw.out = out_w
    end
    if e.type == "electric-energy-interface" then
      local in_j = try_field(e, "power_usage")
      if type(in_j) == "number" and in_j > 0 then
        pw["in"] = round(in_j * 60)
      end
    end
    if e.type == "accumulator" or e.type == "lightning-attractor" or e.type == "electric-energy-interface" then
      local buf = try_field(e, "electric_buffer_size")
      if type(buf) == "number" and buf > 0 then
        pw.e = math.max(0, round(try_field(e, "energy") or 0))
        pw.b = math.max(1, round(buf))
      end
    end
    if next(pw) then
      msg.pw = pw
    end
  end
end

-- A crafter's craft for the hover panel's bar (I26): `pr` how far (thousandths) and `ps` how much a
-- second of game time makes at 60 UPS (thousandths: its crafting speed with modules and beacons
-- over the recipe's time), so the client draws the bar on between answers.
local function crafting(msg, e)
  local progress = try_field(e, "crafting_progress")
  if type(progress) ~= "number" then
    return nil, nil, nil
  end
  msg.pr = math.max(0, math.min(1000, math.floor(progress * 1000 + 0.5)))
  local ps, recipe, energy, speed = M.progress_rate(e, msg)
  msg.ps = ps
  return recipe, energy, speed
end

local function machine_progress(msg, e)
  if CRAFTERS[e.type] then
    local recipe, energy, speed = crafting(msg, e)
    msg.io = M.rates(e, recipe, energy, speed)
    return
  end
  if e.type == "mining-drill" then
    local base = try(function() return e.prototype.mining_speed end)
    local sb = try(function() return e.speed_bonus end) or 0
    local speed = type(base) == "number" and (base * math.max(0.2, 1 + sb)) or 0
    if speed > 0 then
      msg.cs = math.max(1, round(speed * 1000))
    end
    local target = try(function() return e.mining_target end)
    if target and try(function() return target.valid end) then
      local mp = try(function() return target.prototype.mineable_properties end)
      local mtime = mp and type(mp.mining_time) == "number" and mp.mining_time > 0 and mp.mining_time or 1
      local raw_prog = try(function() return e.mining_progress end)
      if type(raw_prog) == "number" then
        msg.pr = math.max(0, math.min(1000, round((raw_prog / mtime) * 1000)))
      end
      if speed > 0 then
        msg.ms = math.max(1, round(mtime * 1000 / speed))
        if msg.pr ~= nil then
          msg.ps = math.max(0, round(speed / mtime * 1000))
        end
        local io_i, io_o = {}, {}
        local req_fluid = mp and mp.required_fluid
        local req_amt = mp and tonumber(mp.fluid_amount) or 0
        if type(req_fluid) == "string" and req_fluid ~= "" and req_amt > 0 then
          io_i[#io_i + 1] = { "fluid", req_fluid, math.max(0, round((req_amt / 10) * (speed / mtime) * 1000)) }
        end
        local yield = 1
        local inf = try(function() return target.prototype.infinite_resource end)
        local norm = try(function() return target.prototype.normal_resource_amount end)
        local tamt = try(function() return target.amount end)
        if inf and type(norm) == "number" and norm > 0 and type(tamt) == "number" then
          yield = tamt / norm
        end
        local prod = math.max(0, try(function() return e.productivity_bonus end) or 0)
        for _, p in ipairs((mp and mp.products) or {}) do
          io_o[#io_o + 1] = products.rate(p, yield * speed / mtime, prod)
        end
        if #io_i > 0 or #io_o > 0 then
          msg.io = { i = io_i, o = io_o }
        end
      end
    end
  elseif e.type == "lab" then
    local base = try(function() return e.prototype.get_researching_speed(e.quality) end)
      or try(function() return e.prototype.researching_speed end)
      or try(function() return e.researching_speed end)
    local sb = try(function() return e.speed_bonus end) or 0
    local fm = try(function() return e.force.laboratory_speed_modifier end) or 0
    local speed = type(base) == "number" and (base * math.max(0.2, 1 + sb) * (1 + fm)) or 0
    if speed > 0 then
      msg.cs = math.max(1, round(speed * 1000))
    end
    local tech = try(function() return e.force.current_research end)
    if tech and speed > 0 then
      local u_energy = try(function() return tech.research_unit_energy end)
      if type(u_energy) == "number" and u_energy > 0 then
        local cycle_sec = (u_energy / 60) / speed
        msg.ms = math.max(1, round(cycle_sec * 1000))
        local prog = try(function() return e.force.research_progress end)
        if type(prog) == "number" then
          msg.pr = math.max(0, math.min(1000, round(prog * 1000)))
          local ucount = math.max(1, try(function() return tech.research_unit_count end) or 1)
          msg.ps = math.max(0, round(1000 / (cycle_sec * ucount)))
        end
        local drain_pct = try(function() return e.prototype.science_pack_drain_rate_percent end) or 100
        local io_i = {}
        for _, ing in ipairs(try(function() return tech.research_unit_ingredients end) or {}) do
          io_i[#io_i + 1] = {
            ing.type or "item",
            ing.name,
            math.max(0, round((ing.amount or 1) * (drain_pct / 100) / cycle_sec * 1000)),
          }
        end
        if #io_i > 0 then
          msg.io = { i = io_i, o = {} }
        end
      end
    end
  elseif e.type == "offshore-pump" or e.type == "pump" then
    local pump_speed = try(function() return e.prototype.get_pumping_speed(e.quality) end)
      or try(function() return e.prototype.pumping_speed end)
    if type(pump_speed) == "number" and pump_speed > 0 then
      msg.cs = math.max(1, round(pump_speed * 60 * 1000))
      if e.type == "offshore-pump" then
        local fname = (msg.fl and msg.fl[1] and msg.fl[1].fluid)
          or (msg.fseg and msg.fseg[1] ~= "" and msg.fseg[1])
          or nil
        if fname then
          msg.io = { i = {}, o = { { "fluid", fname, msg.cs } } }
        end
      end
    end
  end
end

-- Thousandths of a craft a second of game time makes: crafting speed / the recipe's energy; nil
-- without a recipe.
function M.progress_rate(e, hover)
  local recipe = try_call0(e, "get_recipe")
  if not recipe and e.type == "furnace" then
    recipe = try_field(e, "previous_recipe")
    local rname = recipe and try_field(recipe, "name")
    local name = recipe and (type(rname) == "string" and rname or try_field(rname, "name"))
    local force = try_field(e, "force")
    local frecipes = force and try_field(force, "recipes")
    recipe = name and frecipes and try_field(frecipes, name) or nil
  end
  local energy = recipe and try_field(recipe, "energy")
  local speed = try_field(e, "crafting_speed")
  if type(energy) ~= "number" or energy <= 0 or type(speed) ~= "number" then
    return nil, recipe, energy, speed
  end
  -- Do not invert the rounded ps to display a duration: 8 s at 0.75x
  -- rounds to ps=94, which would display 10.6 s instead of 10.7 s.
  if hover and speed > 0 then
    hover.cs = math.max(1, math.floor(speed * 1000 + 0.5))
    hover.ms = math.max(1, math.floor(energy * 1000 / speed + 0.5))
  end
  return math.floor(speed / energy * 1000 + 0.5), recipe, energy, speed
end

-- What a crafting machine takes and makes a second, running flat out at its speed now (J15: Factorio's
-- entity info lists a machine's ingredients and products per second): {i = [[type, name, thousandths
-- a second], ...], o = [... each with its chance as a fourth value when it isn't certain]}, nil without a recipe (a
-- furnace's last one counts, as its Alt-mode icon).
-- The crafting speed has its modules' and beacons' speed in it; each product gains the machine's
-- productivity (modules, beacons, the recipe's research), up to the recipe's cap, except the part
-- ignored_by_productivity, and counts at its chance, with extra_count_fraction (products.lua).
function M.rates(e, recipe, energy, speed)
  if not CRAFTERS[e.type] then
    return nil
  end
  if recipe == nil then
    recipe = alt_mode.shown_recipe(e)
    energy = recipe and try_field(recipe, "energy")
    speed = try_field(e, "crafting_speed")
  end
  if type(energy) ~= "number" or energy <= 0 or type(speed) ~= "number" or speed <= 0 then
    return nil
  end
  local crafts = speed / energy
  local prod = try_field(e, "productivity_bonus")
  prod = type(prod) == "number" and math.max(0, prod) or 0
  local rproto = try_field(recipe, "prototype")
  local cap = rproto and try_field(rproto, "maximum_productivity")
  if type(cap) == "number" then
    prod = math.min(prod, cap)
  end
  local function per_second(amount)
    return math.floor(amount * crafts * 1000 + 0.5)
  end
  local i, o = {}, {}
  for _, x in ipairs(try_field(recipe, "ingredients") or {}) do
    i[#i + 1] = { x.type or "item", x.name, per_second(x.amount or 0) }
  end
  for _, x in ipairs(try_field(recipe, "products") or {}) do
    o[#o + 1] = products.rate(x, crafts, prod)
  end
  if #i == 0 and #o == 0 then
    return nil
  end
  return { i = i, o = o }
end

-- What Factorio's entity info shows for a machine with module slots or a beacon (G12), answering
-- the client's `hinfo` {q, u, p, x, y} for the entity under the mouse: `hinfo` {q, u, eff? (its
-- effects: a machine's from its modules and beacons; a beacon's its modules' sum, before the
-- distribution effectivity, as 2.1.23 reports it), m? (its modules
-- [[name, count, quality?], ...]), b? (beacons reaching a machine), n? (machines a beacon reaches),
-- de? (a beacon's distribution effectivity, thousandths), el? (its electricity, M.electricity),
-- rn? (a roboport's links to other roboports, M.roboport_links; a logistic chest's roboports, M.chest_roboports), ln? (a roboport's or logistic
-- chest's logistic network, filter or active requests), inv? (what is inside,
-- M.hover_inventories), reason? finished? last? hp? maxhp? (a crafter's status, count, last player
-- and health), pr? ps? (its progress and rate), bn? (the burning fuel left,
-- thousandths), io? (a crafter's ingredients and products a second, M.rates), pl? ([extent, limit] of a
-- pipe's, pipe to ground's or storage tank's pipeline, tiles: Factorio's "Pipeline extent: 333/320", L11),
-- ox? (1: that pipeline is overextended), fseg? ([fluid or "", amount, capacity, temperature] of its first fluid segment),
-- ra? (a resource's amount now, L6), rq? pu? ow? (a ghost's or an item
-- request proxy's pending deliveries and pickups, and what robots are bringing it: request_info, QOL E4)}.
-- Reads only.
local function logistic_requests(e)
  local secs = try(function() return e.get_logistic_sections() end)
  if not secs then
    return nil
  end
  local list = try(function() return secs.sections end)
  if type(list) ~= "table" then
    local first = try(function() return secs.get_section(1) end)
    list = first and { first } or {}
  end
  local req = {}
  for _, sec in ipairs(list) do
    local active = try(function() return sec.active end)
    if active ~= false then
      local mult = tonumber(try(function() return sec.multiplier end)) or 1
      for _, flt in pairs(try(function() return sec.filters end) or {}) do
        local v = flt and flt.value
        local vtype = v and v.type
        local iname = v and (vtype == nil or vtype == "item") and proto_name(v.name)
        if iname and iname ~= "" then
          local min_c = math.max(0, math.floor((tonumber(flt.min) or 0) * mult + 0.5))
          local max_v = tonumber(flt.max)
          local max_c = max_v and math.floor(max_v * mult + 0.5) or -1
          local rec = { iname, min_c, max_c }
          local q = proto_name(v.quality)
          if q and q ~= "" and q ~= "normal" then
            rec[4] = q
          end
          req[#req + 1] = rec
          if #req >= 12 then
            return req
          end
        end
      end
    end
  end
  return #req > 0 and req or nil
end

local function logistic_hover_info(e)
  local is_ghost = e.type == "entity-ghost"
  local etype = is_ghost and try(function() return e.ghost_prototype.type end) or e.type
  if etype ~= "roboport" and etype ~= "logistic-container" then
    return nil
  end
  local cell = etype == "roboport" and try_field(e, "logistic_cell") or nil
  local net = not is_ghost and (try_field(e, "logistic_network") or (cell and try_field(cell, "logistic_network"))) or nil
  local valid_net = net and try_field(net, "valid")
  local id = valid_net and (try_field(net, "network_id") or 0) or 0
  if etype == "roboport" then
    if id == 0 then
      return { id = 0 }
    end
    local net_name = try_field(net, "custom_name") or ""
    if not cell then
      cell = try_field(e, "logistic_cell")
    end
    local charging = cell and (try(function() return cell.charging_robot_count end)
      or try(function() return #cell.charging_robots end)) or 0
    local to_charge = cell and (try(function() return cell.to_charge_robot_count end)
      or try(function() return #cell.to_charge_robots end)) or 0
    return {
      id = id,
      name = net_name,
      log = {
        try(function() return net.available_logistic_robots end) or 0,
        try(function() return net.all_logistic_robots end) or 0,
      },
      con = {
        try(function() return net.available_construction_robots end) or 0,
        try(function() return net.all_construction_robots end) or 0,
      },
      ch = { charging, to_charge },
    }
  end
  local mode = is_ghost and try(function() return e.ghost_prototype.logistic_mode end)
    or try(function() return e.prototype.logistic_mode end)
    or ""
  local net_name = id ~= 0 and (try(function() return net.custom_name end) or "") or ""
  local ln = { id = id, name = net_name, mode = mode }
  if mode == "storage" then
    local flt = try(function() return e.get_filter(1) end)
    local fname = flt and proto_name(try(function() return flt.name end))
    if fname and fname ~= "" then
      ln.f = fname
      local fq = proto_name(try(function() return flt.quality end))
      if fq and fq ~= "" and fq ~= "normal" then
        ln.fq = fq
      end
    end
  elseif mode == "requester" or mode == "buffer" then
    ln.req = logistic_requests(e)
  end
  return ln
end

-- QOL E4 (perf ghost_info): what a ghost, or a building's item request proxy, is waiting for, as Factorio's
-- tooltips list it. rq: the pending deliveries ([name, count, quality?] rows: a ghost's item_requests, the
-- modules asked for with it; a proxy's item_requests); pu: a proxy's pending pickups (its removal_plan);
-- ow: what construction robots of the networks round it are bringing now (their robot_order_queue: a
-- construct order for the ghost, the item that builds it; a deliver_items order for its proxy, that item and
-- count). The robots are read only while some are busy and at most ROBOTS_READ of them (the hovered entity's
-- answer comes once a second); more than that and `ow` is left out.
local ROBOTS_READ = 600
local OT = defines.robot_order_type or {}

local function add_count(rows, by, name, count, quality)
  if not name or name == "" or not count or count <= 0 then
    return
  end
  local key = name .. "/" .. (quality or "")
  local row = by[key]
  if row then
    row[2] = row[2] + count
    return
  end
  row = { name, count, quality }
  by[key] = row
  rows[#rows + 1] = row
end

-- ItemWithQualityCounts ({name, count, quality}) as rows.
local function count_rows(list)
  local rows, by = {}, {}
  for _, it in pairs(list or {}) do
    add_count(rows, by, proto_name(it.name), math.floor(tonumber(it.count) or 0), quality_name(it.quality))
  end
  return #rows > 0 and rows or nil
end

-- BlueprintInsertPlans as rows, a stack position's count each.
local function plan_rows(plans)
  local rows, by = {}, {}
  for _, plan in pairs(plans or {}) do
    local id = plan.id or {}
    local n = 0
    local items = plan.items or {}
    for _, at in pairs(items.in_inventory or {}) do
      n = n + (at.count or 1)
    end
    n = n + (items.grid_count or 0)
    add_count(rows, by, proto_name(id.name), n, quality_name(id.quality))
  end
  return #rows > 0 and rows or nil
end

local function on_the_way(e, proxy)
  local nets = try(function() return e.surface.find_logistic_networks_by_construction_area(e.position, e.force) end) or {}
  local built_by
  if e.type == "entity-ghost" then
    local items = try(function() return e.ghost_prototype.items_to_place_this end) or {}
    built_by = items[1] and proto_name(items[1].name or items[1])
  end
  local rows, by, read = {}, {}, 0
  for _, net in pairs(nets) do
    local busy = (try(function() return net.all_construction_robots end) or 0)
      - (try(function() return net.available_construction_robots end) or 0)
    if busy > 0 then
      local robots = try(function() return net.construction_robots end) or {}
      if read + #robots > ROBOTS_READ then
        return nil
      end
      read = read + #robots
      for _, robot in pairs(robots) do
        for _, order in pairs(try(function() return robot.robot_order_queue end) or {}) do
          local target = order.target
          local valid = target and target.valid
          if valid and order.type == OT.construct and built_by and target == e then
            add_count(rows, by, built_by, 1, quality_name(try(function() return e.quality end)))
          elseif valid and proxy and order.type == OT.deliver_items and target == proxy then
            local it = order.target_item or {}
            add_count(rows, by, proto_name(it.name), math.floor(tonumber(order.target_count) or 1), quality_name(it.quality))
          end
        end
      end
    end
  end
  return #rows > 0 and rows or nil
end

local function request_info(msg, e)
  if not perf.on("ghost_info") then
    return
  end
  local proxy = e.type ~= "entity-ghost" and try(function() return e.item_request_proxy end) or nil
  proxy = proxy and proxy.valid and proxy or nil
  if e.type == "entity-ghost" then
    msg.rq = count_rows(try(function() return e.item_requests end))
  elseif proxy then
    msg.rq = count_rows(try(function() return proxy.item_requests end))
    msg.pu = plan_rows(try(function() return proxy.removal_plan end))
  else
    return
  end
  msg.ow = on_the_way(e, proxy)
end

local function fluid_segment(e, fcount)
  local count = fcount
  if count == nil then
    count = try_field(e, "fluids_count") or 0
  end
  if count <= 0 then
    return nil
  end
  local ok, seg = pcall(entity_ui.pipeline_info, e)
  if not (ok and seg) then
    return nil
  end
  local f = try_call1(e, "get_fluid_segment_fluid", 1)
  local temp = f and try_field(f, "temperature")
  seg[4] = type(temp) == "number" and math.floor(temp + 0.5) or 15
  return seg
end

function M.hover(cmd)
  local q = math.floor(tonumber(cmd.q) or 0)
  local e = puppet.find_target(world.surface(), cmd)
  local msg = { t = "hinfo", q = q, u = math.floor(tonumber(cmd.u) or 0) }
  if e and e.valid and e.type == "resource" then
    msg.ra = try_field(e, "amount")
  elseif e and e.valid and pipelines.SET[e.type] then
    local extent = pipelines.extent(e)
    if extent then
      msg.pl = { extent, pipelines.limit() }
    end
    msg.ox = pipelines.overextended(e) and 1 or nil
    msg.fseg = fluid_segment(e)
    if e.type == "infinity-pipe" then
      hover_details.fill_infinity_pipe(msg, e)
    end
  elseif e and e.valid and e.type == "entity-ghost" then
    msg.ln = logistic_hover_info(e)
    request_info(msg, e)
  elseif e and e.valid and e.type ~= "entity-ghost" then
    local etype = e.type
    local caps = get_proto_caps(e)
    msg.el = caps.electric_input and M.electricity(e) or nil
    local want_mods = etype == "beacon" or caps.has_modules
    if etype == "beacon" or BEACON_RECEIVERS[etype] or caps.has_modules then
      msg.eff = M.effects_of(e)
    end
    if want_mods then
      local inv = try_call0(e, "get_module_inventory")
      if inv then
        local m = {}
        for _, it in pairs(try_call0(inv, "get_contents") or {}) do
          local row = { it.name, it.count }
          local quality = type(it.quality) == "string" and it.quality or (it.quality and it.quality.name)
          if quality and quality ~= "normal" then
            row[3] = quality
          end
          m[#m + 1] = row
        end
        if #m > 0 then
          msg.m = m
        end
      end
    end
    local fcount = try_field(e, "fluids_count") or 0
    if etype == "roboport" then
      msg.rn = M.roboport_links(e)
    elseif etype == "logistic-container" then
      msg.rn = M.chest_roboports(e)
    elseif ROLLING_STOCK[etype] and perf.on("train_hover_all") then
      local train = try_field(e, "train")
      if train and try_field(train, "valid") then
        msg.fl = train_hover_fluids(train)
      elseif etype == "fluid-wagon" and fcount > 0 then
        msg.fl = entity_fluids(e, fcount)
      end
    elseif etype == "fluid-wagon" and fcount > 0 then
      msg.fl = entity_fluids(e, fcount)
    end
    if not ROLLING_STOCK[etype] and fcount > 0 then
      msg.fseg = fluid_segment(e, fcount)
    end
    if FLUID_MACHINES[etype] and fcount > 0 then
      msg.fl = entity_fluids(e, fcount)
    end
    msg.ln = logistic_hover_info(e)
    local skip_burner = not caps.has_burner
    msg.inv = M.hover_inventories(e, skip_burner)
    entity_details(msg, e, caps)
    machine_progress(msg, e)
    if caps.has_burner then
      local ok_bn, bn = pcall(entity_ui.burner_left, e)
      msg.bn = ok_bn and bn or nil
    end
    if etype == "beacon" then
      local receivers = try_call0(e, "get_beacon_effect_receivers")
      msg.n = receivers and #receivers or nil
      local proto = try_field(e, "prototype")
      local de = (proto and try_call1(proto, "get_distribution_effectivity", try_field(e, "quality")))
        or (proto and try_field(proto, "distribution_effectivity"))
      if type(de) == "number" then
        msg.de = math.floor(de * 1000 + 0.5)
      end
    elseif BEACON_RECEIVERS[etype] then
      local beacons = try_call0(e, "get_beacons")
      if beacons and #beacons > 0 then
        msg.b = #beacons
      elseif beacons and msg.m and not (msg.eff and msg.eff.q) then
        local ok_rq, rq = pcall(module_penalty, msg.m)
        msg.rawq = ok_rq and rq or nil
      end
    end
    hover_details.fill(msg, e, try_field(e, "prototype"), caps)
    request_info(msg, e)
  end
  transport.send_now(msg)
end

local function inventory_index(e, proto)
  if e.type ~= "entity-ghost" then
    local inv = try(function() return e.get_module_inventory() end)
    if inv then
      return inv.index
    end
  end
  for _, name in ipairs(INVENTORY[proto.type] or {}) do
    local index = try(function() return defines.inventory[name] end)
    if index then
      return index
    end
  end
  return nil
end

local function slot_count(proto)
  return try(function() return proto.module_inventory_size end) or 0
end

-- Why the module can't go in there, or nil: every effect it raises must be one the machine (and
-- its recipe) allows, and its category one the machine takes.
local function refusal(item, proto, e)
  if item.type ~= "module" then
    return "That isn't a module"
  end
  local effects = try(function() return item.module_effects end) or {}
  local allowed = { try(function() return proto.allowed_effects end) }
  local recipe = e.type ~= "entity-ghost" and try(function() return e.get_recipe() end)
  if recipe then
    allowed[#allowed + 1] = try(function() return recipe.prototype.allowed_effects end)
  end
  for effect, v in pairs(effects) do
    if v > 0 then
      for _, a in pairs(allowed) do
        if a[effect] == false then
          return "That module's " .. effect .. " isn't allowed there"
        end
      end
    end
  end
  local cats = try(function() return proto.allowed_module_categories end)
  local cat = try(function() return item.category end)
  if cats and cat and not cats[cat] then
    return "That module doesn't fit there"
  end
  return nil
end

-- Where the requests are kept: the ghost itself, or the building's request proxy (nil: none yet).
local function holder(e)
  if e.type == "entity-ghost" then
    return e
  end
  local proxy = try(function() return e.item_request_proxy end)
  return proxy and proxy.valid and proxy or nil
end

-- Maps a screen inventory role to (defines.inventory index, LuaInventory or nil) for `e` (incl. ghosts).
local ROLE_DEFINES = {
  chest = { "chest", "hub_main", "cargo_landing_pad_main" },
  input = { "assembling_machine_input", "furnace_source", "lab_input", "crafter_input" },
  output = { "assembling_machine_output", "furnace_result", "crafter_output" },
  fuel = { "fuel" },
  burnt = { "burnt_result" },
  turret_ammo = { "turret_ammo" },
  car_ammo = { "car_ammo", "spider_ammo", "artillery_wagon_ammo" },
  ammo = { "turret_ammo", "car_ammo", "spider_ammo", "artillery_wagon_ammo" },
  trunk = { "car_trunk", "spider_trunk" },
  cargo = { "cargo_wagon" },
  robots = { "roboport_robot" },
  repair = { "roboport_material" },
  rocket = { "rocket_silo_rocket" },
}

-- The trash slots' inventory is by entity type: the numbers are each type's own (hub_trash's is a spidertron's trunk
-- and a silo's input).
local TRASH_DEFINES = {
  ["space-platform-hub"] = "hub_trash", ["cargo-landing-pad"] = "cargo_landing_pad_trash",
  ["logistic-container"] = "logistic_container_trash", ["spider-vehicle"] = "spider_trash",
  ["rocket-silo"] = "rocket_silo_trash",
}

local function role_inventory_index(e, role, list)
  local r = (role and role ~= "") and role or "modules"
  local proto = e.type == "entity-ghost" and e.ghost_prototype or e.prototype
  if r == "modules" then
    return inventory_index(e, proto), (e.type ~= "entity-ghost" and try(function() return e.get_module_inventory() end) or nil)
  end
  if list then
    for _, pair in ipairs(list) do
      if pair[1] == r and pair[2] then
        local idx = try(function() return pair[2].index end)
        if idx then
          return idx, pair[2]
        end
      end
    end
  end
  if e.type ~= "entity-ghost" then
    if r == "fuel" then
      local inv = try(function() return e.get_fuel_inventory() end)
      if inv then
        return inv.index, inv
      end
    elseif r == "input" then
      for _, name in ipairs({ "assembling_machine_input", "furnace_source", "lab_input", "crafter_input" }) do
        local idx = try(function() return defines.inventory[name] end)
        local inv = idx and try(function() return e.get_inventory(idx) end) or nil
        if inv then
          return idx, inv
        end
      end
    elseif r == "chest" then
      for _, name in ipairs({ "hub_main", "cargo_landing_pad_main", "chest" }) do
        local idx = try(function() return defines.inventory[name] end)
        local inv = idx and try(function() return e.get_inventory(idx) end) or nil
        if inv then
          return idx, inv
        end
      end
    end
  end
  for _, name in ipairs(r == "trash" and { TRASH_DEFINES[e.type] } or ROLE_DEFINES[r] or {}) do
    local idx = try(function() return defines.inventory[name] end)
    if idx then
      local inv = e.type ~= "entity-ghost" and try(function() return e.get_inventory(idx) end) or nil
      if e.type == "entity-ghost" or inv then
        return idx, inv
      end
    end
  end
  return nil, nil
end

local function role_refusal(role, item, proto, e)
  if role == "modules" then
    return refusal(item, proto, e)
  end
  if role == "output" or role == "burnt" then
    return "Can't put that there" -- these slots only give, as for a move by hand (inventory.lua, READ_ONLY)
  end
  if role == "fuel" then
    local fv = try(function() return item.fuel_value end) or 0
    if fv <= 0 then
      return "That isn't fuel"
    end
  elseif role == "turret_ammo" or role == "car_ammo" or role == "ammo" then
    if item.type ~= "ammo" then
      return "That isn't ammo"
    end
  elseif role == "robots" then
    if item.type ~= "item" or not (item.place_result and (item.place_result.type == "construction-robot" or item.place_result.type == "logistic-robot")) then
      local is_bot = try(function()
        local pr = item.place_result
        return pr and (pr.type == "construction-robot" or pr.type == "logistic-robot")
      end)
      if not is_bot then
        return "Only robots go there"
      end
    end
  elseif role == "repair" then
    if item.type ~= "repair-tool" then
      return "Only repair packs go there"
    end
  end
  return nil
end

-- Reads insert_plan or removal_plan as {name, quality, inventory, stack (0-based), count} entries.
local function entries_of(plans)
  local rows = {}
  for _, plan in pairs(plans or {}) do
    local id = plan.id or {}
    local name = id.name
    local quality = id.quality
    if type(quality) ~= "string" then
      quality = quality and quality.name or "normal"
    end
    for _, at in pairs(plan.items and plan.items.in_inventory or {}) do
      local cnt = math.max(1, math.floor(tonumber(at.count) or 1))
      rows[#rows + 1] = { name, quality, at.inventory, at.stack, cnt }
    end
  end
  return rows
end

-- The equipment part of insert_plan or removal_plan: {name, quality, count} for each plan with a `grid_count` (what is
-- to go into, or come out of, a vehicle's equipment grid). It has no slot, so entries_of leaves it out.
local function grid_entries_of(plans)
  local rows = {}
  for _, plan in pairs(plans or {}) do
    local count = math.floor(tonumber(plan.items and plan.items.grid_count) or 0)
    if count > 0 then
      local id = plan.id or {}
      local quality = id.quality
      if type(quality) ~= "string" then
        quality = quality and quality.name or "normal"
      end
      rows[#rows + 1] = { id.name, quality, count }
    end
  end
  return rows
end

-- The plans for these slot entries and, beside them, the equipment entries (grid_entries_of).
local function plans_of(rows, grid_rows)
  local plans, by = {}, {}
  for _, r in ipairs(rows) do
    local key = r[1] .. "/" .. r[2]
    local plan = by[key]
    if not plan then
      plan = { id = { name = r[1], quality = r[2] }, items = { in_inventory = {} } }
      by[key] = plan
      plans[#plans + 1] = plan
    end
    local list = plan.items.in_inventory
    list[#list + 1] = { inventory = r[3], stack = r[4], count = math.max(1, math.floor(tonumber(r[5]) or 1)) }
  end
  for _, r in ipairs(grid_rows) do
    local key = r[1] .. "/" .. r[2]
    local plan = by[key]
    if not plan then
      plan = { id = { name = r[1], quality = r[2] }, items = {} }
      by[key] = plan
      plans[#plans + 1] = plan
    end
    plan.items.grid_count = (plan.items.grid_count or 0) + r[3]
  end
  return plans
end

local function read(e)
  local h = holder(e)
  return h and entries_of(try(function() return h.insert_plan end)) or {}
end

local function read_removal(e)
  local h = holder(e)
  return h and entries_of(try(function() return h.removal_plan end)) or {}
end

-- Writes the slot entries. Both plans are written whole, so the equipment still asked for (a vehicle built from a
-- blueprint) is read here and goes back in with them: a slot's request changes nothing about it, and a proxy that
-- waits only for equipment stays.
local function write(c, e, ins_rows, rem_rows)
  local h = holder(e)
  local ins_grid = grid_entries_of(h and try(function() return h.insert_plan end))
  local rem_grid = grid_entries_of(h and try(function() return h.removal_plan end))
  local ins_plans = plans_of(ins_rows or {}, ins_grid)
  local rem_plans = plans_of(rem_rows ~= nil and rem_rows or read_removal(e), rem_grid)
  if h then
    if #ins_plans == 0 and #rem_plans == 0 and h ~= e then
      h.destroy()
    else
      -- The plan with something in it first, so the proxy never has two empty plans in between.
      if #rem_plans > 0 then
        pcall(function() h.removal_plan = rem_plans end)
        h.insert_plan = ins_plans
      else
        h.insert_plan = ins_plans
        pcall(function() h.removal_plan = rem_plans end)
      end
    end
  elseif #ins_plans > 0 or #rem_plans > 0 then
    local spec = { name = "item-request-proxy", position = e.position, force = e.force, target = e, modules = ins_plans }
    if #rem_plans > 0 then
      spec.removal_plan = rem_plans
    end
    local proxy = e.surface.create_entity(spec)
    if proxy and proxy.valid and #rem_plans > 0 then
      pcall(function() proxy.removal_plan = rem_plans end)
    end
  end
  local sc = storage.f3d.screen
  if sc and sc.entity == e then
    sc.due = game.tick
  end
end

-- For the machine screen (`gui` mrq): each module slot's requested module, "" where none is.
function M.slots(e)
  local proto = e.type == "entity-ghost" and e.ghost_prototype or e.prototype
  local index = inventory_index(e, proto)
  local n = slot_count(proto)
  if not index or n == 0 then
    return nil
  end
  local out, any = {}, false
  for i = 1, n do
    out[i] = ""
  end
  for _, r in ipairs(read(e)) do
    if r[3] == index and r[4] and r[4] >= 0 and r[4] < n then
      out[r[4] + 1] = r[1]
      any = true
    end
  end
  return any and out or nil
end

-- For the machine screen (`gui` irq / rrq): pending insert & removal plans across all roles.
function M.all_requests(e, list)
  local ins = read(e)
  local rem = read_removal(e)
  if #ins == 0 and #rem == 0 then
    return nil, nil
  end
  local by_idx = {}
  for _, pair in ipairs(list or {}) do
    local idx = try(function() return pair[2].index end)
    if idx then
      by_idx[idx] = pair[1]
    end
  end
  local proto = e.type == "entity-ghost" and e.ghost_prototype or e.prototype
  local mod_idx = inventory_index(e, proto)
  if mod_idx and not by_idx[mod_idx] then
    by_idx[mod_idx] = "modules"
  end
  local irq, rrq = {}, {}
  local any_i, any_r = false, false
  for _, r in ipairs(ins) do
    local role = by_idx[r[3]]
    if role and r[4] and r[4] >= 0 then
      local arr = irq[role] or {}
      arr[#arr + 1] = { r[4] + 1, r[1], r[5] or 1, r[2] or "normal" }
      irq[role] = arr
      any_i = true
    end
  end
  for _, r in ipairs(rem) do
    local role = by_idx[r[3]]
    if role and r[4] and r[4] >= 0 then
      local arr = rrq[role] or {}
      arr[#arr + 1] = { r[4] + 1, r[5] or 1 }
      rrq[role] = arr
      any_r = true
    end
  end
  return any_i and irq or nil, any_r and rrq or nil
end

local function target(c, cmd)
  local sc = storage.f3d.screen
  if sc and sc.entity.valid and tonumber(cmd.u) == sc.unit and tonumber(cmd.u) ~= 0 then
    return sc.entity
  end
  return puppet.find_target(puppet.surface(c), cmd)
end

function M.request(cmd)
  local c = puppet.get()
  if not c then
    return
  end
  local e = target(c, cmd)
  if not (e and e.valid) then
    return puppet.refuse_any("Nothing there to request into")
  end
  if e.force ~= c.force then
    return puppet.refuse_any("That belongs to another force")
  end
  local role = (type(cmd.role) == "string" and cmd.role ~= "") and cmd.role or "modules"
  local ghost = e.type == "entity-ghost"
  local proto = ghost and e.ghost_prototype or e.prototype
  local index, inv = role_inventory_index(e, role)
  local n = role == "modules" and slot_count(proto) or (inv and #inv or 0)
  if not index or n == 0 then
    return puppet.refuse_any(role == "modules" and "That has no module slots" or "That has no such inventory")
  end
  local slot = tonumber(cmd.s) and math.floor(tonumber(cmd.s)) - 1 or nil
  if slot and (slot < 0 or slot >= n) then
    return
  end
  local ins_rows = read(e)
  local rem_rows = read_removal(e)
  if cmd.clr == 1 then
    local kept_i, kept_r = {}, {}
    for _, r in ipairs(ins_rows) do
      if not (r[3] == index and (slot == nil or r[4] == slot)) then
        kept_i[#kept_i + 1] = r
      end
    end
    for _, r in ipairs(rem_rows) do
      if not (r[3] == index and (slot == nil or r[4] == slot)) then
        kept_r[#kept_r + 1] = r
      end
    end
    return write(c, e, kept_i, kept_r)
  end
  if cmd.rm == 1 then
    if not inv or not slot then
      return
    end
    local st = inv[slot + 1]
    if not (st and st.valid_for_read) then
      return
    end
    local kept_r, found = {}, false
    for _, r in ipairs(rem_rows) do
      if r[3] == index and r[4] == slot then
        found = true
      else
        kept_r[#kept_r + 1] = r
      end
    end
    if not found then
      local q = try(function() return st.quality.name end) or "normal"
      kept_r[#kept_r + 1] = { st.name, q, index, slot, st.count }
    end
    return write(c, e, ins_rows, kept_r)
  end
  local item = prototypes.item[tostring(cmd.item or "")]
  if not item then
    return
  end
  local why = role_refusal(role, item, proto, e)
  if why then
    return puppet.refuse_any(why)
  end
  local quality = type(cmd.q) == "string" and prototypes.quality[cmd.q] and cmd.q or "normal"
  local req_count = role == "modules" and 1 or math.max(1, math.min(item.stack_size or 1, math.floor(tonumber(cmd.n) or (item.stack_size or 1))))
  local stack = { name = item.name, count = req_count, quality = quality }
  -- Within the character's reach, on its own surface, module slot omitted: put directly from inventory.
  if role == "modules" and inv and not slot and not storage.f3d.act_si and not puppet.hub(c) and e.surface == c.surface
      and puppet.can_reach(c, e) then
    local main = c.get_main_inventory()
    if main and main.get_item_count({ name = item.name, quality = quality }) > 0 then
      if inv.insert(stack) == 0 then
        return puppet.refuse_any("The module slots are full")
      end
      main.remove(stack)
      puppet.send_inventory_now()
      local sc = storage.f3d.screen
      if sc and sc.entity == e then
        sc.due = game.tick
      end
      return
    end
  end
  local taken = {}
  if inv then
    for i = 1, math.min(#inv, n) do
      if inv[i].valid_for_read then
        taken[i - 1] = "occupied"
      end
    end
  end
  for _, r in ipairs(ins_rows) do
    if r[3] == index and r[4] then
      taken[r[4]] = taken[r[4]] or "request"
    end
  end
  if slot then
    if role == "modules" and taken[slot] == "occupied" and inv then
      local cur = inv[slot + 1]
      local cur_q = cur and cur.valid_for_read and (try(function() return cur.quality.name end) or "normal") or "normal"
      if cur and cur.valid_for_read and cur.name == item.name and cur_q == quality then
        return puppet.refuse_any("That slot already has that module")
      end
      -- Swap: mark existing module for removal in removal_plan and request the new module in insert_plan.
      local kept_r = {}
      for _, r in ipairs(rem_rows) do
        if not (r[3] == index and r[4] == slot) then
          kept_r[#kept_r + 1] = r
        end
      end
      if cur and cur.valid_for_read then
        kept_r[#kept_r + 1] = { cur.name, cur_q, index, slot, cur.count }
      end
      rem_rows = kept_r
    elseif role ~= "modules" and inv and inv[slot + 1].valid_for_read then
      -- Onto another item the old one is taken out too: without that robots never bring the new one (measured in
      -- 2.1.28: the proxy goes, a spidertron's trunk gets it in another slot). Not into a slot that wouldn't take
      -- it (a machine's input, by its recipe): there the old item would only be taken.
      local cur = inv[slot + 1]
      local cur_q = try(function() return cur.quality.name end) or "normal"
      local other = cur.name ~= item.name or cur_q ~= quality
      if not other or try(function() return cur.can_set_stack(stack) end) then
        local kept_r = {}
        for _, r in ipairs(rem_rows) do
          if not (r[3] == index and r[4] == slot) then
            kept_r[#kept_r + 1] = r
          end
        end
        if other then
          kept_r[#kept_r + 1] = { cur.name, cur_q, index, slot, cur.count }
        end
        rem_rows = kept_r
      end
    end
    local kept_i, existing_cnt = {}, 0
    for _, r in ipairs(ins_rows) do
      if r[3] == index and r[4] == slot then
        if role ~= "modules" and r[1] == item.name and r[2] == quality then
          existing_cnt = r[5] or 0
        end
      else
        kept_i[#kept_i + 1] = r
      end
    end
    ins_rows = kept_i
    if role ~= "modules" and existing_cnt > 0 then
      req_count = math.min(item.stack_size or req_count, existing_cnt + req_count)
    end
  else
    for i = 0, n - 1 do
      if not taken[i] then
        slot = i
        break
      end
    end
    if not slot then
      return puppet.refuse_any(role == "modules" and "The module slots are full" or "No free slot for request")
    end
  end
  ins_rows[#ins_rows + 1] = { item.name, quality, index, slot, req_count }
  write(c, e, ins_rows, rem_rows)
  local asked = 0
  for _, r in ipairs(ins_rows) do
    if r[3] == index then
      asked = asked + 1
    end
  end
  if role == "modules" then
    puppet.message(string.format("Module requested: %d of %d slots", asked, n))
  end
end

return M
