-- Turrets and vehicle guns near the client's camera: where each one's weapon points, what it is
-- aiming at and how many shots it fired, so the client can turn, raise and fire them as
-- Factorio draws them (`ts`). Also the firing cue `tf` from damage events (exact hit points).

local transport = require("scripts.transport")
local world = require("scripts.world")
local map = require("scripts.map")
local rate = require("scripts.rate")
local perf = require("scripts.perf")
local teams = require("scripts.map_teams")
local shots = require("scripts.shots")

local M = {}

local SWEEP = 6          -- ticks between reports (a gun turret fires every 6)
local REFRESH = 60       -- ticks between looking for the turrets in range
local FULL = 120         -- ticks between reports of every turret, idle ones too
local RECORDS_PER_MESSAGE = 200
local MAX_AMMO_SHOTS_PER_SWEEP = 8
-- Ticks between `tf` cues per turret, by what it fires (see M.on_hit).
local FIRE_INTERVAL = { bullet = 2, laser = 4, flame = 6 }
local LONGEST_FIRE_INTERVAL = 6
-- What a gun that never names a target fires (artillery, a vehicle's rockets and shells): an ammo
-- drop counts as shots (turret_ammo_check) only while one of its force's projectiles flies within
-- this reach of it, so ammo taken out by hand isn't shown as firing. Tiles a tick since the last
-- report (artillery and cannon shells start at 1 tile a tick, rockets slower), plus the muzzle's
-- distance, up to a limit.
local PROJECTILE_TYPES = { "artillery-projectile", "projectile" }
local PROJECTILE_REACH_PER_TICK = 1.2
local PROJECTILE_REACH_BASE = 4
local PROJECTILE_REACH_MAX = 48

-- Entity type -> how to read it: the inventory with its ammo, and where its weapon points.
local KINDS = {
  ["ammo-turret"] = { inv = "turret_ammo", aim = "orientation" },
  ["electric-turret"] = { aim = "orientation", hits = true },
  ["fluid-turret"] = { aim = "orientation", hits = true },
  -- `projectile`: no target to read when it fires by itself (artillery has no shooting_target in
  -- 2.1.x; a spidertron's automatic rockets, a vehicle without a shooting gunner), see PROJECTILE_TYPES.
  ["artillery-turret"] = { inv = "artillery_turret_ammo", aim = "relative_turret_orientation", projectile = true },
  ["artillery-wagon"] = { inv = "artillery_wagon_ammo", aim = "relative_turret_orientation", vehicle = true, projectile = true },
  ["car"] = { inv = "car_ammo", aim = "relative_turret_orientation", vehicle = true, gunner = true, projectile = true },
  ["spider-vehicle"] = { inv = "spider_ammo", aim = "torso_orientation", vehicle = true, gunner = true, projectile = true },
}
local TYPES = {}
for t in pairs(KINDS) do
  TYPES[#TYPES + 1] = t
end
table.sort(TYPES)

local function near_focus(entity)
  local s = storage.f3d
  if not s.client or entity.surface_index ~= s.surface_index then
    return false
  end
  local f, p = s.focus, entity.position
  return math.abs(p.x - f.x) <= f.r and math.abs(p.y - f.y) <= f.r
end

local function index(e, key)
  return e[key]
end

local function read(e, key)
  local ok, v = pcall(index, e, key)
  if ok then
    return v
  end
  return nil
end

-- Rounds in an ammo inventory: whole magazines plus what is left in each one in use. Only its
-- going down matters (a shot), so an inserter's refill in the same sweep can hide one.
local magazines = {}  -- item name -> magazine size (prototype data: the same on every peer)
local function left_of(stack)
  return stack.ammo
end
local function size_of(stack)
  return stack.prototype.magazine_size
end

local function rounds(e, kind)
  if not kind.inv then
    return nil
  end
  local index = defines.inventory[kind.inv]
  local inv = index and e.get_inventory(index)
  if not inv then
    return nil
  end
  local n = 0
  for i = 1, #inv do
    local stack = inv[i]
    if stack.valid_for_read then
      local ok, left = pcall(left_of, stack)
      local name = stack.name
      local size = magazines[name]
      if size == nil then
        local ok2, v = pcall(size_of, stack)
        size = ok2 and v or false
        magazines[name] = size
      end
      if ok and left and size then
        n = n + (stack.count - 1) * size + left
      else
        n = n + stack.count
      end
    end
  end
  return n
end

-- Who fires a vehicle's guns: its driver, or the passenger when there is one and the driver
-- isn't the gunner.
-- Where they shoot, or nil.
local function gunner_aim(e)
  -- 2.1.23 says driver_is_gunner = false for a tank with only a driver, who still fires.
  local driver
  if read(e, "driver_is_gunner") == false then
    local ok, passenger = pcall(function() return e.get_passenger() end)
    driver = ok and passenger or nil
  end
  driver = driver or e.get_driver()
  if driver and driver.valid and read(driver, "object_name") == "LuaPlayer" then
    driver = driver.character
  end
  if not (driver and driver.valid) then
    return nil
  end
  -- A character's shooting_state lasts the tick it is set (combat.lua sets the bridge's own every
  -- tick while the client shoots), so for that one use where the client aims.
  local sh = storage.f3d.shooting
  if sh and driver == storage.f3d.puppet then
    return { x = sh.x, y = sh.y }
  end
  local state = read(driver, "shooting_state")
  if state and state.state ~= defines.shooting.not_shooting then
    return state.position
  end
  return nil
end

local function find(s)
  s.turrets = {}
  local surface = world.surface()
  if not (s.client and surface) then
    return
  end
  local f = s.focus
  local area = { { f.x - f.r, f.y - f.r }, { f.x + f.r, f.y + f.r } }
  for _, e in pairs(surface.find_entities_filtered({ area = area, type = TYPES })) do
    if e.unit_number then
      s.turrets[e.unit_number] = e
    end
  end
  -- M.on_removed only hears of turrets that died: a mined one would keep these for good.
  for unit, at in pairs(s.turret_fire_ticks or {}) do
    if game.tick - at >= LONGEST_FIRE_INTERVAL then
      s.turret_fire_ticks[unit] = nil
    end
  end
  -- Turrets no longer in range are forgotten too (on a walk along a long wall every turret ever
  -- near the focus stayed until the next handshake).
  for unit in pairs(s.turret_last or {}) do
    if not s.turrets[unit] then
      s.turret_last[unit] = nil
    end
  end
  for unit in pairs(s.turret_hits or {}) do
    if not s.turrets[unit] then
      s.turret_hits[unit] = nil
    end
  end
end

-- Whether one of `e`'s force's projectiles flies near it: shot within the `elapsed` ticks since
-- its last report (only looked for when its ammo went down without a target).
local function projectile_near(e, elapsed)
  local reach = math.min(PROJECTILE_REACH_MAX, PROJECTILE_REACH_BASE + PROJECTILE_REACH_PER_TICK * math.max(SWEEP, elapsed))
  local ok, found = pcall(function()
    return e.surface.find_entities_filtered({ position = e.position, radius = reach, type = PROJECTILE_TYPES,
      force = e.force, limit = 1 })
  end)
  return ok and found and #found > 0 or false
end

-- [unit, orientation (thousandths of a turn), shots since the last report, selected gun,
--  target x, target y (1/256 tiles; left out without a target)]
local function record(e, kind, last, hits, fire_ticks, full)
  local unit = e.unit_number
  local o = read(e, kind.aim) or 0
  local o_fixed = math.floor(o * 1000 + 0.5) % 1000
  local target
  if kind.gunner then
    target = gunner_aim(e)
  else
    local t = read(e, "shooting_target")
    target = t and t.valid and t.position or nil
  end
  local ammo_check = perf.on("turret_ammo_check") ~= false
  local fired = 0
  local now = rounds(e, kind)
  local prev = last[unit]
  if now then
    if prev and prev.rounds and now < prev.rounds then
      local delta = prev.rounds - now
      -- A shell fired into the quiet: shots.lua, which then looks only once a second, looks again at once, or a hit
      -- close by would be over (a tank shell's fireball lasts 34 ticks). A shell that hits nothing makes no other event.
      if kind.projectile then
        shots.wake()
      end
      if ammo_check then
        local fired_recently = target ~= nil or prev.had_target == true or hits[unit] == true
          or (fire_ticks and fire_ticks[unit] and game.tick - fire_ticks[unit] <= SWEEP)
        if not fired_recently and kind.projectile then
          fired_recently = projectile_near(e, game.tick - (prev.tick or (game.tick - SWEEP)))
        end
        if fired_recently then
          fired = math.min(delta, MAX_AMMO_SHOTS_PER_SWEEP)
        end
      else
        fired = delta
      end
    end
  elseif kind.hits and hits[unit] then
    fired = 1
  end
  hits[unit] = nil
  last[unit] = { rounds = now, o = o_fixed, had_target = target ~= nil, tick = game.tick }
  if not (full or target or fired > 0 or (prev and prev.o ~= o_fixed)) then
    return nil
  end
  local gun = kind.vehicle and (read(e, "selected_gun_index") or 1) or 0
  local rec = { unit, o_fixed, math.min(fired, 50), gun }
  if target and not teams.unknown_at(e.surface, target, true) then
    rec[5] = world.fixed(target.x)
    rec[6] = world.fixed(target.y)
  end
  return rec
end

function M.tick()
  local s = storage.f3d
  if not s.client then
    return
  end
  if not s.turrets or game.tick % REFRESH == 0 then
    find(s)
  end
  if not rate.due("ts", SWEEP) then
    return
  end
  s.turret_last = s.turret_last or {}
  s.turret_hits = s.turret_hits or {}
  local full = rate.crossed("ts", FULL)
  local list = {}
  -- The remote view leaves out what no radar sees (only what is sent; `record` keeps counting).
  local seen = map.view_filter()
  local hidden = teams.filter(true)
  for unit, e in pairs(s.turrets) do
    if e.valid and near_focus(e) then
      local rec = record(e, KINDS[e.type], s.turret_last, s.turret_hits, s.turret_fire_ticks, full)
      if rec and (seen and not seen(e.position.x, e.position.y) or hidden and hidden(e)) then
        rec = nil
      end
      if rec then
        list[#list + 1] = rec
      end
    else
      s.turrets[unit] = nil
      s.turret_last[unit] = nil
    end
  end
  table.sort(list, function(a, b) return a[1] < b[1] end)
  for first = 1, #list, RECORDS_PER_MESSAGE do
    local slice = {}
    for i = first, math.min(first + RECORDS_PER_MESSAGE - 1, #list) do
      slice[#slice + 1] = list[i]
    end
    transport.send_now({ t = "ts", l = slice })
  end
end

-- A turret's damage event (combat.lua's on_entity_damaged): a firing cue for the client, and a
-- shot for the next report of turrets that have no ammo to count (lasers, tesla, flamethrowers).
function M.on_hit(event)
  local cause = event.cause
  if not (cause and cause.valid) then
    return
  end
  -- The type first: most hits in a fight are an enemy's, which need nothing more here.
  local t = cause.type
  if t ~= "ammo-turret" and t ~= "electric-turret" and t ~= "fluid-turret" then
    return
  end
  if not (cause.unit_number and near_focus(cause)) then
    return
  end
  local kind
  if t == "ammo-turret" then
    kind = "bullet"
  elseif t == "electric-turret" then
    kind = "laser"
  elseif event.source and event.source.valid and event.source.type == "stream" then
    -- Ignore lingering ground fire: only the live stream is the turret firing now.
    kind = "flame"
  end
  if not kind then
    return
  end
  local s = storage.f3d
  local unit = cause.unit_number
  if kind ~= "bullet" then
    s.turret_hits = s.turret_hits or {}
    s.turret_hits[unit] = true
  end
  s.turret_fire_ticks = s.turret_fire_ticks or {}
  local interval = FIRE_INTERVAL[kind]
  if game.tick - (s.turret_fire_ticks[unit] or -interval) >= interval then
    s.turret_fire_ticks[unit] = game.tick
    local target = cause.shooting_target
    if not (target and target.valid) then target = event.entity end
    local p = target.position
    local seen = map.view_filter()
    if seen and not seen(cause.position.x, cause.position.y) or teams.hides(cause, true) or teams.unknown_at(cause.surface, p, true) then
      return
    end
    transport.send_now({ t = "tf", u = unit, x = world.fixed(p.x), y = world.fixed(p.y) })
  end
end

function M.on_removed(unit)
  local s = storage.f3d
  if s.turret_fire_ticks then
    s.turret_fire_ticks[unit] = nil
  end
  if s.turret_last then
    s.turret_last[unit] = nil
  end
  if s.turret_hits then
    s.turret_hits[unit] = nil
  end
end

-- After a handshake, a surface change or when the client leaves.
function M.reset()
  local s = storage.f3d
  s.turrets = nil
  s.turret_last = {}
  s.turret_hits = {}
  s.turret_fire_ticks = nil
end

return M
