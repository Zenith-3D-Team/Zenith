-- QOL U2: Factorio 2.1.25's deconstruction planner filter for mining drills with nothing left to
-- mine. Neither 2.1.24 nor 2.1.25 has it in the Lua API (LuaItemCommon and LuaRecord have no field
-- for it; 2.1.25's changelog names no scripting change), and an exchange string's settings key the
-- game doesn't know is dropped on import (measured in 2.1.24: import_stack succeeds, export_stack
-- leaves it out). So the bridge does it on any version: a planner the client ticked it on carries
-- KEY in its string's settings; the mod keeps that by the planner's item_number (it stays with the
-- item wherever it moves; an import makes a new one), puts it back into the string it exports, and
-- such a planner marks only the mining drills whose mining area holds nothing they can mine (the
-- planner's whitelist or blacklist still applies). Only deconstruction planners' strings are
-- decoded (they are a few hundred bytes).

local M = {}

M.KEY = "zenith_depleted_drills"

-- By item number, for the whole save: an item keeps its number whoever holds it, whichever client comes or goes,
-- and through an update of the bridge. (Up to 0.3.3 each client's state had its own, which an update forgot:
-- `depleted_planners`, taken over here; session.lua does it for every client before it cleans up.)
local function store()
  storage.f3d_depleted = storage.f3d_depleted or {}
  local s = storage.f3d
  if s and s.depleted_planners then
    for n, on in pairs(s.depleted_planners) do
      storage.f3d_depleted[n] = on
    end
    s.depleted_planners = nil
  end
  return storage.f3d_depleted
end
M.take_over = store

local function decode(data)
  if type(data) ~= "string" or data:sub(1, 1) ~= "0" then
    return nil
  end
  local ok, json = pcall(helpers.decode_string, data:sub(2))
  if not (ok and type(json) == "string") then
    return nil
  end
  local ok_t, t = pcall(helpers.json_to_table, json)
  return ok_t and type(t) == "table" and t or nil
end

local function item_number(stack)
  local ok, n = pcall(function() return stack.valid_for_read and stack.is_deconstruction_item and stack.item_number end)
  return ok and n or nil
end

-- Whether the planner in this stack has it.
function M.on(stack)
  local n = item_number(stack)
  return n ~= nil and store()[n] == true
end

-- After a string was imported into the stack: whether it asked for it.
function M.imported(stack, data)
  local n = item_number(stack)
  if not n then
    return
  end
  local t = decode(data)
  local body = t and t.deconstruction_planner
  local settings = type(body) == "table" and body.settings
  store()[n] = (type(settings) == "table" and settings[M.KEY] == true) or nil
end

-- A planner copied into another stack takes it along.
function M.copied(from, to)
  local n = item_number(to)
  if n then
    store()[n] = M.on(from) or nil
  end
end

-- The string a planner exports, with it in its settings when the planner has it.
function M.exported(stack, data)
  if not M.on(stack) then
    return data
  end
  local t = decode(data)
  local body = t and t.deconstruction_planner
  if type(body) ~= "table" then
    return data
  end
  if type(body.settings) ~= "table" then
    body.settings = {}
  end
  body.settings[M.KEY] = true
  local ok, s = pcall(function() return "0" .. helpers.encode_string(helpers.table_to_json(t)) end)
  return ok and s or data
end

-- Whether a mining drill has nothing left to mine: its status says so, or its mining area holds no
-- resource of a category it mines (a drill with no power says no_power, not no_minable_resources:
-- measured in 2.1.24).
function M.depleted(e)
  local ok_s, status = pcall(function() return e.status end)
  if ok_s and status == defines.entity_status.no_minable_resources then
    return true
  end
  local ok, found = pcall(function()
    local categories = e.prototype.resource_categories or {}
    for _, r in pairs(e.surface.find_entities_filtered({ area = e.mining_area, type = "resource" })) do
      if categories[r.prototype.resource_category] then
        return true
      end
    end
    return false
  end)
  return ok and not found
end

-- The planner's entity filters as a set of names, and whether they are a blacklist.
local function filters_of(stack)
  local names, any = {}, false
  local ok, list = pcall(function() return stack.entity_filters end)
  for _, f in pairs(ok and list or {}) do
    local name = type(f) == "table" and f.name or f
    if type(name) == "string" then
      names[name] = true
      any = true
    end
  end
  local ok_m, mode = pcall(function() return stack.entity_filter_mode end)
  local black = ok_m and mode == defines.deconstruction_item.entity_filter_mode.blacklist
  return names, any, black
end

-- A planner's stack that is about to be destroyed: nothing is kept for it.
function M.forget(stack)
  local n = item_number(stack)
  if n then
    store()[n] = nil
  end
end

-- Whether the planner's entity filters let an entity of this name through (none set: all).
function M.takes(stack, name)
  local names, any, black = filters_of(stack)
  return not any or (names[name] == true) ~= black
end

-- The force's mining drills in the area that the planner takes with it on: depleted, and through
-- its filters.
function M.drills(stack, surface, area, force)
  local names, any, black = filters_of(stack)
  local out = {}
  for _, e in pairs(surface.find_entities_filtered({ area = area, type = "mining-drill", force = force })) do
    if (not any or (names[e.name] == true) ~= black) and M.depleted(e) then
      out[#out + 1] = e
    end
  end
  return out
end

return M
