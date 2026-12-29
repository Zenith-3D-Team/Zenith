-- Mods' vehicles that fly, told from their prototypes, for the client to draw them at a height (`eprops` `air`).
--
-- Factorio has no height for a car. A mod's aircraft is a car (or a legged vehicle) nothing solid stops: its
-- collision mask has none of the layers buildings, trees, water, players and trains are on. One made with the mod
-- AircraftRealism is two cars, one that collides on the ground and one that doesn't in the air; the mod swaps them
-- as the speed passes the plane's take-off speed, and moves its shadow away and out as it goes on to a second speed.
-- It keeps all that, for every plane any mod registers with it, in its own prototypes' `order` texts, which are
-- there to be read at run time. So no list of names here: Prototype data and map settings only, the same on
-- every peer.

local registry = require("scripts.registry")

local M = {}

-- What a ground vehicle collides with (the base game's car, tank and boats of the mods).
local SOLID = { "object", "is_object", "player", "train", "water_tile" }

local function free(mask)
  if type(mask) ~= "table" or type(mask.layers) ~= "table" then
    return false
  end
  for _, layer in ipairs(SOLID) do
    if mask.layers[layer] then
      return false
    end
  end
  return true
end

-- A spidertron's own mask is empty too: it walks, and its legs are what is stopped.
local function legs_free(proto)
  for _, leg in pairs(proto.spider_engine.legs) do
    local l = type(leg.leg) == "string" and prototypes.entity[leg.leg] or leg.leg
    if not free(l.collision_mask) then
      return false
    end
  end
  return true
end

local realism_cache

-- AircraftRealism's planes: {by = {name = config}}, empty without the mod (or with one that keeps them otherwise).
local function realism()
  if realism_cache then
    return realism_cache
  end
  realism_cache = {}
  local text, i = {}, 0
  while true do
    local p = prototypes.entity["aircraft-realism-plane-properties-" .. i]
    if not p then
      break
    end
    i = i + 1
    text[i] = p.order
  end
  if i > 0 then
    pcall(function()
      local ok, kept = serpent.load(table.concat(text))
      if ok and type(kept) == "table" then
        for _, c in pairs(kept.data) do
          if type(c.airborneName) == "string" and type(c.groundedName) == "string" then
            realism_cache[c.airborneName], realism_cache[c.groundedName] = c, c
          end
        end
      end
    end)
  end
  return realism_cache
end

-- The speed (tiles a tick) a plane of AircraftRealism's leaves the ground at and lands again under.
local function lift_off(c)
  local s = settings.global[c.transitionSpeedSetting]
  local unit = settings.global["aircraft-speed-unit"]
  local v = s and tonumber(s.value) or 0
  return v * (unit and unit.value == "mile/h" and 1.609 or 1) / 216
end

local function round(v)
  return math.floor(v * 10000 + 0.5) / 10000
end

-- `air` of a prototype: {take-off speed, speed it is all the way up at, height, its twin on the ground}: tiles a
-- tick, tiles and a prototype id, 0 for what isn't known. nil for anything that doesn't fly.
function M.air(proto)
  local t = proto.type
  if t ~= "car" and t ~= "spider-vehicle" then
    return nil
  end
  local ok, air = pcall(function()
    if not free(proto.collision_mask) then
      return nil
    end
    if t == "spider-vehicle" then
      -- (Without a height it is no aircraft: SpidertronEnhancements' dummy on the car or train one rides in.)
      local height = proto.height or 0
      return height > 0 and legs_free(proto) and { 0, 0, round(height), 0 } or nil
    end
    local c = realism()[proto.name]
    if not c or c.airborneName ~= proto.name then
      return { 0, 0, 0, 0 }
    end
    local v = lift_off(c)
    local twin = prototypes.entity[c.groundedName] and registry.entity_id(c.groundedName) or 0
    return { round(v), round(v + (tonumber(c.shadowEndSpeed) or 0)), 0, twin }
  end)
  return ok and air or nil
end

-- Whether a map setting is one of those the take-off speeds come from.
function M.sets(setting)
  if setting == "aircraft-speed-unit" then
    return true
  end
  for _, c in pairs(realism()) do
    if c.transitionSpeedSetting == setting then
      return true
    end
  end
  return false
end

-- Whether `name` is one of a pair of cars a mod swaps as the plane takes off and lands.
function M.swaps(name)
  return realism()[name] ~= nil
end

return M
