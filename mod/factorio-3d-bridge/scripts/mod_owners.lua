-- Where each prototype comes from (QOL E5): the mod that made it and the mods that changed it, in
-- order, for the client's "Base mod › Space Age" line in tooltips (Factorio's Interface setting
-- "Show mod owners in tooltips"). Sent once with the handshake's prototype data as `phist`.
--
-- 2.0 moved LuaBootstrap::get_prototype_history to LuaPrototypes::get_history(type, name), which
-- 2.1.24 has ({created, changed}); the old one is tried too, and without either nothing is sent.
-- Only prototypes that aren't the base mod's own and unchanged are listed (the client shows no line
-- for those): about 1400 of Space Age's 2500 items, entities, fluids, recipes, technologies and tiles,
-- in 16 histories: 13 parts, 37 kB, built in 10 ms (measured on 2.1.24 with Space Age). Made from
-- prototypes alone, once per load (control.lua's warm-up), nothing in `storage`.

local transport = require("scripts.transport")

local M = {}

-- Parts of about this many bytes of names (the reliable stream's other lists keep theirs small too).
M.PART_BYTES = 3000

local KINDS = { "item", "entity", "fluid", "recipe", "technology", "tile" }
local subtyped = { item = true, entity = true }

function M.history_fn()
  local ok, fn = pcall(function() return prototypes.get_history end)
  if ok and type(fn) == "function" then
    return fn
  end
  ok, fn = pcall(function() return script.get_prototype_history end)
  if ok and type(fn) == "function" then
    return fn
  end
  return nil
end

-- [[created, [changed, ...], kind, [names...]], ...] split into parts; false without the API.
local function build()
  local get = M.history_fn()
  if not get then
    return false
  end
  local groups, order = {}, {}
  for _, kind in ipairs(KINDS) do
    local ok, list = pcall(function() return prototypes[kind] end)
    local names = {}
    for name in pairs(ok and list or {}) do
      names[#names + 1] = name
    end
    table.sort(names)
    for _, name in ipairs(names) do
      -- Items and entities by their own type ("module", "assembling-machine"); a recipe's, fluid's,
      -- technology's or tile's type is its kind.
      local okh, h = pcall(function() return get(subtyped[kind] and list[name].type or kind, name) end)
      if okh and type(h) == "table" and type(h.created) == "string" then
        local changed = {}
        for _, m in ipairs(h.changed or {}) do
          if m ~= script.mod_name then -- (our own marks, blasts.lua, are no change a player would look for)
            changed[#changed + 1] = m
          end
        end
        if not (h.created == "base" and #changed == 0) then
          local key = kind .. "|" .. h.created .. ">" .. table.concat(changed, ">")
          local g = groups[key]
          if not g then
            g = { h.created, changed, kind, {} }
            groups[key] = g
            order[#order + 1] = g
          end
          g[4][#g[4] + 1] = name
        end
      end
    end
  end
  -- Each group's names cut into rows that fit a part, rows packed into parts.
  local parts, part, size = {}, {}, 0
  for _, g in ipairs(order) do
    local head = #g[1] + #table.concat(g[2], "") + 3 * #g[2] + #g[3] + 16
    local row, row_size = nil, 0
    for _, name in ipairs(g[4]) do
      local b = #name + 3
      if not row or size + row_size + b > M.PART_BYTES then
        if row then
          part[#part + 1] = row
          size = size + row_size
        end
        if size + head + b > M.PART_BYTES and #part > 0 then
          parts[#parts + 1] = part
          part, size = {}, 0
        end
        row, row_size = { g[1], g[2], g[3], {} }, head
      end
      row[4][#row[4] + 1] = name
      row_size = row_size + b
    end
    if row then
      part[#part + 1] = row
      size = size + row_size
    end
  end
  -- At least one part, empty in a game of the base mod alone, so the client forgets an earlier game's.
  if #part > 0 or #parts == 0 then
    parts[#parts + 1] = part
  end
  return parts
end

local cache

function M.warm()
  if cache == nil then
    cache = build()
  end
end

-- The `phist` messages, new tables each time (the outbox numbers them); none without the API.
function M.messages()
  M.warm()
  local out = {}
  for i, p in ipairs(cache or {}) do
    out[#out + 1] = { t = "phist", part = i, parts = #cache, l = p }
  end
  return out
end

function M.send()
  for _, msg in ipairs(M.messages()) do
    transport.send_reliable(msg)
  end
end

return M
