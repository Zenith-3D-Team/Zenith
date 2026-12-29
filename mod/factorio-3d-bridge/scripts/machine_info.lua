-- What Factorio's production windows show beyond inventories, for the open machine screen (gui):
-- the recipe's ingredients and products (the recipe row, ghost slots and missing ingredients), the
-- burner's fuel left, the productivity bar, a drill's progress and resource, a lab's packs, the
-- temperature bar, the recipe chooser's groups, and a logistic chest's request settings.
-- Read-only except for set_chest_logistics. Every read is guarded: what a version or entity lacks
-- is left out.

local entity_ui = require("scripts.entity_ui")
local products = require("scripts.products")

local M = {}

local function try(fn)
  local ok, v = pcall(fn)
  if ok then
    return v
  end
  return nil
end

local function inner_type(e)
  return e.type == "entity-ghost" and e.ghost_type or e.type
end

local function inner_proto(e)
  return e.type == "entity-ghost" and e.ghost_prototype or e.prototype
end

local function inner_name(e)
  return e.type == "entity-ghost" and e.ghost_name or e.name
end

local function thousandths(v)
  return math.max(0, math.min(1000, math.floor(v * 1000 + 0.5)))
end

local function name_of(v)
  if type(v) == "string" then
    return v
  end
  return v and try(function() return v.name end) or nil
end

-- A recipe (LuaRecipe or LuaRecipePrototype) -> {i, o, e, od?}: ingredients, products (their average), seconds, and
-- the products' chances and amount ranges when they have any (products.detail).
function M.recipe_details(recipe)
  if not recipe then
    return nil
  end
  return try(function()
    return { i = products.amounts(recipe.ingredients), o = products.amounts(recipe.products), e = recipe.energy,
      od = products.detail(recipe.products) }
  end)
end

-- [group, group order, subgroup order .. " " .. subgroup, recipe order] for the recipe chooser.
function M.recipe_group(recipe)
  return try(function()
    return { recipe.group.name, recipe.group.order, recipe.subgroup.order .. " " .. recipe.subgroup.name, recipe.order }
  end) or { "", "", "", "" }
end

-- The furnace's last recipe (2.x: {name, quality}), for its product row while it is idle.
local function previous_recipe(e)
  local prev = try(function() return e.previous_recipe end)
  if not prev then
    return nil
  end
  local name = name_of(prev.name) or name_of(prev)
  return name and try(function() return e.force.recipes[name] end) or nil
end

local function drill_fields(msg, e)
  local target = try(function() return e.mining_target end)
  local progress = try(function() return e.mining_progress end) or try(function() return e.crafting_progress end)
  if type(progress) == "number" then
    msg.mp = thousandths(progress)
  end
  if not (target and target.valid) then
    return
  end
  msg.mt = target.name
  -- A fluid resource (crude oil): its yield per second, in hundredths, like the pumpjack's "4.3/s".
  local rate = try(function()
    local mp = target.prototype.mineable_properties
    local product = mp.products and mp.products[1]
    if not (product and product.type == "fluid") then
      return nil
    end
    local normal = target.prototype.normal_resource_amount
    local yield = normal and normal > 0 and target.amount / normal or 1
    -- The entity's own speed and productivity bonuses (modules, beacons, the force's mining productivity),
    -- the same figures modules.lua's hover rate uses; absent when the API gives none.
    local sb = try(function() return e.speed_bonus end) or 0
    local pb = math.max(0, try(function() return e.productivity_bonus end) or 0)
    local speed = e.prototype.mining_speed * math.max(0.2, 1 + sb)
    return speed * yield * products.expected(product, pb) / (mp.mining_time or 1)
  end)
  if type(rate) == "number" then
    msg.mr = math.floor(rate * 100 + 0.5)
  end
end

-- The requester point that carries "trash unrequested", by entity type.
local REQUESTER_POINTS = {
  ["logistic-container"] = "logistic_container", ["cargo-landing-pad"] = "cargo_landing_pad_requester",
  ["rocket-silo"] = "rocket_silo_requester", ["spider-vehicle"] = "spidertron_requester",
  car = "car_requester", roboport = "roboport_requester",
}

-- {tu (trash unrequested), no_tu?, on?, mv?, rb? (request from buffers), sec, del?, pick?, in_net?}
-- for requester and buffer chests, landing pads, rocket silos, spidertrons and roboports.
local function chest_logistics(e, space)
  local t = inner_type(e)
  local point_name = REQUESTER_POINTS[t]
  if not point_name then
    return nil
  end
  local proto = inner_proto(e)
  if t == "logistic-container" then
    local mode = try(function() return proto.logistic_mode end)
    if mode ~= "requester" and mode ~= "buffer" then
      return nil
    end
  end
  local sec = space.sections_of(e)
  if not sec then
    return nil
  end
  local info = { sec = sec }
  local point = try(function() return e.get_logistic_point(defines.logistic_member_index[point_name]) end)
  if t == "roboport" then
    info.tu = 0
    info.no_tu = 1
  else
    local trash = point and try(function() return point.trash_not_requested end)
    info.tu = trash and 1 or 0
  end
  if point then
    local enabled = try(function() return point.enabled end)
    if enabled ~= nil then
      info.on = enabled and 1 or 0
    end
    local del, pick = space.point_transfers(point)
    if del then
      info.del = del
    end
    if pick then
      info.pick = pick
    end
    info.in_net = try(function() return point.logistic_network ~= nil end) and 1 or 0
  end
  if t == "spider-vehicle" then
    info.mv = try(function() return e.enable_logistics_while_moving end) and 1 or 0
  end
  if t == "logistic-container" and try(function() return proto.logistic_mode end) == "requester" then
    info.rb = try(function() return e.request_from_buffers end) and 1 or 0
  end
  return info
end

-- [grams in the rocket, grams it can lift] for a rocket silo's "Rocket capacity usage".
local function rocket_weight(e)
  local inv = try(function() return e.get_inventory(defines.inventory.rocket_silo_rocket) end)
  if not inv then
    return nil
  end
  local used = 0
  for i = 1, #inv do
    local stack = inv[i]
    if stack.valid_for_read then
      used = used + stack.count * (try(function() return stack.prototype.weight end) or 0)
    end
  end
  local lift = try(function() return prototypes.utility_constants.default_rocket_lift_weight end) or 1000000
  return { math.floor(used + 0.5), math.floor(lift + 0.5) }
end


-- [[slot, thousandths], ...]: what is left of the pack the lab has started on, for each slot
-- holding that pack (Factorio's orange pie over the slot). 2.1 keeps it in the lab
-- (LuaEntity.get_stored_durability), as a share of the pack's durability (1 for science packs, which
-- are plain items there). Packs not started are left out.
local function lab_durability(e)
  local inv = try(function() return e.get_inventory(defines.inventory.lab_input) end)
  if not inv then
    return nil
  end
  local out = {}
  for i = 1, #inv do
    local stack = inv[i]
    if stack.valid_for_read then
      local stored = try(function() return e.get_stored_durability(stack.name) end)
      local left = stored and stored.durability
      local full = try(function() return stack.prototype.get_durability() end) or 1
      if type(left) == "number" and left > 0 and left < full then
        out[#out + 1] = { i, thousandths(left / full) }
      end
    end
  end
  return out
end

-- Whether the force has any mining productivity technology researched (or bonus > 0),
-- for Factorio's empty productivity bar on mining drills.
local function has_mining_productivity(force)
  if not force then
    return false
  end
  local fb = try(function() return force.mining_drill_productivity_bonus end)
  if type(fb) == "number" and fb > 0 then
    return true
  end
  local techs = try(function() return force.technologies end)
  if type(techs) ~= "table" then
    return false
  end
  for _, tech in pairs(techs) do
    if try(function() return tech.researched end) == true then
      local effects = try(function() return tech.prototype.effects end)
      if type(effects) == "table" then
        for _, eff in ipairs(effects) do
          if eff and eff.type == "mining-drill-productivity-bonus" then
            return true
          end
        end
      end
    end
  end
  return false
end

function M.fill(msg, e, kind, space, with_lists)
  local t = inner_type(e)
  local proto = inner_proto(e)
  if kind == "crafter" or kind == "furnace" or kind == "silo" then
    local recipe = try(function() return e.get_recipe() end)
    if not recipe and kind == "furnace" then
      recipe = previous_recipe(e)
      if recipe then
        msg.rp = recipe.name
      end
    end
    msg.rd = M.recipe_details(recipe)
    -- A rocket silo crafts rocket parts like an assembler (screens.lua sets these for crafters).
    if kind == "silo" and recipe then
      msg.recipe = recipe.name
      local progress = try(function() return e.crafting_progress end)
      if type(progress) == "number" then
        msg.pr = thousandths(progress)
      end
    end
    -- A fixed recipe (the captive biter spawner's) has no "change recipe" button.
    if kind == "crafter" and try(function() return proto.fixed_recipe end) then
      msg.fixed = 1
    end
  end
  if kind == "crafter" or kind == "furnace" or t == "mining-drill" or kind == "silo" then
    local bonus = try(function() return e.productivity_bonus end)
    local force_bonus = t == "mining-drill" and try(function() return e.force.mining_drill_productivity_bonus end) or 0
    local total = type(bonus) == "number" and bonus or 0
    if type(force_bonus) == "number" and force_bonus > total then
      total = force_bonus
    end
    local show_empty = t == "mining-drill" and total == 0 and has_mining_productivity(e.force)
    if total > 0 or show_empty then
      msg.pb = math.floor(total * 1000 + 0.5)
      local progress = try(function() return e.bonus_progress end)
      if t == "mining-drill" then
        local target = try(function() return e.mining_target end)
        local raw = try(function() return e.bonus_mining_progress end)
        local time = target and try(function() return target.prototype.mineable_properties.mining_time end)
        progress = raw and time and time > 0 and raw / time or 0
      end
      if type(progress) == "number" then
        msg.bp = thousandths(progress)
      end
    end
  end
  if t == "mining-drill" then
    drill_fields(msg, e)
  end
  -- The burning fuel left: the same value as entity_ui's `bu`, under the name the production
  -- windows read.
  msg.bn = try(function() return entity_ui.burner_left(e) end)
  local temperature = try(function() return e.temperature end)
  if type(temperature) == "number" then
    msg.tc = math.floor(temperature * 100 + 0.5)
    msg.tmax = try(function() return (proto.heat_buffer_prototype or proto.heat_energy_source_prototype).max_temperature end)
  end
  if with_lists and (t == "lab") then
    msg.li = try(function() return proto.lab_inputs end)
  end
  if t == "lab" then
    local ld = lab_durability(e)
    if ld and #ld > 0 then
      msg.ld = ld
    end
  end
  msg.lc = chest_logistics(e, space)
  if kind == "silo" then
    msg.rw = rocket_weight(e)
  end
  -- Health [hp, max_hp] for entities showing health pips in their preview (captive biter spawner
  -- always, and any damaged entity).
  if e.type ~= "entity-ghost" then
    local hp, mhp = try(function() return e.health end), try(function() return e.max_health end)
    if type(hp) == "number" and type(mhp) == "number" and mhp > 0
        and (hp < mhp or inner_name(e) == "captive-biter-spawner") then
      msg.hp = { math.floor(hp + 0.5), math.floor(mhp + 0.5) }
    end
  end
  -- The force's logistic groups, for the section header's group picker (with the recipe list).
  if with_lists and (t == "constant-combinator" or try(function() return e.get_logistic_sections() end)) then
    msg.lgs = try(function() return e.force.get_logistic_groups() end)
    msg.lgd = msg.lgs and space.group_details(e.force, msg.lgs) or nil
  end
  if (msg.lc or msg.lg or t == "constant-combinator") and not msg.ql then
    local q = space.qualities(e.force)
    if q and #q > 1 then
      msg.ql = q
    end
  end
end

-- The hub or landing pad a cargo bay is part of (nil for anything else, or a loose bay).
function M.bay_owner(e)
  if inner_type(e) ~= "cargo-bay" then
    return nil
  end
  local owner = try(function() return e.cargo_bay_connection_owner end)
  return owner and owner.valid and owner.unit_number and owner or nil
end

-- {u, tu? 0/1, on? 0/1, mv? 0/1, rb? 0/1}: logistic requester point and spidertron toggles.
function M.set_chest_logistics(e, cmd)
  local t = inner_type(e)
  local point_name = REQUESTER_POINTS[t]
  if not point_name then
    error("nothing with requests")
  end
  local point = (cmd.tu ~= nil or cmd.on ~= nil) and e.get_logistic_point(defines.logistic_member_index[point_name]) or nil
  if cmd.tu ~= nil and t ~= "roboport" then
    point.trash_not_requested = cmd.tu == 1
  end
  if cmd.on ~= nil then
    point.enabled = cmd.on == 1
  end
  if cmd.mv ~= nil and t == "spider-vehicle" then
    e.enable_logistics_while_moving = cmd.mv == 1
  end
  if cmd.rb ~= nil then
    e.request_from_buffers = cmd.rb == 1
  end
end

return M
