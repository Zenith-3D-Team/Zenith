-- Factorio's spidertron remote: the client keeps which spidertrons are selected (a player-less
-- character has no remote selection of its own) and sends them somewhere, or queues another
-- waypoint (Shift). Commands only, and the destinations they ask about (`spd`).
--
-- T3 (2.1): the remote used on a vehicle or character makes them follow it (LuaEntity::follow_target),
-- and a waypoint queued onto one of the queue's own (not the last) starts a patrol round the ones from
-- there to the end (2.1.7: autopilot_patrol_size), as a headless 2.1.24 does it: the queue is kept and
-- they loop. Both are feature-checked (pcall).

local transport = require("scripts.transport")
local world = require("scripts.world")
local puppet = require("scripts.puppet")
local teams = require("scripts.map_teams")

local M = {}

local MAX = 100 -- spidertrons per command

-- The character's force's spidertrons among the unit numbers in `list`.
local function spiders_of(list)
  local c = puppet.get()
  local out = {}
  if not (c and type(list) == "table") then
    return out
  end
  for i, u in ipairs(list) do
    if i > MAX then
      break
    end
    local e = tonumber(u) and game.get_entity_by_unit_number(math.floor(tonumber(u)))
    if e and e.valid and e.type == "spider-vehicle" and e.force == c.force then
      out[#out + 1] = e
    end
  end
  return out
end

-- A colour as [r, g, b] in 0-255 (Factorio's may be 0-1 or 0-255), white without one.
local function rgb(c)
  if type(c) ~= "table" then
    return { 255, 255, 255 }
  end
  local r, g, b = c.r or c[1] or 1, c.g or c[2] or 1, c.b or c[3] or 1
  local scale = (r > 1 or g > 1 or b > 1) and 1 or 255
  return { math.floor(r * scale + 0.5), math.floor(g * scale + 0.5), math.floor(b * scale + 0.5) }
end

-- A spidertron's field, or `default` where this Factorio hasn't got it.
local function field(e, key, default)
  local ok, v = pcall(function() return e[key] end)
  if ok and v ~= nil then
    return v
  end
  return default
end

-- {l = [unit, ...]}: sends `spd`, each spidertron's queued destinations, how many of the last ones
-- it patrols round (0: none), what it follows (unit, where it is; 0 none) and its colour (Factorio
-- draws the lines to the waypoints in it):
-- {l = [[unit, [[x, y], ...], patrol, follow unit, follow x, follow y, [r, g, b]], ...]} (fixed point).
function M.query(cmd)
  local l = {}
  for _, e in ipairs(spiders_of(cmd.l)) do
    local points = {}
    for i, p in ipairs(e.autopilot_destinations or {}) do
      points[i] = { world.fixed(p.x), world.fixed(p.y) }
    end
    local ps = tonumber(field(e, "autopilot_patrol_size", 0)) or 0
    local ft = field(e, "follow_target", nil)
    local fu, fx, fy = 0, 0, 0
    if ft and ft.valid and not teams.hides(ft, true) then
      fu, fx, fy = ft.unit_number or 0, world.fixed(ft.position.x), world.fixed(ft.position.y)
    end
    l[#l + 1] = { e.unit_number, points, ps, fu, fx, fy, rgb(field(e, "color", nil)) }
  end
  -- One asked about that is gone (destroyed, mined, another force's now): an empty record, or the
  -- client goes on drawing its last waypoints.
  local found = {}
  for _, rec in ipairs(l) do
    found[rec[1]] = true
  end
  for i, u in ipairs(type(cmd.l) == "table" and cmd.l or {}) do
    if i > MAX then
      break
    end
    local n = math.floor(tonumber(u) or 0)
    if n > 0 and not found[n] then
      found[n] = true
      l[#l + 1] = { n, {}, 0, 0, 0, 0, rgb(nil) }
    end
  end
  transport.send_now({ t = "spd", l = l })
end

-- The entity a spidertron is told to follow (`f`): any on its surface but itself.
local function follow_target(cmd, e)
  local n = tonumber(cmd.f)
  if not n or n <= 0 then
    return nil
  end
  local t = game.get_entity_by_unit_number(math.floor(n))
  if t and t.valid and t ~= e and t.surface == e.surface and not teams.hides(t) then
    return t
  end
  return nil
end

-- Shift with `pk` (1-based) on the queue's waypoint `pk`: each spidertron patrols round its own
-- waypoints from that one to the end. The game, queuing a point onto a waypoint with attempt_patrol,
-- sets autopilot_patrol_size to that many and adds nothing (2.1.24, headless); setting it does the
-- same on every 2.1 that has it, and each spidertron's own waypoint counts, whatever its place in the
-- formation. False when it can't (too few waypoints, or no patrols in this Factorio).
local function patrol(e, k)
  local dests = e.autopilot_destinations or {}
  if k < 1 or k >= #dests then
    return false
  end
  return (pcall(function() e.autopilot_patrol_size = #dests - k + 1 end))
end

-- Those of `list` on the surface the click was made on: the one the remote view shows, else the
-- character's. The point means nothing on another surface.
local function on_shown_surface(list)
  local c = puppet.get()
  local si = storage.f3d.view_si
  local shown = si and game.get_surface(si) or (c and c.surface)
  local out = {}
  for _, e in ipairs(list) do
    if e.surface == shown then
      out[#out + 1] = e
    end
  end
  return out
end

-- {l = [unit, ...], x, y (fixed), q? (0/1), f? (unit), pk? (1-based)}: Factorio's click with the
-- remote: the selected spidertrons walk there (their old waypoints dropped), or with q (Shift) it is
-- added to each one's queue. Several spidertrons keep their formation round the point, as the game's
-- remote does. `f` (without q): they follow that vehicle or character instead (T3). `pk` (with q):
-- the click was on the queue's waypoint pk, which starts a patrol from there (2.1.7).
function M.go(cmd)
  local list = spiders_of(cmd.l)
  if #list == 0 then
    return puppet.refuse_any("No spidertron selected")
  end
  list = on_shown_surface(list)
  if #list == 0 then
    return puppet.refuse_any("No spidertron selected on this surface")
  end
  local x, y = (tonumber(cmd.x) or 0) / 256, (tonumber(cmd.y) or 0) / 256
  local cx, cy = 0, 0
  for _, e in ipairs(list) do
    cx, cy = cx + e.position.x / #list, cy + e.position.y / #list
  end
  local k = tonumber(cmd.pk) and math.floor(tonumber(cmd.pk)) or nil
  for _, e in ipairs(list) do
    local at = { x = x, y = y }
    if #list > 1 then
      at = { x = x + e.position.x - cx, y = y + e.position.y - cy }
    end
    local target = cmd.q ~= 1 and follow_target(cmd, e) or nil
    if target and pcall(function() e.follow_target = target end) then
      -- following: the game keeps its own point round the target (follow_offset)
    elseif cmd.q == 1 then
      if not (k and patrol(e, k)) then
        e.add_autopilot_destination(at)
      end
    else
      e.autopilot_destination = nil
      e.add_autopilot_destination(at)
    end
  end
  M.query(cmd)
end

return M
