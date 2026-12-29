-- What weapons fire, near the client's camera: projectiles, flamethrower streams and beams in
-- flight (`pj`, every other tick while there are any), the projectiles that just ended and the
-- explosions the game made, and the fires and clouds on the ground (`gf`, a full list four times
-- a second), with the scorch marks lying there (`gf.m`): the game's own, so a shell that came and went
-- between two looks still leaves its mark. Whoever fired them: the character, turrets, vehicles,
-- biters' acid.
--
-- None of these has a unit_number, so each is known by its register_on_object_destroyed number,
-- which is the same every time the same entity is registered (checked in 2.1.23) and tells us
-- when it is gone. A headless server with no player never creates the explosions marked
-- only_when_visible (the muzzle flash and bullet hits, a rocket's explosion: checked in 2.1.23),
-- so `pj.e` reports where each projectile ended and the client plays its effects itself.
--
-- storage.f3d.shots changes only in on_tick and on_object_destroyed, from what the game has, so
-- it stays the same on every peer. What the remote view sees is known two ways (map.lua view_filter): the loose filter
-- only leaves out of a message; the scorch marks told of are kept in storage, so they go by the exact one.
--
-- Artillery flares (the targeting remote's marks) lie on the ground for a minute: those near go in `gf` with the
-- fires, and the client's force's own on the whole surface in `gf.fl`, for its map. The bridge remembers each one
-- it knows of (storage.f3d_flares, outside the clients' state as they belong to the game), so the surface is never searched.

local transport = require("scripts.transport")
local world = require("scripts.world")
local map = require("scripts.map")
local perf = require("scripts.perf")
local teams = require("scripts.map_teams")
local rate = require("scripts.rate")
local budget = require("scripts.budget")

local M = {}

local SCAN_INTERVAL = 2
-- After QUIET_TICKS with nothing in flight the search runs every QUIET_INTERVAL ticks instead: on a
-- busy base it costs ~1 ms a time (0.5 ms a tick), mostly for nothing. Explosions last longer than
-- that, so the first shot of a fight is seen a few ticks late at most, and then every 2 ticks.
local QUIET_INTERVAL = 6
local EVENT_QUIET_INTERVAL = 60
local QUIET_TICKS = 60
local GROUND_INTERVAL = 15
local EVENT_GROUND_INTERVAL = 60
local MAX_RADIUS = 48
local MAX_FLYING = 400
local MAX_GROUND = 300
local FLYING_TYPES = { "projectile", "artillery-projectile", "stream", "beam", "explosion" }
local GROUND_TYPES = { "fire", "smoke-with-trigger", "artillery-flare" }
local MAX_FLARES = 300
local FLARE_LIFE = 3600 -- artillery-flare's life_time: a place a remote was used longer ago isn't looked at
-- `gf` can get lost and is said again only while there is something to say: its end is said this often.
local FLARE_ENDS = 3
-- Scorch marks lie for 10 minutes and there can be hundreds: only what is new goes, looked for every MARKS_EVERY ticks
-- (MARKS_QUIET while nothing happens; rate.lua `mk`: ticks of their own), and the whole list now and then (a lost message,
-- marks that are gone).
local MARKS_EVERY = 30
local MARKS_QUIET = 60
local MARKS_PER_UNIT = 12   -- marks read for one work unit
local MARKS_WHOLE = 600     -- ticks between two whole lists
local MAX_WHOLE = 300       -- more marks than this near: no whole list; new ones still go, and once more at the next look
local MAX_NEW = 100         -- new ones a message; the rest at the next look
local MAX_MARKS = 1000      -- looked through
-- The client puts a mark down itself as a projectile ends. Where the game made none (on water, on a building) it must
-- hear so: this long after an end, when it takes back what it put down over a second ago.
local HIT_TICKS = 90

-- The scorch marks' prototype names. From the prototypes alone, so every peer has the same.
local mark_names
local function scorch_names()
  if not mark_names then
    mark_names = {}
    for name in pairs(prototypes.get_entity_filtered({ { filter = "type", type = "corpse" } })) do
      if string.find(name, "scorchmark", 1, true) then
        mark_names[#mark_names + 1] = name
      end
    end
    table.sort(mark_names)
  end
  return mark_names
end

local function state()
  local s = storage.f3d
  if not s.shots then
    s.shots = { live = {}, seen = {}, ended = {}, busy_tick = game.tick }
  end
  return s.shots
end

function M.wake()
  if storage.f3d then
    state().busy_tick = game.tick
  end
end

local function area(r)
  local f = storage.f3d.focus
  return { { f.x - r, f.y - r }, { f.x + r, f.y + r } }
end

-- /f3d-perf shots_radius N (8-256, default 48 = as before): the range is N round the focus whatever the focus radius,
-- and the flying and ground caps grow in proportion (a wide shot of a whole base's walls).
local function radius()
  local f = storage.f3d.focus
  if not f then
    return 0
  end
  local n, set = perf.number("shots_radius")
  return set and n or math.min(f.r, MAX_RADIUS)
end

local function scale()
  return math.max(1, perf.number("shots_radius") / MAX_RADIUS)
end

-- Where a beam starts or ends: the entity it is attached to, else its position.
local function beam_end(e, getter)
  local ok, t = pcall(getter)
  if not ok or not t then
    return e.position
  end
  if t.entity and t.entity.valid then
    return t.entity.position
  end
  return t.position or e.position
end

local fixed = world.fixed

-- The records of a flat list (`size` values each, x at `at` and y after it, 1/256 tile) the remote
-- view sees. Only what is sent: what is stored about shots stays the same.
local function only_seen(seen, flat, size, at)
  local out = {}
  for i = 1, #flat, size do
    if seen(flat[i + at - 1] / 256, flat[i + at] / 256) then
      for j = i, i + size - 1 do
        out[#out + 1] = flat[j]
      end
    end
  end
  return out
end

local function scan(sh, r)
  local p, b, x = {}, {}, {}
  local live, seen = {}, {}
  local max_flying = MAX_FLYING * scale()
  local found = world.surface().find_entities_filtered({ area = area(r), type = FLYING_TYPES })
  for _, e in pairs(teams.without(found, teams.veil(nil, r))) do
    local id = script.register_on_object_destroyed(e)
    local t = e.type
    if t == "explosion" then
      seen[id] = true
      if not sh.seen[id] then  -- (one already reported needs no name or place)
        local pos = e.position
        x[#x + 1] = e.name
        x[#x + 1] = fixed(pos.x)
        x[#x + 1] = fixed(pos.y)
      end
    elseif t == "beam" then
      if #b < max_flying * 6 then
        local s0 = beam_end(e, e.get_beam_source)
        local t0 = beam_end(e, e.get_beam_target)
        b[#b + 1] = id
        b[#b + 1] = e.name
        b[#b + 1] = fixed(s0.x)
        b[#b + 1] = fixed(s0.y)
        b[#b + 1] = fixed(t0.x)
        b[#b + 1] = fixed(t0.y)
      end
    elseif #p < max_flying * 4 then
      local pos = e.position
      p[#p + 1] = id
      p[#p + 1] = e.name
      p[#p + 1] = fixed(pos.x)
      p[#p + 1] = fixed(pos.y)
      live[id] = { pos.x, pos.y }
    end
  end
  -- Ones that left the area aren't ending: forget them without a report.
  sh.live = live
  sh.seen = seen
  local ended = sh.ended
  sh.ended = {}
  local any = #p > 0 or #b > 0 or #x > 0 or #ended > 0
  if any or sh.flying then
    local seen = map.view_filter()
    if seen then
      p, b, x, ended = only_seen(seen, p, 4, 3), only_seen(seen, b, 6, 3), only_seen(seen, x, 3, 2), only_seen(seen, ended, 3, 2)
    end
    transport.send_now({ t = "pj", p = p, b = b, x = x, e = ended })
  end
  sh.flying = any or nil
  if any or #found > 0 then
    sh.busy_tick = game.tick
  end
end

-- What to tell of the scorch marks near the focus: {m = [x, y, name number, ...], mn = [name, ...]}, the new ones, or
-- with `ma` = [x, y, r] every one in that square; nil when there is nothing to tell.
-- sh.marks: those the client has been told of, "x,y,name" -> true, or 1 for one told only once while there were too many
-- for whole lists. sh.hit_tick: the first projectile's end not yet answered.
local function marks(sh, r)
  local names = scorch_names()
  budget.spend(1, "marks")
  local f, square = storage.f3d.focus, area(r)
  local n = world.surface().count_entities_filtered({ area = square, name = names })
  local hit = sh.hit_tick and game.tick - sh.hit_tick >= HIT_TICKS
  if n == 0 and hit then
    sh.marks, sh.marks_gone = sh.marks or {}, nil -- there is none: said twice from here on
    sh.hit_tick = nil
  end
  if n == 0 and not sh.marks then
    return nil
  end
  local seen = map.view_filter(true)
  -- (Once there are none any more it is said twice, in case the first is lost.)
  local whole = game.tick - (sh.marks_whole or -MARKS_WHOLE) >= MARKS_WHOLE or n == 0
  if not whole and not seen and not sh.marks_more and n == sh.marks_n and f.x == sh.marks_x and f.y == sh.marks_y then
    return nil
  end
  local found = n > 0 and world.surface().find_entities_filtered({ area = square, name = names, limit = MAX_MARKS }) or {}
  budget.spend(math.ceil(#found / MARKS_PER_UNIT), "marks")
  local full = whole and #found <= MAX_WHOLE
  local twice = n > MAX_WHOLE -- (no whole list will heal a lost message)
  local again = {}
  local known, now, m, mn, number, more = sh.marks or {}, {}, {}, {}, {}, nil
  local shown = 0 -- of `found`, how many no fog hides
  local function tell(x, y, name)
    if not number[name] then
      mn[#mn + 1] = name
      number[name] = #mn
    end
    m[#m + 1] = x
    m[#m + 1] = y
    m[#m + 1] = number[name]
  end
  for _, e in pairs(teams.without(found, teams.veil(nil, r))) do
    local p = e.position
    shown = shown + 1
    if not seen or seen(p.x, p.y) then
      local x, y = fixed(p.x), fixed(p.y)
      local name = e.name
      local key = x .. "," .. y .. "," .. name
      if known[key] and not full then
        now[key] = known[key]
        if twice and known[key] == 1 then
          again[#again + 1] = { x, y, name, key }
        end
      elseif full or #m < MAX_NEW * 3 then
        now[key] = twice and 1 or true
        more = more or twice or nil
        tell(x, y, name)
      else
        more = true
      end
    end
  end
  -- (After the new ones, as many as still fit.)
  for _, a in ipairs(again) do
    if #m < MAX_NEW * 3 then
      now[a[4]] = true
      tell(a[1], a[2], a[3])
    else
      more = true
    end
  end
  sh.marks, sh.marks_more, sh.marks_n, sh.marks_x, sh.marks_y = now, more, n, f.x, f.y
  if whole then
    sh.marks_whole = game.tick
    if full and hit then
      sh.hit_tick = nil
    end
  end
  if n == 0 then
    sh.marks_gone = (sh.marks_gone or 0) + 1
    if sh.marks_gone >= 2 then
      sh.marks, sh.marks_gone, sh.marks_whole = nil, nil, nil -- (the next mark comes with a whole list)
    end
  else
    sh.marks_gone = nil
  end
  if #m == 0 and not full then
    return nil
  end
  -- (What the remote view or a team's fog hides is left out, so then nothing is said to be gone.)
  return { m = m, mn = mn, ma = full and not seen and shown == #found and { fixed(f.x), fixed(f.y), fixed(r) } or nil }
end

-- storage.f3d_flares: { list = { [registration number] = LuaEntity }, looks = { { si, x, y, tick }, ... } or nil,
-- n = how many were ever learnt of }, nil without any.
local function flares()
  storage.f3d_flares = storage.f3d_flares or { list = {}, n = 0 }
  return storage.f3d_flares
end

-- A flare known of: its number, the same as the fires' ones in `gf`.
function M.know_flare(e)
  local fl, id = flares(), script.register_on_object_destroyed(e)
  if not fl.list[id] then
    fl.list[id], fl.n = e, fl.n + 1
  end
  return id
end

-- A player used a capsule in Factorio itself: if it was an artillery remote its flare is looked for there, on the
-- next tick (the event doesn't say which entity was made, nor whether it is there already).
function M.on_capsule(event)
  local item, player = event.item, event.player_index and game.get_player(event.player_index)
  local ok, action = pcall(function() return item and item.capsule_action end)
  if not (ok and action and action.type == "artillery-remote" and player and event.position) then
    return
  end
  local fl, p = flares(), event.position
  local looks = fl.looks or {}
  -- (With no client nothing looks: only what could still lie there is kept.)
  while looks[1] and (#looks >= MAX_FLARES or game.tick - looks[1][4] > FLARE_LIFE) do
    table.remove(looks, 1)
  end
  fl.looks = looks
  looks[#looks + 1] = { player.surface.index, p.x or p[1], p.y or p[2], game.tick }
end

local function look_for_flares(fl)
  local left
  for _, q in ipairs(fl.looks) do
    local surface = game.surfaces[q[1]]
    if q[4] == game.tick then
      left = left or {}
      left[#left + 1] = q
    elseif surface and game.tick - q[4] <= FLARE_LIFE then
      for _, e in pairs(surface.find_entities_filtered({ area = { { q[2] - 2, q[3] - 2 }, { q[2] + 2, q[3] + 2 } }, type = "artillery-flare" })) do
        M.know_flare(e)
      end
    end
  end
  fl.looks = left
end

-- [id, x, y, ...] of the client's force's own flares on the surface it is shown, wherever they are.
local function own_flares()
  local fl, out = storage.f3d_flares, {}
  local si = world.surface().index
  for id, e in pairs(fl and fl.list or {}) do
    if not e.valid then
      fl.list[id] = nil
    elseif #out < MAX_FLARES * 3 and e.surface.index == si and teams.own(e)
        and not teams.unknown_at(e.surface, e.position, true) then
      local p = e.position
      out[#out + 1], out[#out + 2], out[#out + 3] = id, fixed(p.x), fixed(p.y)
    end
  end
  if fl and not fl.looks and next(fl.list) == nil then
    storage.f3d_flares = nil
  end
  return out
end

local function add_ground(l, id, e, ttl)
  local pos, n = e.position, #l
  l[n + 1], l[n + 2], l[n + 3], l[n + 4], l[n + 5] = id, e.name, fixed(pos.x), fixed(pos.y), ttl
end

-- The fires, clouds and flares near the focus, and with them the own force's flares wherever they are and what `told`
-- has to say of the scorch marks (marks()).
local function scan_ground(sh, r, told)
  local l, lying = {}, {}
  local most = MAX_GROUND * scale() * 5
  local burning = false -- a flare lies there for a minute: it alone doesn't keep the searches quick
  local hidden = teams.veil(nil, r)
  local found = world.surface().find_entities_filtered({ area = area(r), type = GROUND_TYPES })
  for _, e in pairs(found) do
    if e.type == "artillery-flare" then
      if teams.own(e) then
        lying[#lying + 1] = e
      end
    else
      burning = true
      if #l < most and not (hidden and hidden(e)) then
        local ttl = -1
        if e.type == "smoke-with-trigger" then
          local ok, v = pcall(function() return e.time_to_live end)
          ttl = ok and v or -1
        end
        add_ground(l, script.register_on_object_destroyed(e), e, ttl)
      end
    end
  end
  local fires = #l > 0
  for _, e in ipairs(lying) do
    local id = M.know_flare(e)
    if #l < most and not teams.unknown_at(e.surface, e.position, true) then
      add_ground(l, id, e, -1)
    end
  end
  local mine = own_flares()
  if #mine > 0 then
    sh.flared = FLARE_ENDS
  end
  if #l > 0 or sh.grounded or sh.flared or told then
    local seen = map.view_filter()
    local msg = { t = "gf", l = seen and only_seen(seen, l, 5, 3) or l }
    if told then
      msg.m, msg.mn, msg.ma = told.m, told.mn, told.ma
    end
    if sh.flared then
      msg.si, msg.fl = world.surface().index, mine
      if #mine == 0 then
        sh.flared = sh.flared > 1 and sh.flared - 1 or nil
      end
    end
    transport.send_now(msg)
  end
  sh.grounded = fires or nil
  if burning then
    sh.busy_tick = game.tick
  end
end

function M.tick()
  local fl = storage.f3d_flares
  if fl and fl.looks then
    look_for_flares(fl)
  end
  local r = radius()
  if r <= 0 then
    return
  end
  local sh = state()
  local gate = perf.gate_waits()
  local quiet = game.tick - (sh.busy_tick or 0) > QUIET_TICKS
  local scan_every = SCAN_INTERVAL
  if quiet then
    scan_every = (gate and not sh.flying) and EVENT_QUIET_INTERVAL or QUIET_INTERVAL
  end
  if game.tick % scan_every == 0 then
    scan(sh, r)
  end
  local calm = gate and quiet and not sh.flying and not sh.grounded
  -- (Marks to tell of go at once, with the whole list of fires a `gf` always has.)
  local told
  if #scorch_names() > 0 and rate.due("mk", calm and MARKS_QUIET or MARKS_EVERY) then
    told = marks(sh, r)
  end
  -- (A flare learnt of since this client's last look goes out at once.)
  local known = fl and fl.n or nil
  if told or game.tick % (calm and EVENT_GROUND_INTERVAL or GROUND_INTERVAL) == 0 or (known and known ~= sh.flares_n) then
    scan_ground(sh, r, told)
  end
  sh.flares_n = known
end

-- A projectile or stream we last saw in flight is gone: it hit or ran out of range there. (Called
-- from control.lua's on_object_destroyed handler, which tracker.lua shares.)
function M.on_object_destroyed(event)
  local s = storage.f3d
  local sh = s and s.shots
  local last = sh and sh.live[event.registration_number]
  if not last then
    return
  end
  sh.live[event.registration_number] = nil
  local e = sh.ended
  e[#e + 1] = event.registration_number
  e[#e + 1] = fixed(last[1])
  e[#e + 1] = fixed(last[2])
  sh.hit_tick = sh.hit_tick or game.tick
end

function M.reset()
  storage.f3d.shots = nil
end

return M
