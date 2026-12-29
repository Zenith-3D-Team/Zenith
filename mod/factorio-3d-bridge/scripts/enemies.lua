-- What enemies near the client's camera are attacking, so the client doesn't have to guess:
-- biters and spitters that are in range of the target of their attack command (a unit's
-- `distraction_command`, or its own command), and worms with a `shooting_target`. The list goes
-- out a few times a second; the client lets an attack lapse when it stops being listed. And which
-- worms are raised (`mst`, below).
--
-- Nothing in the game is changed. What this keeps in `storage` (rate.lua's schedule, the budget's
-- learned cost) is written only in on_tick from what the game has, so it is safe in multiplayer.

local transport = require("scripts.transport")
local world = require("scripts.world")
local map = require("scripts.map")
local rate = require("scripts.rate")
local movers = require("scripts.movers")
local teams = require("scripts.map_teams")
local machine_state = require("scripts.machine_state")

local M = {}

-- For tests and probes, never in storage: searches for a worm's enemy.
M.counts = { worm_searches = 0 }

local INTERVAL = 10
local MAX_ATTACKERS = 1000
-- Slack on the attack range, in tiles: units start their attack from just outside it.
local SLACK = 0.75

-- Attack ranges by unit prototype, derived from prototypes only (the same on every peer).
local ranges = {}

local function range_of(e)
  local r = ranges[e.name]
  if r == nil then
    r = 1
    local ok, params = pcall(function() return e.prototype.attack_parameters end)
    if ok and params and params.range then
      r = params.range
    end
    ranges[e.name] = r
  end
  return r
end

local function attack_target(e)
  local c = e.commandable
  if not c then
    return nil
  end
  local attack = defines.command.attack
  local cmd = c.distraction_command
  if not (cmd and cmd.type == attack) then
    cmd = c.command
    if not (cmd and cmd.type == attack) then
      return nil
    end
  end
  local t = cmd.target
  if t and t.valid then
    return t
  end
  return nil
end

-- Distance from a unit to the nearest edge of the target's box (its centre for small things).
local function gap(e, t)
  local p, q = e.position, t.position
  local box = t.bounding_box
  local dx = math.max(box.left_top.x - p.x, 0, p.x - box.right_bottom.x)
  local dy = math.max(box.left_top.y - p.y, 0, p.y - box.right_bottom.y)
  if box.left_top.x == box.right_bottom.x then
    dx, dy = p.x - q.x, p.y - q.y
  end
  return math.sqrt(dx * dx + dy * dy)
end

-- one_search (perf.lua): the units come from the movers' search (movers.found), and worms, which don't
-- move, from a search of their own every WORM_EVERY ticks (or when the surface, the radius or the focus by
-- WORM_MOVE tiles changed), kept in storage (s.en_worms): which worms are said to be raised hangs on it, and
-- those messages must be the same on every peer.
local WORM_EVERY = 300
local WORM_MOVE = 32

local function worms(surface, s, f, r)
  local w = s.en_worms
  local t = game.tick
  local box = { { f.x - r, f.y - r }, { f.x + r, f.y + r } }
  if not (w and w.list) or t - w.tick >= WORM_EVERY or w.si ~= surface.index or w.r ~= r
      or math.max(math.abs(w.x - f.x), math.abs(w.y - f.y)) >= WORM_MOVE then
    local list = surface.find_entities_filtered({ area = box, type = "turret" })
    s.en_worms = { tick = t, n = #list, si = surface.index, x = f.x, y = f.y, r = r, list = list }
    return list, #list
  end
  local live = {}
  for _, e in ipairs(w.list) do
    if e.valid then
      live[#live + 1] = e
    end
  end
  return live, w.n
end

local function collect(surface, f, r)
  local flat, n = {}, 0
  local all, read
  local units, nu = movers.found("en", surface)
  if nu then
    local s = storage.f3d
    if not units then
      units = surface.find_entities_filtered({ area = { { f.x - r, f.y - r }, { f.x + r, f.y + r } }, type = "unit" })
    end
    local w, nw = worms(surface, s, f, r)
    all = units
    for _, e in ipairs(w) do
      all[#all + 1] = e
    end
    read = nu + nw
  else
    all = surface.find_entities_filtered({
      area = { { f.x - r, f.y - r }, { f.x + r, f.y + r } },
      type = { "unit", "turret" },
    })
    read = #all
  end
  -- What was read is counted before the remote view's filter: the count goes into storage (the
  -- learnt cost, rate.read), and the filter's radar coverage is a cache that can differ between peers.
  local found = map.view_only(all)
  for _, e in pairs(found) do
    local unit = e.unit_number
    local t
    if e.type == "turret" then
      t = e.shooting_target
    else
      t = attack_target(e)
      if t and gap(e, t) > range_of(e) + SLACK then
        t = nil
      end
    end
    if unit and t and t.valid and not teams.hides(t, true) and not teams.hides(e, true) then
      local p = t.position
      flat[#flat + 1] = unit
      flat[#flat + 1] = world.fixed(p.x)
      flat[#flat + 1] = world.fixed(p.y)
      n = n + 1
      if n >= MAX_ATTACKERS then
        break
      end
    end
  end
  return flat, read
end

---------------------------------------------------------------------------------------------
-- Worms that rise: Factorio's come up while anything they would attack is within their prepare range, a tank or a wall of
-- turrets as well as a character. The API doesn't say which are up, so it is asked for the nearest enemy (`mst` code 12,
-- machine_state.lua). A search covers a map square's worms at once: none found, none is up; what is found settles every
-- worm it stands close enough to, and only the others are searched for one by one.

local RISE_EVERY = 30
local RISE_REACH = 64      -- tiles from the focus: the client moves worms no further than 40 from it
local RISE_SEARCHES = 40  -- a run: no further square is begun after these, the next run goes on there
local SQUARE = 32
local HALF_DIAGONAL = 22.7

local prepares = {}  -- prototype name -> its prepare range
local function get_prepare(proto) return proto.turret_prepare_range or proto.turret_range end
local function prepare_of(e)
  local r = prepares[e.name]
  if r == nil then
    local ok, v = pcall(get_prepare, e.prototype)
    r = ok and v or range_of(e)
    prepares[e.name] = r
  end
  return r
end

-- The list's worms by square and force: { { x, y (its middle), r (what covers all their ranges), e = {worm}, u = {unit},
-- p = { x, y, range, ... } }, ... }. In storage with the list, as worms don't move.
local function squares_of(w)
  if not w.squares then
    local squares, at = {}, {}
    for _, e in ipairs(w.list) do
      if e.valid and e.unit_number then
        local pos, reach = e.position, prepare_of(e)
        local cx, cy = math.floor(pos.x / SQUARE), math.floor(pos.y / SQUARE)
        local key = e.force.name .. " " .. cx .. " " .. cy
        local q = at[key]
        if not q then
          q = { x = (cx + 0.5) * SQUARE, y = (cy + 0.5) * SQUARE, r = 0, e = {}, u = {}, p = {} }
          at[key] = q
          squares[#squares + 1] = q
        end
        local n = #q.e + 1
        q.e[n], q.u[n] = e, e.unit_number
        q.p[3 * n - 2], q.p[3 * n - 1], q.p[3 * n] = pos.x, pos.y, reach
        q.r = math.max(q.r, reach + HALF_DIAGONAL)
      end
    end
    w.squares = squares
  end
  return w.squares
end

local function nearest(surface, force, x, y, r)
  M.counts.worm_searches = M.counts.worm_searches + 1
  local t = surface.find_nearest_enemy({ position = { x, y }, max_distance = r, force = force })
  return t and t.position
end

local function near_one(found, x, y, r)
  for _, p in ipairs(found) do
    if (p.x - x) ^ 2 + (p.y - y) ^ 2 <= r * r then
      return true
    end
  end
  return false
end

-- One square's worms onto `units` and `up` (machine_state.worms). Returns the searches it took.
local function look_square(surface, q, hidden, units, up)
  local live, found, searches = {}, {}, 0
  for i, e in ipairs(q.e) do
    if e.valid and not (hidden and hidden(e)) then
      live[#live + 1] = i
    end
  end
  local none = false
  if #live > 1 then
    found[1] = nearest(surface, q.e[live[1]].force, q.x, q.y, q.r)
    none, searches = found[1] == nil, 1
  end
  for _, i in ipairs(live) do
    local x, y, r = q.p[3 * i - 2], q.p[3 * i - 1], q.p[3 * i]
    local raised = not none and near_one(found, x, y, r)
    if not none and not raised then
      local p = nearest(surface, q.e[i].force, x, y, r)
      searches = searches + 1
      raised = p ~= nil
      found[#found + 1] = p
    end
    units[#units + 1] = q.u[i]
    up[#up + 1] = raised and 1 or 0
  end
  return searches
end

local function rise(s)
  if not machine_state.hears_worms(s) then
    if s.mst_worms then
      machine_state.stop_worms(s)
    end
    return
  end
  if not rate.due("wr", RISE_EVERY) then
    return
  end
  local surface, f = world.surface(), s.focus
  worms(surface, s, f, f.r)
  local squares = squares_of(s.en_worms)
  -- (As movers.lua's state pass: only what is the same on every peer decides here.)
  local hidden = teams.nest_filter()
  local units, up, searches = {}, {}, 0
  local n, from, stopped = #squares, s.wr_from or 0, nil
  for k = 0, n - 1 do
    local i = (from + k) % n
    local q = squares[i + 1]
    if math.max(math.abs(q.x - f.x), math.abs(q.y - f.y)) <= RISE_REACH + SQUARE / 2 then
      if searches < RISE_SEARCHES then
        searches = searches + look_square(surface, q, hidden, units, up)
      else
        stopped = stopped or i
        for j, e in ipairs(q.e) do
          if e.valid then
            units[#units + 1] = q.u[j]
            up[#up + 1] = -1
          end
        end
      end
    end
  end
  s.wr_from = stopped
  machine_state.worms(s, units, up)
  rate.read("wr", searches + #units * 0.05)
end

function M.tick()
  local s = storage.f3d
  if s.focus.r > 0 then
    rise(s)
  end
  if not rate.due("en", INTERVAL) then
    return
  end
  local f = storage.f3d.focus
  if f.r <= 0 then
    rate.read("en", 0)
    return
  end
  local flat, read = collect(world.surface(), f, f.r)
  rate.read("en", read)
  if #flat > 0 then
    transport.send_now({ t = "en", l = flat })
  end
end

return M
