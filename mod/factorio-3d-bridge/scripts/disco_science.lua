-- Disco Science (the mod DiscoScience), when it is active: what the client needs to light the labs as it does.
-- `rs` carries it as `ds` {c, q, l}: the colours of the current research's packs in ingredient order, three numbers
-- 0..255 each, asked of the running mod (its remote interface knows other mods' packs too; unknown ones are left out,
-- magenta with none, as the mod does), whether its "high quality" patterns are on, and the labs it lights
-- [name, scale]. Nothing without the mod. Read only; the same on every peer.

local M = {}

local MOD = "DiscoScience"
local MAGENTA = { 255, 0, 255 }

local labs  -- from the prototypes, which can't change while this Lua state lives

-- Whether the mod prepared this lab (its data stage, also for other mods' labs through DiscoScience.prepareLab):
-- it gave it the script trigger "ds-create-lab".
local function prepared(proto)
  local ok, triggers = pcall(function() return proto.created_effect end)
  if not ok or type(triggers) ~= "table" then
    return false
  end
  for _, trigger in pairs(triggers) do
    for _, delivery in pairs(trigger.action_delivery or {}) do
      for _, effect in pairs(delivery.source_effects or {}) do
        if effect.effect_id == "ds-create-lab" then
          return true
        end
      end
    end
  end
  return false
end

local function lab_list()
  if labs then
    return labs
  end
  labs = {}
  local names = {}
  local all = prototypes.get_entity_filtered({ { filter = "type", type = "lab" } })
  for name, proto in pairs(all) do
    if prepared(proto) then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  for _, name in ipairs(names) do
    -- The mod keeps the scale other mods set to itself (setLabScale); a lab's size over the base lab's 3 tiles.
    local ok, width = pcall(function() return all[name].tile_width end)
    labs[#labs + 1] = { name, (ok and type(width) == "number" and width > 0) and width / 3 or 1 }
  end
  return labs
end

-- A Color as the mod keeps it ({r, g, b} or {[1], [2], [3]}, 0..1 or 0..255) as three numbers 0..255.
local function rgb(color)
  if type(color) ~= "table" then
    return nil
  end
  local r, g, b = color.r or color[1] or 0, color.g or color[2] or 0, color.b or color[3] or 0
  local k = (r > 1 or g > 1 or b > 1) and 1 or 255
  return math.floor(r * k + 0.5), math.floor(g * k + 0.5), math.floor(b * k + 0.5)
end

-- `current`: the force's current research (LuaTechnology) or nil. Returns the `ds` table, or nil without the mod.
function M.status(current)
  if not (script.active_mods[MOD] and remote.interfaces[MOD]) then
    return nil
  end
  local c = {}
  if current then
    for _, ingredient in pairs(current.research_unit_ingredients) do
      local ok, color = pcall(remote.call, MOD, "getIngredientColor", ingredient.name)
      local r, g, b = rgb(ok and color or nil)
      if r then
        c[#c + 1], c[#c + 2], c[#c + 3] = r, g, b
      end
    end
  end
  if #c == 0 then
    c = MAGENTA
  end
  local ok, hq = pcall(function() return settings.global["discoscience-high-quality"].value end)
  return { c = c, q = (ok and hq == false) and 0 or 1, l = lab_list() }
end

return M
