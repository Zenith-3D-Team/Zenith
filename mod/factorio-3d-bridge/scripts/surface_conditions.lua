-- What a surface's properties (gravity, pressure, magnetic field...) forbid: buildings (space.lua, building.lua) and
-- recipes (screens.lua, puppet.lua). Reads only prototypes and the surface, so every peer answers the same.

local perf = require("scripts.perf")

local M = {}

-- An open side of a range is the biggest double, which JSON would write as 300 digits.
local OPEN = 1e9

local function try(obj, key)
  local ok, v = pcall(function() return obj[key] end)
  return ok and v or nil
end

-- The set comes from prototypes alone (module-local is fine); `set` false: no list (a data stage that failed).
local lightning_cache = {}

-- Whether a surface's planet has lightning, from the data stage's zenith-planets list (Fulgora); platforms and
-- script surfaces have none. Without the list: true, as nothing is known.
function M.lightning_on(surface)
  local set = lightning_cache.set
  if set == nil then
    set = false
    local ok, list = pcall(function() return prototypes.mod_data["zenith-planets"].get("lightning") end)
    if ok and type(list) == "table" then
      set = {}
      for _, name in pairs(list) do
        set[name] = true
      end
    end
    lightning_cache.set = set
  end
  if not set then
    return true
  end
  local planet = try(surface, "planet")
  return planet ~= nil and set[planet.name] == true
end

-- Whether Factorio checks no conditions on this surface (the editor's switch, test surfaces).
function M.ignored(surface)
  return try(surface, "ignore_surface_conditions") == true
end

-- The first condition `proto` (an entity's or a recipe's prototype) fails on `surface`, as {property, min, max, value},
-- or nil. A lightning rod or collector where there is no lightning fails "lightning", which is no surface property.
function M.failed(surface, proto)
  if M.ignored(surface) then
    return nil
  end
  if try(proto, "type") == "lightning-attractor" and not M.lightning_on(surface) then
    return { "lightning", 1, OPEN, 0 }
  end
  for _, cond in pairs(try(proto, "surface_conditions") or {}) do
    local ok, value = pcall(function() return surface.get_property(cond.property) end)
    if ok and value and (value < cond.min or value > cond.max) then
      return { cond.property, cond.min, cond.max, value }
    end
  end
  return nil
end

-- A prototype's conditions for the wire: [[property, min, max], ...], or nil without any.
function M.list(proto)
  local out = {}
  for _, cond in pairs(try(proto, "surface_conditions") or {}) do
    out[#out + 1] = { cond.property, math.max(cond.min, -OPEN), math.min(cond.max, OPEN) }
  end
  return #out > 0 and out or nil
end

local UNITS = { pressure = " hPa", gravity = " m/s²", ["magnetic-field"] = " %", ["solar-power"] = " %" }

local function num(v)
  return tostring(math.floor(v * 10 + 0.5) / 10)
end

-- "<what>: gravity is 0 m/s², it needs at least 0.1 m/s²" for what M.failed found.
function M.why(what, f)
  if f[1] == "lightning" then
    return what .. ": this surface has no lightning"
  end
  local unit = UNITS[f[1]] or ""
  local low = f[4] < f[2]
  return string.format("%s: %s is %s%s, it needs at %s %s%s", what, f[1]:gsub("-", " "), num(f[4]), unit,
    low and "least" or "most", num(low and f[2] or f[3]), unit)
end

-- "Can't craft <recipe> here: ..." when the surface forbids it, or nil (/f3d-perf recipe_conditions).
function M.cant_craft(surface, name)
  local proto = perf.on("recipe_conditions") and prototypes.recipe[name]
  local f = proto and M.failed(surface, proto)
  return f and M.why("Can't craft " .. name .. " here", f) or nil
end

return M
