-- Machine screens: the client opens one entity (a chest, assembler, furnace, lab...) to see what
-- is inside, pick a recipe and move items between it and the character. A headless server has no
-- GUI of its own, so this stands in for Factorio's entity windows.
--
-- The open entity lives in storage and only changes from client commands and on_tick, which every
-- peer replays in the same order, so it stays deterministic in multiplayer.

local as_player = require("scripts.as_player")
local registry = require("scripts.registry")
local transport = require("scripts.transport")
local puppet = require("scripts.puppet")
local permissions = require("scripts.permissions")
local fluids_power = require("scripts.fluids_power")
local circuits = require("scripts.circuits")
local console = require("scripts.console")
local circuit_settings = require("scripts.circuit_settings")
local spoilage = require("scripts.spoilage")
local planets = require("scripts.planets")
local trains = require("scripts.trains")
local entity_ui = require("scripts.entity_ui")
local logistics = require("scripts.logistics")
local space = require("scripts.space")
local machine_info = require("scripts.machine_info")
local map = require("scripts.map")
local modules = require("scripts.modules")
local alt_mode = require("scripts.alt_mode")
local belt_switch = require("scripts.belt_switch")
local belt_sim = require("scripts.belt_sim")
local tracker = require("scripts.tracker")
local perf = require("scripts.perf")
local conditions = require("scripts.surface_conditions")
local stacks = require("scripts.stacks")
local corpses = require("scripts.corpses")

local M = {}

M.take_listeners = {}

local LANE_KEYS = 8

local INTERVAL = 30          -- state twice a second while a screen is open
local RECIPE_LIST_EVERY = 10 -- check the recipe list every 10th state (~5 s) and send on change or resend
local RECIPE_LIST_RESEND = 60 -- periodic fallback resend (~30 s) for unreliable UDP recovery
local MAX_MOVE = 100000

local CONTAINER_TYPES = {
  container = true, ["logistic-container"] = true, ["linked-container"] = true, ["infinity-container"] = true,
}
local KINDS = { ["assembling-machine"] = "crafter", furnace = "furnace", lab = "lab" }
local GHOST_KINDS = {
  ["arithmetic-combinator"] = "combinator", ["decider-combinator"] = "combinator",
  ["selector-combinator"] = "combinator", ["constant-combinator"] = "combinator",
  inserter = "inserter", splitter = "splitter", ["lane-splitter"] = "splitter",
  ["power-switch"] = "switch", ["electric-pole"] = "pole", ["rocket-silo"] = "silo",
  ["display-panel"] = "panel", ["train-stop"] = "stop", roboport = "roboport",
  locomotive = "train", ["cargo-wagon"] = "train", ["fluid-wagon"] = "train", ["artillery-wagon"] = "train",
  car = "vehicle", ["spider-vehicle"] = "vehicle",
  ["ammo-turret"] = "turret", ["electric-turret"] = "turret", ["fluid-turret"] = "turret", ["artillery-turret"] = "turret",
  ["cargo-landing-pad"] = "pad", ["space-platform-hub"] = "hub", ["asteroid-collector"] = "collector",
}
local GHOST_STATUS_OPENABLE = {
  pipe = true, ["pipe-to-ground"] = true, ["heat-pipe"] = true, ["land-mine"] = true, ["transport-belt"] = true,
  lamp = true, pump = true, ["offshore-pump"] = true, ["storage-tank"] = true, ["programmable-speaker"] = true,
  ["mining-drill"] = true, boiler = true, reactor = true, radar = true, accumulator = true, beacon = true,
  ["rail-signal"] = true, ["rail-chain-signal"] = true,
}

local function inner_type(e)
  return e.type == "entity-ghost" and e.ghost_type or e.type
end

local function inner_proto(e)
  return e.type == "entity-ghost" and e.ghost_prototype or e.prototype
end

local function inner_name(e)
  return e.type == "entity-ghost" and e.ghost_name or e.name
end

local function kind_of(e)
  local t = inner_type(e)
  if CONTAINER_TYPES[t] or t == corpses.TYPE then
    return "container"
  end
  if e.type == "entity-ghost" then
    return GHOST_KINDS[t] or KINDS[t] or "other"
  end
  if circuits.is_combinator(e) then
    return "combinator"
  end
  if trains.is_rolling_stock(e) then
    return "train"
  end
  if trains.is_stop(e) then
    return "stop"
  end
  if logistics.is_roboport(e) then
    return "roboport"
  end
  return space.kind(e) or entity_ui.kind(e) or KINDS[t] or "other"
end

-- defines.inventory names differ between versions (2.0 has assembling_machine_input and
-- furnace_source; newer versions may only have crafter_input), so take the first that exists.
-- Reading a missing define is nil or an error depending on the version; pcall covers both.
local function inventory_index(names)
  for _, name in ipairs(names) do
    local ok, index = pcall(function() return defines.inventory[name] end)
    if ok and index then
      return index
    end
  end
  return nil
end

local INPUT_NAMES = {
  crafter = { "assembling_machine_input", "crafter_input" },
  furnace = { "furnace_source", "crafter_input" },
  lab = { "lab_input" },
  container = { "chest" },
}

-- Wagons: a cargo wagon's cargo, an artillery wagon's shells.
local WAGON_INVENTORIES = {
  ["cargo-wagon"] = { "cargo", "cargo_wagon" }, ["artillery-wagon"] = { "ammo", "artillery_wagon_ammo" },
}

-- {{role, LuaInventory}, ...} in display order. Roles: chest, input, output, fuel, burnt, modules,
-- cargo, ammo.
local function inventories(e, kind)
  if e.type == "entity-ghost" then
    return {}
  end
  if e.type == corpses.TYPE then
    return { { "chest", corpses.inventory(e) } }
  end
  local out = {}
  local function add(role, inventory)
    if inventory then
      out[#out + 1] = { role, inventory }
    end
  end
  local names = INPUT_NAMES[kind]
  local index = names and inventory_index(names)
  if index then
    add(kind == "container" and "chest" or "input", e.get_inventory(index))
  end
  -- Logistic chests' trash (requester and buffer chests in 2.x); a roboport's robots and repair packs.
  if e.type == "logistic-container" then
    local trash = inventory_index({ "logistic_container_trash" })
    add("trash", trash and e.get_inventory(trash))
  elseif kind == "roboport" then
    for _, pair in ipairs({ { "robots", "roboport_robot" }, { "repair", "roboport_material" } }) do
      local index = inventory_index({ pair[2] })
      add(pair[1], index and e.get_inventory(index))
    end
  end
  local wagon = kind == "train" and WAGON_INVENTORIES[e.type]
  if wagon then
    local wagon_index = inventory_index({ wagon[2] })
    add(wagon[1], wagon_index and e.get_inventory(wagon_index))
  end
  if kind ~= "container" and kind ~= "lab" and kind ~= "train" and kind ~= "stop" and kind ~= "roboport"
      and not entity_ui.no_output(kind) and not space.no_output(kind) then
    add("output", e.get_output_inventory())
  end
  add("fuel", e.get_fuel_inventory())
  add("burnt", e.get_burnt_result_inventory())
  add("modules", e.get_module_inventory())
  entity_ui.add_inventories(e, kind, add)
  space.add_inventories(e, kind, add)
  return out
end

-- LuaEntity::get_recipe returns the recipe (and in 2.x its quality as a second value).
local function current_recipe(e)
  local ok, recipe = pcall(function() return e.get_recipe() end)
  if ok and recipe then
    return recipe.name
  end
  return nil
end

local function machine_categories(e)
  local ok, cats = pcall(function() return inner_proto(e).crafting_categories end)
  return ok and cats or {}
end

local function can_make(e, recipe)
  -- (Parameter recipes are in every machine's categories but no machine makes them.)
  if not (recipe and recipe.enabled and not recipe.hidden) or puppet.is_parameter(recipe) then
    return false
  end
  local cats = machine_categories(e)
  for _, cat in pairs(puppet.recipe_categories(recipe)) do
    if cats[cat] then
      return true
    end
  end
  return false
end

-- Module-local prototype cache (derived strictly from prototypes, deterministic across peers):
-- entity prototype name -> sorted list of { name = recipe_name, group = { ... } }.
local machine_candidates = {}

local function machine_fluid_capacity(ip)
  local in_boxes, out_boxes, both_boxes = 0, 0, 0
  local ok, boxes = pcall(function() return ip.fluidbox_prototypes end)
  if not (ok and type(boxes) == "table") then
    return nil
  end
  for _, box in pairs(boxes) do
    local okp, pt = pcall(function() return box.production_type end)
    if okp then
      if pt == "input" then
        in_boxes = in_boxes + 1
      elseif pt == "output" then
        out_boxes = out_boxes + 1
      elseif pt == "input-output" then
        both_boxes = both_boxes + 1
      end
    end
  end
  return in_boxes, out_boxes, both_boxes
end

local function recipe_limits(recipe)
  local item_in, fluid_in, fluid_out = 0, 0, 0
  local oki, ings = pcall(function() return recipe.ingredients end)
  if oki and type(ings) == "table" then
    for _, ing in pairs(ings) do
      if ing.type == "fluid" then
        fluid_in = fluid_in + 1
      else
        item_in = item_in + 1
      end
    end
  end
  local okp, prods = pcall(function() return recipe.products end)
  if okp and type(prods) == "table" then
    for _, prod in pairs(prods) do
      if prod.type == "fluid" then
        fluid_out = fluid_out + 1
      end
    end
  end
  -- The runtime API has no allow_quality: only a recipe of fluids alone is known to take none.
  local no_quality = item_in == 0 and fluid_in > 0
  return item_in, fluid_in, fluid_out, no_quality
end

local function candidates_for(e)
  local ip = inner_proto(e)
  local pname = ip and ip.name or e.name
  local cached = machine_candidates[pname]
  if cached then
    return cached
  end
  local cats = machine_categories(e)
  local ok_ic, max_ing = pcall(function() return ip and ip.ingredient_count end)
  max_ing = ok_ic and type(max_ing) == "number" and max_ing or nil
  -- Not `ip and f(ip) or nil`, which keeps only the first of the three.
  local in_fb, out_fb, both_fb
  if ip then
    in_fb, out_fb, both_fb = machine_fluid_capacity(ip)
  end
  local list = {}
  for name, recipe in pairs(prototypes.recipe) do
    if not recipe.hidden and not puppet.is_parameter(recipe) then
      local fits = false
      for _, cat in pairs(puppet.recipe_categories(recipe)) do
        if cats[cat] then
          fits = true
          break
        end
      end
      if fits then
        local item_in, fluid_in, fluid_out, no_quality = recipe_limits(recipe)
        local cant = false
        if max_ing and item_in > max_ing then
          cant = true
        elseif in_fb ~= nil and (fluid_in > 0 or fluid_out > 0) then
          local need_in = math.max(0, fluid_in - in_fb)
          local need_out = math.max(0, fluid_out - out_fb)
          if need_in + need_out > both_fb then
            cant = true
          end
        end
        list[#list + 1] = { name = name, group = machine_info.recipe_group(recipe), cant = cant or nil, no_q = no_quality or nil }
      end
    end
  end
  table.sort(list, function(a, b) return a.name < b.name end)
  machine_candidates[pname] = list
  return list
end

-- Names, group entries, uncraftable names (surface conditions or machine limits), and no-quality names
-- (fluid ingredients only) of the force's enabled recipes allowed by this machine's categories.
local function machine_recipes(c, e)
  local force_recipes = c.force.recipes
  local names, groups, uncraftable, no_quality = {}, {}, {}, {}
  local surface = e.surface
  for _, entry in ipairs(candidates_for(e)) do
    local r = force_recipes[entry.name]
    if r and r.enabled and not r.hidden then
      names[#names + 1] = entry.name
      groups[#groups + 1] = entry.group
      local proto = prototypes.recipe[entry.name]
      if entry.cant or (proto and conditions.failed(surface, proto) ~= nil) then
        uncraftable[#uncraftable + 1] = entry.name
      end
      if entry.no_q then
        no_quality[#no_quality + 1] = entry.name
      end
    end
  end
  return names, groups, uncraftable, no_quality
end

-- Lists of a window's state that an overhaul mod or a huge base makes too long for one datagram go ahead of it in
-- `gl` parts, {u, lk, l} (`k` is every message's tick), and are left out of the state: the recipe choices (`rl`, `rg`) and train stop names.
function M.split_lists(msg)
  local function big(a, b)
    return a and transport.list_bytes(a) + (b and transport.list_bytes(b) or 0) > transport.LIST_PART_BYTES
  end
  local function ahead(k, list)
    transport.send_list(transport.send_now, { t = "gl", u = msg.u, lk = k }, list)
  end
  if big(msg.rl, msg.rg) then
    ahead("rl", msg.rl)
    ahead("rg", msg.rg or {})
    msg.rl, msg.rg = nil, nil
  end
  if msg.tr and big(msg.tr.stops) then
    ahead("stops", msg.tr.stops)
    msg.tr.stops = nil
  end
end

-- A corpse whose last thing was taken goes, as in Factorio.
local function clear_emptied(sc)
  if sc.full and sc.entity.valid and corpses.inventory(sc.entity).is_empty() then
    sc.entity.destroy()
  end
end

local function close(s, why)
  local sc = s.screen
  s.screen = nil
  clear_emptied(sc)
  -- A recipe or filter set just before closing: Alt-mode's icon follows at once.
  if sc.entity.valid then
    alt_mode.check(sc.entity, sc.ai)
  end
  if why then
    puppet.message(why)
  end
  transport.send_now({ t = "gui", u = sc.unit, closed = true })
end

-- K13: a tool's (a repair pack's, a science pack's) durability left on its top item, or a magazine's rounds
-- left, in thousandths of the full one at its quality, or nil when it is whole or isn't either. Factorio draws
-- it as a green bar under the slot (vehicles' and turrets' ammo slots too; `magazine_bars` off: tools alone).
-- What items wear: a module-local cache from prototypes alone.
local TOOL_TYPES = { tool = true, ["repair-tool"] = true }
local wears = {}  -- name -> "tool", "ammo" or false

local function wear(stack)
  local name = stack.name
  local kind = wears[name]
  if kind == nil then
    local item = prototypes.item[name]
    kind = item ~= nil and (TOOL_TYPES[item.type] and "tool" or (item.type == "ammo" and "ammo")) or false
    wears[name] = kind
  end
  if not kind or (kind == "ammo" and not perf.on("magazine_bars")) then
    return nil
  end
  local ok, left, full = pcall(function()
    if kind == "ammo" then
      return stack.ammo, stack.prototype.magazine_size
    end
    return stack.durability, stack.prototype.get_durability(stack.quality)
  end)
  left, full = ok and tonumber(left), ok and tonumber(full)
  if not (left and full and full > 0) or left >= full then
    return nil
  end
  return math.max(0, math.min(999, math.floor(left / full * 1000)))
end

-- [[item, count] or [item, count, quality] or, for a spoiling item, [item, count, quality,
-- freshness (thousandths)], or for a worn tool or part-used magazine [item, count, quality, freshness or -1, durability
-- (thousandths)], or 0 for an empty slot, ...] for every slot.
function M.slot_list(inventory)
  local list = {}
  for i = 1, #inventory do
    local stack = inventory[i]
    if stack.valid_for_read then
      local ok, q = pcall(function() return stack.quality.name end)
      local fresh = spoilage.freshness(stack)
      local worn = wear(stack)
      if worn then
        list[i] = { stack.name, stack.count, ok and q or "normal", fresh or -1, worn }
      elseif fresh then
        list[i] = { stack.name, stack.count, ok and q or "normal", fresh }
      else
        list[i] = (not ok or q == "normal") and { stack.name, stack.count } or { stack.name, stack.count, q }
      end
    else
      list[i] = 0
    end
  end
  return list
end

-- defines.entity_status number -> name ("working", "no_power", ...), built once from the defines.
local STATUS_NAMES
local function status_name(e)
  if not STATUS_NAMES then
    STATUS_NAMES = {}
    for name, value in pairs(defines.entity_status) do
      STATUS_NAMES[value] = name
    end
  end
  local status = e.status
  return status and STATUS_NAMES[status] or nil
end

-- [[fluid or "", amount, capacity, temperature], ...] for every fluid box.
local function fluid_boxes(e)
  local out = {}
  for i, box in ipairs(fluids_power.storages(e)) do
    local fluid = box.fluid
    out[i] = {
      fluid and fluid.name or "", fluid and math.floor(fluid.amount + 0.5) or 0,
      math.floor(box.capacity + 0.5), fluid and math.floor((fluid.temperature or 0) + 0.5) or 0,
    }
  end
  return out
end

-- How full an electric machine's buffer is, in thousandths; nil if it doesn't run on electricity.
local function power_fill(e)
  local ok, size = pcall(function() return e.electric_buffer_size end)
  if not (ok and size and size > 0) then
    return nil
  end
  return math.max(0, math.min(1000, math.floor(e.energy / size * 1000 + 0.5)))
end

-- An inventory's slot filters ([[slot, item], ...]): Factorio's middle click on a slot.
function M.filter_list(inventory)
  local out = {}
  local ok, supports = pcall(function() return inventory.supports_filters() end)
  if not (ok and supports) then
    return out
  end
  for i = 1, #inventory do
    local f = inventory.get_filter(i)
    local name = type(f) == "table" and f.name or f
    if type(name) == "table" then
      name = name.name
    end
    if type(name) == "string" then
      out[#out + 1] = { i, name }
    end
  end
  return out
end

-- The inventories whose slots Factorio filters: a cargo wagon's cargo, a car's, tank's or spidertron's trunk.
M.FILTERED_ROLES = { cargo = true, trunk = true }

local function send_state(c, e, sc)
  if e.type == corpses.TYPE then
    local inventory = corpses.inventory(e)
    sc.sent = sc.sent + 1
    return transport.send_now({ t = "gui", u = sc.unit, p = registry.entity_id(e.name), kind = "container",
      inv = { chest = puppet.contents(inventory) }, slots = { chest = M.slot_list(inventory) } })
  end
  local ghost = e.type == "entity-ghost"
  local t = inner_type(e)
  local ip = inner_proto(e)
  local kind = kind_of(e)
  local inv, slots = {}, {}
  local list = inventories(e, kind)
  for _, pair in ipairs(list) do
    inv[pair[1]] = puppet.contents(pair[2])
    slots[pair[1]] = M.slot_list(pair[2])
  end
  if ghost and ip then
    local ok_ms, mod_size = pcall(function() return ip.module_inventory_size end)
    if ok_ms and type(mod_size) == "number" and mod_size > 0 then
      local mslots = {}
      for i = 1, mod_size do
        mslots[i] = 0
      end
      slots.modules = mslots
      inv.modules = {}
    end
  end
  local msg = { t = "gui", u = sc.unit, p = registry.entity_id(inner_name(e)), kind = kind, inv = inv, slots = slots }
  if ghost then
    msg.gh = 1
    msg.far = 1
  end
  if kind == "crafter" or kind == "furnace" then
    msg.recipe = current_recipe(e)
    if not ghost then
      local ok, progress = pcall(function() return e.crafting_progress end)
      if ok and type(progress) == "number" then
        msg.pr = math.max(0, math.min(1000, math.floor(progress * 1000 + 0.5)))
      end
    end
  end
  if not ghost then
    msg.status = status_name(e)
  end
  -- Opened out of reach or in remote view (`far`): items can't move between character and entity,
  -- requests are used instead (`mrq` for modules, additive `irq`/`rrq` for all inventories).
  if sc.remote or not puppet.can_reach(c, e) then
    msg.far = 1
  end
  if slots.modules then
    local okm, requested = pcall(modules.slots, e)
    msg.mrq = okm and requested or nil
  end
  local okar, irq, rrq = pcall(modules.all_requests, e, list)
  if okar then
    msg.irq = irq
    msg.rrq = rrq
  end
  if not ghost then
    local ok, boxes = pcall(fluid_boxes, e)
    if ok and #boxes > 0 then
      msg.fb = boxes
    end
    msg.pw = power_fill(e)
  end
  if t == "agricultural-tower" and not ghost then
    msg.ag = planets.tower_info(e)
  end
  if not ghost then
    local ok_t, temperature = pcall(function() return e.temperature end)
    if ok_t and type(temperature) == "number" then
      msg.temp = math.floor(temperature + 0.5)
    end
  end
  if kind == "combinator" then
    local ok2, cb = pcall(circuits.settings, e)
    msg.cb = ok2 and cb or nil
    local okd, desc = pcall(function() return e.combinator_description end)
    msg.desc = okd and desc or nil
  end
  if kind == "train" and not ghost then
    local ok3, info = pcall(trains.train_info, e)
    msg.tr = ok3 and info or nil
  elseif kind == "stop" and not ghost then
    local ok3, info = pcall(trains.stop_info, e)
    msg.stop = ok3 and info or nil
  end
  -- A cargo wagon's or trunk's slot filters ([[slot, item], ...]), set with a middle click.
  for _, pair in ipairs(list) do
    if M.FILTERED_ROLES[pair[1]] then
      msg.wfl = M.filter_list(pair[2])
    end
  end
  if kind == "container" or kind == "roboport" or t == "spider-vehicle" or t == "car" then
    local ok4, info = pcall(logistics.screen_info, e)
    msg.lg = ok4 and info or nil
  end
  msg.sig = circuits.signals(e)
  if kind ~= "combinator" then
    local ok5, cc = pcall(circuit_settings.info, e)
    msg.cc = ok5 and cc or nil
  end
  if ghost then
    pcall(entity_ui.fill, msg, e, kind, list)
    pcall(space.fill, msg, e, kind)
  else
    entity_ui.fill(msg, e, kind, list)
    space.fill(msg, e, kind)
    if sc.status_only then
      msg.eei = nil
    end
  end
  machine_info.fill(msg, e, kind, space, sc.sent % RECIPE_LIST_EVERY == 0)
  -- How fast the craft goes, so the client draws the bar on between states (I26).
  if msg.pr then
    local okr, rate = pcall(modules.progress_rate, e)
    msg.ps = okr and rate or nil
  end
  if kind == "crafter" and sc.sent % RECIPE_LIST_EVERY == 0 then
    local rl, rg, ru, rnq = machine_recipes(c, e)
    local sig = table.concat(rl, ",") .. "|" .. table.concat(ru, ",") .. "|" .. table.concat(rnq, ",")
    if sc.sent == 0 or sig ~= sc.rl_sig or sc.sent % RECIPE_LIST_RESEND == 0 then
      msg.rl = rl
      msg.rg = rg
      if #ru > 0 then
        msg.ru = ru
      end
      if #rnq > 0 then
        msg.rnq = rnq
      end
      sc.rl_sig = sig
    end
  end
  sc.sent = sc.sent + 1
  M.split_lists(msg)
  transport.send_now(msg)
end

-- Q1 (`/f3d-perf train_any_distance`): locomotives and train stops open and stay open at any
-- distance on the same force (schedule/mode/color/stop settings work anywhere; fuel transfers
-- still require reach).
local function any_distance_ok(c, e)
  return perf.on("train_any_distance") and e ~= nil and e.valid
    and (e.type == "locomotive" or e.type == "train-stop") and e.force == c.force
end

-- Whether a screen opened from the remote view may stay open out of reach (radars cover it),
-- or a locomotive under train_any_distance.
local function remote_ok(c, sc)
  if any_distance_ok(c, sc.entity) then
    return true
  end
  return sc.remote and map.covered(sc.entity.surface, c.force, sc.entity.position)
end

-- The open screen's entity, if `cmd.u` names it and the character can still reach it. A screen
-- opened from the remote view out of reach takes settings but not items (`items`), except intra-hub
-- moves between hub_main and hub_trash (`intra_hub`).
local function open_entity(cmd, items, intra_hub)
  local s = storage.f3d
  local sc = s.screen
  local c = puppet.get()
  if not (sc and c and sc.entity.valid and tonumber(cmd.u) == sc.unit) then
    return nil
  end
  local hub_ok = intra_hub and sc.entity.type == "space-platform-hub" and sc.entity.force == c.force
  if sc.entity.type == "entity-ghost" then
    if items then
      puppet.refuse_any("Can't move items into a ghost")
      return nil
    end
  elseif not puppet.can_reach(c, sc.entity) then
    if not remote_ok(c, sc) and not hub_ok then
      close(s)
      puppet.refuse("Out of reach")  -- W2b: a move into a window out of reach is a refused action (W2's reach sound)
      return nil
    end
    if items and not hub_ok then
      puppet.refuse("Out of reach")
      return nil
    end
  end
  sc.due = game.tick -- show the result on the next tick
  if items then
    alt_mode.touch(sc.entity) -- (alt_now) its Alt-mode icons follow on the next tick too
  end
  return c, sc.entity, kind_of(sc.entity)
end

local function count_arg(cmd)
  return math.max(1, math.min(MAX_MOVE, math.floor(tonumber(cmd.n) or 1)))
end

-- The open screen's inventory with that role, if `cmd.u` names the open entity and it is in reach (or intra-hub).
function M.inventory(role, cmd, intra_hub)
  local c, e, kind = open_entity(cmd, true, intra_hub)
  if not e then
    return nil
  end
  for _, pair in ipairs(inventories(e, kind)) do
    if pair[1] == role then
      return pair[2]
    end
  end
  return nil
end

-- {u, i, item}: sets the filter of slot i of the open wagon's cargo or vehicle's trunk ("" clears it).
function M.set_open_filter(cmd)
  local _, e, kind = open_entity(cmd, true)
  local inventory
  for _, pair in ipairs(e and inventories(e, kind) or {}) do
    if M.FILTERED_ROLES[pair[1]] then
      inventory = pair[2]
    end
  end
  local i = math.floor(tonumber(cmd.i) or 0)
  if not (inventory and i >= 1 and i <= #inventory) then
    return
  end
  local item = tostring(cmd.item or "")
  local ok, set = pcall(function() return inventory.set_filter(i, item ~= "" and item or nil) end)
  if not (ok and set ~= false) then
    puppet.refuse_any("Can't filter that slot")
  end
end

-- The open screen's entity, if `cmd.u` names it and it is in reach (inventory.lua's transfers).
function M.entity(cmd, intra_hub)
  local _, e = open_entity(cmd, true, intra_hub)
  return e
end

-- Whether `cmd.u` names the open window of a corpse: things are only taken out of it.
function M.is_corpse(cmd)
  local sc = storage.f3d.screen
  return sc ~= nil and sc.entity.valid and sc.entity.type == corpses.TYPE and tonumber(cmd.u) == sc.unit
end

-- Sends the open screen on the next tick (after its contents changed).
function M.refresh()
  local sc = storage.f3d.screen
  if sc then
    sc.due = game.tick
    alt_mode.touch(sc.entity) -- (alt_now)
  end
end

-- Tells belt_sim to re-read a belt's lanes after an item was taken off or put on via the screen.
function M.belt_lanes_changed(e)
  if not (e and e.valid and e.unit_number) then
    return
  end
  pcall(belt_sim.wake_unit, e.unit_number)
  local keys = {}
  local ok, lines = pcall(function() return e.get_max_transport_line_index() end)
  for i = 1, ok and lines or 0 do
    keys[#keys + 1] = e.unit_number * LANE_KEYS + i
  end
  if #keys > 0 then
    belt_sim.resend({ l = keys })
  end
end

---------------------------------------------------------------------------------------------
-- Commands

-- Whether the player who is played may open an entity's window, else what to say: a prototype's gui_mode "admins" (the
-- infinity and linked chests, infinity pipe...) is for admins, "none" for nobody.
local function may_open(proto)
  local mode = entity_ui.gui_mode(proto)
  if mode == "admins" then
    return permissions.is_admin(console.from_player), "Only admins can open that"
  end
  return mode ~= "none", "Nothing to open there"
end

function M.open(cmd)
  local s = storage.f3d
  local c = puppet.get()
  if not c then
    return
  end
  -- The client opens another entity without a `close` and drops the old screen's messages, even
  -- when this one fails: the open screen ends here (its Alt-mode icon, the player's `opened`).
  if s.screen then
    M.close()
  end
  -- From the remote view (`rv`), on the surface the map shows (`si`).
  local surface = c.surface
  if cmd.rv and tonumber(cmd.si) then
    surface = game.get_surface(math.floor(tonumber(cmd.si))) or surface
  end
  local e = puppet.find_target(surface, cmd)
  if not (e and e.valid and e.unit_number) and perf.on("train_any_distance") then
    local u = tonumber(cmd.u)
    if u and u > 0 then
      local ok_u, by_u = pcall(game.get_entity_by_unit_number, math.floor(u))
      if ok_u and by_u and by_u.valid and (by_u.type == "locomotive" or by_u.type == "train-stop") and by_u.force == c.force then
        if by_u.surface ~= c.surface and not permissions.ask("open", { "remote_view_surface" }) then
          return
        end
        e = by_u
      end
    end
  end
  local corpse = e and e.valid and e.type == corpses.TYPE
  if not (e and e.valid and (e.unit_number or corpse)) then
    return puppet.refuse_any("Nothing to open there")
  end
  -- A cargo bay opens its hub's or landing pad's window, as Factorio does (seen in 2.1.23); one on
  -- its own opens nothing.
  e = machine_info.bay_owner(e) or e
  local t = inner_type(e)
  local ip = inner_proto(e)
  local ghost = e.type == "entity-ghost"
  if entity_ui.NO_WINDOW[t] then
    return -- 2.1.23 opens no window for these
  end
  -- (A corpse is nobody's: whoever the game lets reach it, with the character's own hands.)
  if corpse and (cmd.rv or not puppet.can_reach(c, e)) then
    return puppet.refuse("Out of reach")
  end
  if e.force ~= c.force and not corpse then
    return puppet.refuse_any("That belongs to another force")
  end
  -- (An energy interface Factorio opens for nobody still shows its status here, without its settings.)
  local may, why = may_open(ip)
  if not may and t ~= "electric-energy-interface" then
    return puppet.refuse_any(why)
  end
  -- The hub the character sits in is in reach, though the client's view round it is a remote one: items go both ways.
  local own_hub = puppet.hub(c)
  local remote = tonumber(cmd.rv) == 1 and not (own_hub and own_hub.unit_number == e.unit_number)
  if ghost then
    remote = true
  elseif not puppet.can_reach(c, e) then
    if any_distance_ok(c, e) then
      remote = true
    else
      if cmd.rv then
        map.watch_radars(e.surface)  -- from the command, so the same on every peer
      end
      if not (cmd.rv and map.covered(e.surface, c.force, e.position)) then
        return puppet.refuse(cmd.rv and "Not in radar or roboport coverage" or "Out of reach")
      end
      remote = true
    end
  end
  local kind = kind_of(e)
  -- (A machine with fluid boxes has a screen even with no inventory: a boiler run on fluid,
  -- Corrundum's red boiler. 2.1 has no LuaEntity.fluidbox, so the prototype says.)
  local ok_fb, boxes = pcall(function() return ip.fluidbox_prototypes end)
  local fluid = ok_fb and type(boxes) == "table" and #boxes > 0
  local ok_ms, mod_size = pcall(function() return ip.module_inventory_size end)
  local has_mods = ok_ms and type(mod_size) == "number" and mod_size > 0
  local ghost_openable = ghost and GHOST_STATUS_OPENABLE[t] == true
  if kind == "other" and #inventories(e, kind) == 0 and not fluid and not has_mods and not circuits.signals(e)
      and not (not ghost and entity_ui.openable(e)) and not ghost_openable then
    return puppet.refuse_any("Nothing to open there")
  end
  s.screen = { entity = e, unit = e.unit_number or corpses.window_id(e), sent = 0, due = game.tick, remote = remote or nil, status_only = not may or nil,
    full = corpse and not corpses.inventory(e).is_empty() or nil,
    ai = alt_mode.TYPES[t] and select(3, alt_mode.state(e)) or nil }
  -- Mods that show their own window for a machine listen for on_gui_opened (as_player.lua).
  if not remote then
    as_player.opened(c, e)
  end
end

function M.close()
  local sc = storage.f3d.screen
  storage.f3d.screen = nil
  if sc then
    clear_emptied(sc)
  end
  if sc and sc.entity.valid then
    alt_mode.check(sc.entity, sc.ai)
    if not sc.remote then
      as_player.opened(puppet.get(), nil)
    end
  end
end

-- {u, cb}: a combinator's new settings, in the shape `gui.cb` has.
function M.set_combinator(cmd)
  local _, e, kind = open_entity(cmd)
  if not e then
    return
  end
  if kind ~= "combinator" or type(cmd.cb) ~= "table" then
    return puppet.refuse_any("That isn't a combinator")
  end
  local before = circuits.operation(e)
  local ok, err = pcall(circuits.apply, e, cmd.cb)
  if not ok then
    puppet.refuse_any("Can't set that: " .. tostring(err))
  end
  if circuits.operation(e) ~= before then
    tracker.settings_changed(e, before) -- its record has the symbol on its display
  elseif e.type == "constant-combinator" then
    local sc = storage.f3d.screen
    local icon = select(3, alt_mode.state(e))
    if icon ~= sc.ai then
      tracker.everyone(alt_mode.check, e) -- its signals, in every client's Alt-mode
      sc.ai = icon
    end
  end
end

-- Train commands on the open rolling stock ({u, ...}, see trains.lua) or train stop. A space
-- platform hub's screen edits its platform's schedule with the same commands (`hub_fn`, space.lua).
local function train_command(kind_needed, fn, hub_fn)
  return function(cmd)
    local _, e, kind = open_entity(cmd)
    if not e then
      return
    end
    if kind == "hub" and hub_fn then
      local ok, err = pcall(hub_fn, e, cmd)
      if not ok then
        puppet.refuse_any("Can't change the schedule: " .. tostring(err))
      end
      return
    end
    if kind ~= kind_needed then
      return puppet.refuse_any(kind_needed == "stop" and "That isn't a train stop" or "That isn't a train")
    end
    fn(e, cmd)
  end
end

M.set_schedule = train_command("train", trains.set_schedule, space.set_schedule)
M.train_go = train_command("train", trains.go_to, space.go_to)
M.train_mode = train_command("train", trains.set_mode)
M.set_stop = train_command("stop", trains.set_stop)
M.set_interrupts = train_command("train", trains.set_interrupts, space.set_interrupts)
M.rename_interrupt = train_command("train", trains.rename_interrupt, space.rename_interrupt)
M.set_train_group = train_command("train", trains.set_group)
M.train_temp = train_command("train", trains.temp_stop)
M.train_add_stop = train_command("train", trains.add_stop)
M.train_station = train_command("train", trains.set_station)
M.train_access = train_command("train", trains.access)

-- Commands for space.lua's screens: kinds is a set of the kinds that take it.
function M.space_command(kinds, fn, refusal)
  return function(cmd)
    local _, e, kind = open_entity(cmd)
    if not e then
      return
    end
    if not kinds[kind] then
      return puppet.refuse_any(refusal)
    end
    local ok, err = pcall(fn, e, cmd)
    if not ok then
      puppet.refuse_any("Can't set that: " .. tostring(err))
    end
  end
end

-- Commands for entity_ui.lua's kinds, on the open screen.
local function kind_command(kind_needed, fn, refusal)
  return function(cmd)
    local _, e, kind = open_entity(cmd)
    if not e then
      return
    end
    if kind ~= kind_needed then
      return puppet.refuse_any(refusal)
    end
    local ok, err = pcall(fn, e, cmd)
    if not ok then
      puppet.refuse_any("Can't set that: " .. tostring(err))
    end
  end
end

-- Logistic chest commands on the open screen (see logistics.lua); the chest checks its own mode.
local function chest_command(fn)
  return function(cmd)
    local _, e = open_entity(cmd)
    if e then
      fn(e, cmd)
    end
  end
end

M.set_inserter = kind_command("inserter", entity_ui.set_inserter, "That isn't an inserter")
M.set_splitter = kind_command("splitter", function(e, cmd)
  entity_ui.set_splitter(e, cmd)
  tracker.everyone(tracker.configured, e)
end, "That isn't a splitter")
M.set_switch = kind_command("switch", entity_ui.set_switch, "That isn't a power switch")
M.set_panel = kind_command("panel", entity_ui.set_panel, "That isn't a display panel")

-- Settings that go by entity type rather than screen kind (a lamp or pump opens as "other").
local function type_command(types, fn, refusal)
  return function(cmd)
    local _, e = open_entity(cmd)
    if not e then
      return
    end
    if not types[inner_type(e)] then
      return puppet.refuse_any(refusal)
    end
    local ok, err = pcall(fn, e, cmd)
    if not ok then
      puppet.refuse_any("Can't set that: " .. tostring(err))
    end
  end
end

M.set_color = type_command({ lamp = true, ["train-stop"] = true, locomotive = true, ["spider-vehicle"] = true },
  entity_ui.set_color, "That has no colour to set")
M.set_vehicle = kind_command("vehicle", entity_ui.set_vehicle, "That isn't a vehicle")
M.set_artillery = type_command({ ["artillery-turret"] = true, ["artillery-wagon"] = true }, entity_ui.set_artillery, "That isn't artillery")
M.flush = type_command({ ["storage-tank"] = true, pipe = true, ["pipe-to-ground"] = true }, entity_ui.flush, "That holds no fluid to flush")
M.set_lamp = type_command({ lamp = true }, entity_ui.set_lamp, "That isn't a lamp")
M.set_desc = kind_command("combinator", entity_ui.set_desc, "That isn't a combinator")
M.set_speaker = type_command({ ["programmable-speaker"] = true }, entity_ui.set_speaker, "That isn't a programmable speaker")
M.set_loader = kind_command("loader", function(e, cmd)
  entity_ui.set_loader(e, cmd)
  tracker.everyone(tracker.configured, e)
end, "That isn't a loader")
M.set_editor_entity = type_command(entity_ui.EDITOR_TYPES, function(e, cmd)
  local may, why = may_open(inner_proto(e))
  if not may then
    return puppet.refuse_any(why)
  end
  entity_ui.set_editor(e, cmd)
end, "That has no such settings")
M.set_pump = type_command({ pump = true }, entity_ui.set_pump, "That isn't a pump")
M.set_targets = kind_command("turret", entity_ui.set_targets, "That isn't a turret")

-- {u, f = {field = value}}: the open entity's circuit and logistic connection settings.
function M.set_circuit(cmd)
  local _, e, kind = open_entity(cmd)
  if not e then
    return
  end
  if kind == "combinator" then
    return puppet.refuse_any("Combinators are set with set_cb")
  end
  local ok, err = pcall(circuit_settings.apply, e, cmd.f)
  if not ok or err then
    puppet.refuse_any("Can't set that: " .. tostring(err))
  end
  belt_switch.configured(e)
end

-- {u, n}: the open chest's, cargo wagon's or asteroid collector's limit bar.
function M.set_bar(cmd)
  -- One open_entity, so a refusal is given once.
  local _, e, kind = open_entity(cmd, true)
  local by_role = {}
  for _, pair in ipairs(e and inventories(e, kind) or {}) do
    by_role[pair[1]] = pair[2]
  end
  local inventory = by_role.chest or by_role.cargo or (kind == "collector" and by_role.output) or nil
  if not inventory then
    return
  end
  local ok = pcall(entity_ui.set_bar, inventory, cmd)
  if not ok then
    puppet.refuse_any("This chest has no limit")
  end
  M.refresh()
end

M.set_requests = chest_command(logistics.set_requests)
M.set_chest_logistics = chest_command(function(e, cmd)
  local ok = pcall(machine_info.set_chest_logistics, e, cmd)
  if not ok then
    puppet.refuse_any("That chest has no requests")
  end
end)
M.set_storage_filter = chest_command(logistics.set_storage_filter)

-- Sets an assembler's recipe ("" clears it). Items the machine gives back go to the character if it reaches it.
function M.set_recipe(cmd)
  local c, e, kind = open_entity(cmd)
  if not e then
    return
  end
  if kind ~= "crafter" then
    return puppet.refuse_any("This machine's recipe can't be changed")
  end
  local name = tostring(cmd.recipe or "")
  if name ~= "" and not can_make(e, c.force.recipes[name]) then
    return puppet.refuse_any("Can't make " .. name .. " here")
  end
  local forbidden = name ~= "" and conditions.cant_craft(e.surface, name)
  if forbidden then
    return puppet.refuse_any(forbidden)
  end
  -- {u, recipe, q?}: the recipe's quality (Space Age), from the qualities the force has.
  local quality = type(cmd.q) == "string" and cmd.q ~= "" and cmd.q ~= "normal" and cmd.q or nil
  if quality and not c.force.is_quality_unlocked(quality) then
    return puppet.refuse_any("That quality isn't researched")
  end
  -- The game names what it gives back; what it was (its age) is read from the machine before.
  local was = stacks.copies(e.type == "entity-ghost" and {} or stacks.machine_stacks(e))
  local ok, returned = pcall(function()
    if name == "" then
      return e.set_recipe()
    elseif quality then
      return e.set_recipe(name, quality)
    end
    return e.set_recipe(name)
  end)
  if not ok then
    was.destroy()
    return puppet.refuse_any("Can't set the recipe: " .. tostring(returned))
  end
  -- 2.x returns {{name, count, quality}, ...}; 1.1 returned {name = count}.
  for k, v in pairs(returned or {}) do
    if type(v) == "table" then
      stacks.give_back(c, was, v.name, v.count, v.quality, e)
    else
      stacks.give_back(c, was, k, v, nil, e)
    end
  end
  was.destroy()
  if e.type == "entity-ghost" then
    tracker.everyone(tracker.changed, e)
    local sc = storage.f3d.screen
    if sc and sc.entity == e then
      sc.ai = alt_mode.check(e, sc.ai)
    end
  end
  puppet.send_inventory_now()
end

-- Takes up to n of an item out of the machine (from inventory `inv` if given) into the character.
function M.take(cmd)
  local c, e, kind = open_entity(cmd, true)
  if not e then
    return
  end
  local item = tostring(cmd.item or "")
  local want = count_arg(cmd)
  local moved, full = 0, false
  if e.type == "inserter" and (cmd.inv == nil or cmd.inv == "hand") then
    local okh, held = pcall(function() return e.held_stack end)
    if okh and held and held.valid_for_read and (item == "" or held.name == item) and moved < want then
      local inserted = stacks.move(held, want - moved, stacks.into(c))
      if inserted > 0 then
        moved = moved + inserted
      else
        full = true
      end
    end
  elseif e.type == "transport-belt" and (cmd.inv == nil or cmd.inv == "belt_1" or cmd.inv == "belt_2") then
    local lanes = cmd.inv == "belt_1" and { 1 } or (cmd.inv == "belt_2" and { 2 } or { 1, 2 })
    local belt_moved = 0
    for _, li in ipairs(lanes) do
      local okl, line = pcall(function() return e.get_transport_line(li) end)
      if okl and line then
        for _, entry in pairs(line.get_contents()) do
          if (item == "" or entry.name == item) and moved < want and not full then
            local inserted = stacks.move_line_item(line, entry.name, entry.quality,
              math.min(want - moved, entry.count), stacks.into(c))
            if inserted > 0 then
              moved = moved + inserted
              belt_moved = belt_moved + inserted
            else
              full = true
            end
          end
        end
      end
    end
    if belt_moved > 0 then
      M.belt_lanes_changed(e)
    end
  end
  for _, pair in ipairs(inventories(e, kind)) do
    if cmd.inv == nil or cmd.inv == pair[1] then
      local inventory = pair[2]
      for _, entry in pairs(inventory.get_contents()) do
        if entry.name == item and moved < want and not full then
          local n = math.min(want - moved, entry.count)
          local inserted = stacks.move_item(inventory, item, entry.quality, n, stacks.into(c))
          full = inserted < n
          moved = moved + inserted
        end
      end
    end
  end
  if full and moved == 0 then
    puppet.refuse_any("Inventory full")
  end
  puppet.send_inventory_now()
  for _, fn in ipairs(M.take_listeners) do
    fn(c)
  end
end

-- Puts up to n of an item from the character's main inventory into the machine, wherever the
-- game puts it (fuel into the fuel slot, ingredients into the input).
function M.put(cmd)
  local c, e = open_entity(cmd, true)
  if not e then
    return
  end
  local main = c.get_main_inventory()
  if not main then
    return
  end
  if M.is_corpse(cmd) then
    return puppet.refuse_any("Can't put that in there")
  end
  local item = tostring(cmd.item or "")
  local want = count_arg(cmd)
  local moved = 0
  for _, entry in pairs(main.get_contents()) do
    if entry.name == item and moved < want then
      moved = moved + stacks.move_item(main, item, entry.quality, math.min(want - moved, entry.count), stacks.into(e))
    end
  end
  if moved == 0 then
    puppet.refuse_any("Can't put " .. item .. " in there")
  end
  puppet.send_inventory_now()
end

---------------------------------------------------------------------------------------------

function M.tick()
  local s = storage.f3d
  local sc = s.screen
  if not sc or game.tick < sc.due then
    return
  end
  local c = puppet.get()
  clear_emptied(sc)
  if not (c and sc.entity.valid) then
    return close(s)
  end
  if sc.entity.type ~= "entity-ghost" and not puppet.can_reach(c, sc.entity) and not remote_ok(c, sc) then
    return close(s, "Out of reach")
  end
  sc.due = game.tick + INTERVAL
  send_state(c, sc.entity, sc)
  -- Its recipe or filters set from the screen (or by circuits while it is open): Alt-mode's icon.
  sc.ai = alt_mode.check(sc.entity, sc.ai)
end

function M.reset()
  storage.f3d.screen = nil
end

return M
