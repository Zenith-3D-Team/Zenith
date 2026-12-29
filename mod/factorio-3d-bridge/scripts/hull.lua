-- What happens to a space platform's edge, for the platform the client's world is on:
--   ptd   its damaged foundation tiles, each with the health it lost
--   pej   the items thrown overboard (by inserters that drop into space), each as it was launched: the game keeps
--         no other place of them, the client works out where they are
-- Tiles that are gone altogether are world.lua's (hull_check): their chunk is sent again.
--
-- Both are immediate and only read. What was said last is in storage.f3d.hull_said, one a client; the handshake and
-- a surface change forget it.

local transport = require("scripts.transport")
local world = require("scripts.world")
local platforms = require("scripts.platforms")
local registry = require("scripts.registry")
local budget = require("scripts.budget")
local perf = require("scripts.perf")
local rate = require("scripts.rate")

local M = {}

local PERIOD = 60
local TILES_AT, ITEMS_AT = 51, 19 -- ticks of the period nothing else runs on
local AGAIN = 600     -- ticks after which all is said again: either message can get lost
local MAX_TILES = 300
local MAX_ITEMS = 400 -- a message, the newest
local MOST_LOST = 49  -- a foundation tile has 50 health, and is gone without any
local READS_A_UNIT = 40 -- entries of a list read for a unit of the work budget

local function said()
  local s = storage.f3d
  local h = s.hull_said
  if not h then
    h = {}
    s.hull_said = h
  end
  return h
end

function M.reset()
  storage.f3d.hull_said = nil
end

-- [x, y, lost health, ...], row by row; the nearest to the focus when there are too many.
local function damaged(p, focus)
  local rows = {}
  for _, t in pairs(p.damaged_tiles) do
    if t.damage > 0 then
      rows[#rows + 1] = { t.position.x, t.position.y, math.max(1, math.min(MOST_LOST, math.floor(t.damage + 0.5))) }
    end
  end
  budget.spend(1 + #rows / READS_A_UNIT, "hull")
  local function order(a, b)
    return a[2] < b[2] or a[2] == b[2] and a[1] < b[1]
  end
  if #rows > MAX_TILES then
    for _, r in ipairs(rows) do
      r[4] = (r[1] - focus.x) ^ 2 + (r[2] - focus.y) ^ 2
    end
    table.sort(rows, function(a, b)
      if a[4] ~= b[4] then
        return a[4] < b[4]
      end
      return order(a, b)
    end)
  end
  local near = {}
  for i = 1, math.min(#rows, MAX_TILES) do
    near[i] = rows[i]
  end
  table.sort(near, order)
  local flat = {}
  for _, r in ipairs(near) do
    flat[#flat + 1] = r[1]
    flat[#flat + 1] = r[2]
    flat[#flat + 1] = r[3]
  end
  return flat
end

-- (Switched off, `on` false: the last list is emptied.)
local function send_tiles(p, surface, on)
  local h = said()
  local flat = on and damaged(p, storage.f3d.focus) or {}
  local sig = table.concat(flat, ",")
  -- (An empty list goes on being said now and then too: the one that says the last tile is mended can get lost.)
  if sig ~= (h.tiles or "") or h.tiles ~= nil and game.tick - h.tiles_at >= AGAIN then
    h.tiles, h.tiles_at = sig, game.tick
    transport.send_now({ t = "ptd", si = surface.index, l = flat })
  end
end

local function speed(v)
  return math.floor(v * 60 * 256 + 0.5)
end

-- [[item id, x, y, vx, vy, born, ends], ...]: those born after `since`.
local function ejected(p, since)
  local out = {}
  local list = p.ejected_items
  for _, it in pairs(list) do
    if it.creation_tick > since then
      local name = it.item.name
      local id = registry.item_id(type(name) == "string" and name or name.name)
      if id then
        local at, mv = it.position, it.movement -- (Factorio gives the movement as a plain pair)
        out[#out + 1] = { id, world.fixed(at.x), world.fixed(at.y), speed(mv.x or mv[1]), speed(mv.y or mv[2]), it.creation_tick, it.expiration_tick }
      end
    end
  end
  budget.spend(1 + #list / READS_A_UNIT, "hull")
  if #out > MAX_ITEMS then
    table.sort(out, function(a, b)
      for _, i in ipairs({ 6, 2, 3, 4, 5, 1 }) do
        if a[i] ~= b[i] then
          return a[i] > b[i]
        end
      end
      return false
    end)
    for i = #out, MAX_ITEMS + 1, -1 do
      out[i] = nil
    end
  end
  return out
end

local function send_items(p, surface)
  local h = said()
  local now = game.tick
  local all = h.all_at == nil or now - h.all_at >= AGAIN
  -- (This tick's may not all be thrown yet: they are said the next time.)
  local rows = ejected(p, all and -1 or h.items_to)
  local out, last = {}, now - 1
  for _, r in ipairs(rows) do
    if r[6] <= last then
      out[#out + 1] = r
    end
  end
  h.items_to = last
  if all then
    h.all_at = now
  end
  if #out > 0 then
    transport.send_now({ t = "pej", si = surface.index, l = out })
  end
end

function M.tick()
  local at = (game.tick + (storage.f3d.mp_slot or 0)) % PERIOD
  if at ~= TILES_AT and at ~= ITEMS_AT then
    return
  end
  local surface = world.surface()
  local p = platforms.of_surface(surface)
  if not (p and p.valid) then
    return
  end
  -- A server behind its time reads them half as often a level (rate.lua).
  local every = 2 ^ rate.level()
  if math.floor(game.tick / PERIOD) % every ~= 0 then
    return
  end
  if at == TILES_AT then
    send_tiles(p, surface, perf.on("plat_damage"))
  elseif perf.on("plat_ejected") then
    send_items(p, surface)
  end
end

return M
