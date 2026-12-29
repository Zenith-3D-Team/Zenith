-- Splitters just outside the client's view that a lane inside it runs into (`/f3d-bs splitter_ahead <most>`, 0 = off, the
-- default).
--
-- A splitter past the view is told nothing of (options.splitter_near, splitter_screen): the client goes by its own rules there.
-- Where a belt in the view runs out of it into such a splitter, those rules let too many items through, and the belt in the view
-- runs on with them. Telling all splitters further out made more holes than it closed, and cost more. So only these count as in
-- view, `most` at most, the nearest first: their rows, hints and held inputs go and they are checked once an update.
--
-- Chosen: a splitter up to REACH tiles past the view whose input belt, followed back (straight on, round curves and through
-- undergrounds; not past a splitter, a side-load or a loader), comes from inside the view. Nothing is searched on most ticks: only
-- once the view moved a tile or changed its size, or a belt was loaded or left, and then EVERY ticks apart; and only
-- belts outside the view are followed, from the records already in storage (no game call).
--
-- State: b.sa (storage, per client): sp, the splitters loaded; on, list: those chosen; v, raised by every belt loaded or gone;
-- x, y, near, ver, most, t: what they were chosen for and when. Changed only from belt_sim.lua's tick and load_belt. The order of pairs() decides nothing.
local options = require("scripts.belt_sim_options")

local M = {}
local H, B = nil, nil
local O = options.O

local REACH = 32
local STEPS = 48
local EVERY = 12
M.REACH, M.STEPS, M.EVERY = REACH, STEPS, EVERY

local SPLIT = { ["splitter"] = true, ["lane-splitter"] = true }
local THROUGH = { ["transport-belt"] = true, ["underground-belt"] = true }

function M.init(h, b)
  H, B = h, b
end

-- Whether this splitter outside the view is told of as one inside it.
function M.has(b, unit)
  local a = b.sa
  return a ~= nil and a.on[unit] == true
end

-- (load_belt, drop_belt) A belt loaded, loaded again (turned, its neighbours changed) or gone (`rec` nil).
function M.changed(b, unit, rec)
  local a = b.sa
  if a then
    a.v = a.v + 1
    if rec and SPLIT[rec[14]] then
      a.sp[unit] = true
    end
  end
end

local function dist(r, x, y)
  return math.max(math.abs(r[2] - x), math.abs(r[3] - y))
end

-- The belt whose items run on into `r` along the same lane: the one straight behind it, or the only one of a curve.
local function behind(b, r)
  local ins = r[8]
  local n = ins and #ins or 0
  if n == 0 then
    return nil
  end
  local d = r[25]
  for i = 1, n do
    local q = b.belts[ins[i]]
    if q then
      local dx, dy = q[2] - r[2], q[3] - r[3]
      if (d == 0 and dy > 0 and dx == 0) or (d == 4 and dx < 0 and dy == 0) or (d == 8 and dy < 0 and dx == 0)
          or (d == 12 and dx > 0 and dy == 0) then
        return q
      end
    end
  end
  if n == 1 and r[26] and r[26] ~= "straight" then
    return b.belts[ins[1]]
  end
  return nil
end

-- Whether one of a splitter's inputs comes from inside the view (`near` tiles round x, y).
local function from_view(b, rec, x, y, near)
  local ins = rec[8]
  for i = 1, ins and #ins or 0 do
    local r = b.belts[ins[i]]
    for _ = 1, STEPS do
      if not r or not THROUGH[r[14]] then
        break
      end
      local d = dist(r, x, y)
      if d <= near then
        return true
      elseif d > near + REACH then
        break
      end
      r = behind(b, r)
    end
  end
  return false
end

local function choose(b, a, f, near, most)
  local found = {}
  for u in pairs(a.sp) do
    local rec = b.belts[u]
    if not rec or not SPLIT[rec[14]] then
      a.sp[u] = nil
    else
      local d = dist(rec, f.x, f.y)
      if d > near and d <= near + REACH and from_view(b, rec, f.x, f.y, near) then
        found[#found + 1] = { d, u }
      end
    end
  end
  table.sort(found, function(p, q)
    if p[1] ~= q[1] then
      return p[1] < q[1]
    end
    return p[2] < q[2]
  end)
  local was = a.on
  a.on, a.list = {}, {}
  for i = 1, math.min(most, #found) do
    local u = found[i][2]
    a.on[u], a.list[i] = true, u
  end
  for u in pairs(was) do
    if not a.on[u] then
      -- (One no longer chosen lets its fronts go in this update: belt_sim.lua leave_view.)
      b.lv = nil
    end
  end
  B.counts.sp_ahead_passes = (B.counts.sp_ahead_passes or 0) + 1
  B.counts.sp_ahead = #a.list
end

-- Once an update, after its queue: the choice made again where something changed, and the chosen ones not checked in this
-- update checked now (from rate level 1 on they stand in the far belts' queue). Returns the units.
function M.step(b, p, period)
  local most = math.floor(tonumber(O.splitter_ahead) or 0)
  local f = storage.f3d and storage.f3d.focus
  if most <= 0 or H.fs or not O.splitter_tier or not (f and f.x and f.y) then
    if b.sa then
      b.sa, b.lv = nil, nil
    end
    return 0
  end
  local now = game.tick
  local a = b.sa
  if not a then
    a = { sp = {}, on = {}, list = {}, v = 0, t = now - EVERY }
    for u, rec in pairs(b.belts) do
      if SPLIT[rec[14]] then
        a.sp[u] = true
      end
    end
    b.sa = a
  end
  local near = options.splitter_near()
  local units = 0
  if now - a.t >= EVERY and (a.ver ~= a.v or a.near ~= near or a.most ~= most
      or math.abs(a.x - f.x) >= 1 or math.abs(a.y - f.y) >= 1) then
    a.x, a.y, a.near, a.ver, a.most, a.t = f.x, f.y, near, a.v, most, now
    choose(b, a, f, near, most)
    units = 1
  end
  for i = 1, #a.list do
    local u = a.list[i]
    local rec = b.belts[u]
    if rec and now - (rec[9] or 0) >= period then
      units = units + (H.do_step_watch(b, rec, u, p, period) or 0)
      B.counts.sp_ahead_checks = (B.counts.sp_ahead_checks or 0) + 1
    end
  end
  return units
end

return M
