-- The other players on the server, for Factorio's players list and the names over their
-- characters (the characters themselves come with the movers), and where the connected ones are on
-- the surface the client's world shows (`plp`, once a second while they move), for the map and the
-- minimap. Read-only.

local transport = require("scripts.transport")
local puppet = require("scripts.puppet")
local world = require("scripts.world")
local teams = require("scripts.map_teams")

local M = {}

local INTERVAL = 60
local RESEND_TICKS = 600

local function get(obj, key)
  local ok, v = pcall(function() return obj[key] end)
  if ok then
    return v
  end
  return nil
end

local function byte(v)
  v = tonumber(v) or 0
  if v <= 1 then
    v = v * 255 -- colours may be 0-1 or 0-255
  end
  return math.max(0, math.min(255, math.floor(v + 0.5)))
end

-- The armour a character wears (item name, "" for none): the client draws its look.
local function armor_of(c)
  if not (c and c.valid) then
    return ""
  end
  local inv = c.get_inventory(defines.inventory.character_armor)
  local stack = inv and inv[1]
  return (stack and stack.valid_for_read and stack.name) or ""
end

-- Where a player stands: their character's surface and place, else their own.
local function whereabouts(p, c)
  local on = (c and c.valid and c.surface) or get(p, "physical_surface") or get(p, "surface")
  local pos = (c and c.valid and c.position) or get(p, "physical_position") or get(p, "position")
  return on, pos
end

-- (map_teams.lua) A player of another team where the client's force can't see them.
local function out_of_sight(p, c)
  if not teams.on() or not teams.other(p) then
    return false
  end
  local on, pos = whereabouts(p, c)
  return not (on and pos) or teams.dark(on, pos)
end

-- [index, name, connected 0/1, r, g, b, character unit (0: none), surface name, admin 0/1,
-- afk ticks, tag, armour] per player, and which of them the client plays (0: the bridge's own
-- character). Surface and armour are "" for another team's player out of sight.
local function player_list()
  local list = {}
  for _, p in pairs(game.players) do
    local color = get(p, "color") or {}
    local c = get(p, "character")
    local surface = get(p, "physical_surface") or get(p, "surface")
    local hidden = out_of_sight(p, c)
    list[#list + 1] = {
      p.index, p.name, p.connected and 1 or 0,
      byte(color.r or color[1]), byte(color.g or color[2]), byte(color.b or color[3]),
      (c and c.valid and c.unit_number) or 0,
      surface and not hidden and surface.name or "",
      get(p, "admin") and 1 or 0,
      math.floor(tonumber(get(p, "afk_time")) or 0),
      tostring(get(p, "tag") or ""),
      hidden and "" or armor_of(c),
    }
  end
  local c = puppet.get()
  local me = c and (puppet.player_of(c) or puppet.held_for())
  return list, me and me.index or 0, c and c.unit_number or 0
end

local function tick_list()
  -- Its own phase: the bridge's periodic jobs all fell on the same tick once a second (budget.lua).
  if (game.tick + 31) % INTERVAL ~= 0 then
    return
  end
  local s = storage.f3d
  local list, me, unit = player_list()
  local parts = { me, unit }
  for _, r in ipairs(list) do
    -- afk time changes every tick; only whether someone is away counts.
    parts[#parts + 1] = table.concat({ r[1], r[2], r[3], r[4], r[5], r[6], r[7], r[8], r[9], r[10] > 18000 and 1 or 0, r[11], r[12] }, "/")
  end
  local sig = table.concat(parts, ",")
  if s.pl_sig == sig and game.tick - (s.pl_tick or 0) < RESEND_TICKS then
    return
  end
  s.pl_sig, s.pl_tick = sig, game.tick
  transport.send_list(transport.send_now, { t = "pl", me = me, u = unit }, list)
end

-- [index, x, y (1/256 tile), direction] of each connected player but the client's own, on the
-- surface the client's world shows (world.surface), with that surface's index: Factorio's map and
-- minimap draw the other players where they are, however far away. Another team's only in sight, and with
-- several teams none a script took off the map (LuaPlayer.show_on_map).
local function positions(me)
  local surface = world.surface()
  local list = {}
  if not (surface and surface.valid) then
    return list, 0
  end
  for _, p in pairs(game.players) do
    if p.connected and p.index ~= me then
      local c = get(p, "character")
      local on, pos = whereabouts(p, c)
      if on and on.index == surface.index and pos and not out_of_sight(p, c)
          and not (teams.on() and get(p, "show_on_map") == false) then
        list[#list + 1] = { p.index, math.floor((pos.x or pos[1] or 0) * 256 + 0.5), math.floor((pos.y or pos[2] or 0) * 256 + 0.5),
          (c and c.valid and tonumber(get(c, "direction"))) or 0 }
      end
    end
  end
  return list, surface.index
end

local function tick_positions()
  if (game.tick + 47) % INTERVAL ~= 0 then
    return
  end
  local s = storage.f3d
  local c = puppet.get()
  local me = c and (puppet.player_of(c) or puppet.held_for())
  local list, si = positions(me and me.index or 0)
  -- Only a move of half a tile or more counts, so players standing still cost nothing.
  local parts = { si }
  for _, r in ipairs(list) do
    parts[#parts + 1] = table.concat({ r[1], math.floor(r[2] / 128), math.floor(r[3] / 128), r[4] }, "/")
  end
  local sig = table.concat(parts, ",")
  if s.plp_sig == sig and game.tick - (s.plp_tick or 0) < RESEND_TICKS then
    return
  end
  s.plp_sig, s.plp_tick = sig, game.tick
  transport.send_now({ t = "plp", si = si, l = list })
end

function M.tick()
  tick_list()
  tick_positions()
end

function M.send_initial()
  storage.f3d.pl_sig = nil
  storage.f3d.pl_tick = -RESEND_TICKS
  storage.f3d.plp_sig = nil
  storage.f3d.plp_tick = -RESEND_TICKS
end

return M
