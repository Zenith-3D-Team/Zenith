-- The other planets (Space Age), what the client needs to draw them:
--   planet   the surface's planet, its properties (gravity, pressure, ...), day length and light,
--            and the heating radius of heat sources (Aquilo), at the handshake and on a surface
--            change
--   seg      Vulcanus' demolishers: each segmented unit's segments in order (2.x keeps them out of
--            the entity list as one LuaSegmentedUnit)
--   lt       Fulgora's lightning strikes near the focus, and whether a lightning rod caught them
--   pg, sp   Gleba: plants' growth; spawners (egg rafts) and how many units they have out (/f3d-perf life_sp)
--   legs     the feet of spider units (pentapods) and spidertrons
--   fz       Aquilo: which machines near the focus are frozen (frozen_cells.lua)
--   rk, cp   rocket launches and cargo pods in flight; pst a platform arriving or leaving
--   terr     Vulcanus' demolisher territories, each as its chunks, so the client draws their red
--            borders; on arrival, once a minute (territories grow as the planet is explored) and
--            when a demolisher dies (its territory is cleared and left out)
-- and the `land` command, which lands the character from a platform the way a player goes down:
-- in a cargo pod.
--
-- Everything sent here is immediate (not in storage) except `planet`; the module-local caches
-- only decide what is sent, never what is stored, so peers can't drift apart.

local registry = require("scripts.registry")
local transport = require("scripts.transport")
local world = require("scripts.world")
local puppet = require("scripts.puppet")
local tracker = require("scripts.tracker")
local platforms = require("scripts.platforms")
local space = require("scripts.space")
local rate = require("scripts.rate")
local perf = require("scripts.perf")
local movers = require("scripts.movers")
local budget = require("scripts.budget")
local event_sounds = require("scripts.event_sounds")
local teams = require("scripts.map_teams")
local conditions = require("scripts.surface_conditions")
local frozen_cells = require("scripts.frozen_cells")

local M = {}

local SEG_INTERVAL = 2
local LIGHTNING_INTERVAL = 3
local LEGS_INTERVAL = 4
local POD_INTERVAL = 10
-- Most surfaces have none of these (no lightning on Nauvis, no spiders in most bases), and each
-- look is an area search around the focus. A stream that found nothing looks again only every
-- IDLE ticks; once it finds something it runs at its own rate for BUSY_FOR ticks. Lightning
-- idles shortest so the first strike of a storm is still seen while it lasts.
local IDLE = { seg = 120, lt = 12, legs = 30, cp = 30 }
-- With f3d-spread-jobs each idle look runs on its own tick of its period, off the 30th ticks
-- where the hand-craftable counts and the machine states landed with them (two area searches of
-- the focus radius, 10-19 ms together on the owner's save).
local IDLE_PHASE = { seg = 17, lt = 5, legs = 11, cp = 21 }
local BUSY_FOR = 1800
local LIFE_INTERVAL = 60
local STRIKE_MEMORY = 120     -- ticks a strike is remembered so it is sent once
local MAX_LIST = 2000
local TERRITORY_INTERVAL = 3600
local TERRITORY_PART = 1500  -- chunks a message carries at most
local TERRITORY_SHARE = 0.25
local TERRITORY_CHUNK_SLICE = 32
local territories_due = false  -- only decides when they are sent, so module-local is fine
local terr_jobs = setmetatable({}, { __mode = "k" })
-- How many segmented units the surface had at the last `seg` look: one fewer (a demolisher killed)
-- sends the territories again at once, so its cleared territory's border goes (I16). Only decides
-- when they are sent.
local seg_count = nil
-- Whether the surface each client is shown has territories, and how long after new ground was explored (s.ground_new, world.lua) they
-- are sent again.
local has_territories = setmetatable({}, { __mode = "k" }) -- client's state -> true
local GROUND_WAIT = 120

local function near(p, f, r)
  return math.abs(p.x - f.x) <= r and math.abs(p.y - f.y) <= r
end

local function area(f, r)
  return { { f.x - r, f.y - r }, { f.x + r, f.y + r } }
end

local function detail_radius()
  return math.min(settings.global["f3d-detail-radius"].value, storage.f3d.focus.r)
end

---------------------------------------------------------------------------------------------
-- The planet

-- [[entity prototype id, heating radius], ...]: what keeps machines from freezing on Aquilo.
-- Derived only from prototypes.
local heaters
local function heating_radii()
  if not heaters then
    heaters = {}
    for name, proto in pairs(prototypes.entity) do
      local ok, r = pcall(function() return proto.heating_radius end)
      if ok and type(r) == "number" and r > 0 then
        heaters[#heaters + 1] = { registry.entity_id(name), r }
      end
    end
  end
  return heaters
end

local function thousandths(v)
  return math.floor((tonumber(v) or 0) * 1000 + 0.5)
end

-- The colour table of a surface's day and night (the data stage's list in zenith-planets): its planet's, or the
-- game's own where the planet has none or there is no planet. nil on a platform and without the list.
-- From prototypes alone, so the same on every peer.
local function color_table(surface)
  if platforms.of_surface(surface) then
    return nil
  end
  local ok, luts, own = pcall(function()
    local list = prototypes.mod_data["zenith-planets"]
    return list.get("luts"), list.get("lut")
  end)
  if not ok then
    return nil
  end
  local name = platforms.planet_of(surface)
  return name and type(luts) == "table" and luts[name] or own
end

-- {name, props, day, always, mb, sol, dusk, evening, morning, dawn, heat, nb, lut, ic}; see PROTOCOL.md.
function M.planet_message(surface)
  local name = platforms.planet_of(surface) or (platforms.of_surface(surface) and "space") or surface.name
  local props = {}
  for prop in pairs(prototypes.surface_property) do
    local ok, v = pcall(function() return surface.get_property(prop) end)
    if ok and type(v) == "number" then
      props[prop] = v
    end
  end
  local msg = { t = "planet", name = name, props = props, heat = heating_radii(), nb = space.blocked(surface),
    lut = color_table(surface), ic = conditions.ignored(surface) and 1 or nil }
  pcall(function()
    msg.day = surface.ticks_per_day
    msg.always = surface.always_day and 1 or 0
    msg.mb = thousandths(surface.min_brightness)
    msg.sol = thousandths(surface.solar_power_multiplier)
    msg.dusk, msg.evening = thousandths(surface.dusk), thousandths(surface.evening)
    msg.morning, msg.dawn = thousandths(surface.morning), thousandths(surface.dawn)
  end)
  return msg
end

function M.send_planet()
  transport.send_reliable(M.planet_message(world.surface()))
end

---------------------------------------------------------------------------------------------
-- Streams near the focus

-- storage.f3d.planets_sent: message type -> true when the last one listed something (so an empty
-- one clears it), or how many more empty ones to send; per client, like everything in storage.f3d.
-- An `fz` lost with the last thaw would leave machines frozen in the client for good: its empty one goes thrice.
local EMPTY_SENDS = { fz = 3 }

local function send_list(t, list)
  local sent_last = storage.f3d.planets_sent or {}
  storage.f3d.planets_sent = sent_last
  if #list > 0 or sent_last[t] then
    transport.send_now({ t = t, l = list })
  end
  if #list > 0 then
    sent_last[t] = true
  elseif sent_last[t] then
    local left = (sent_last[t] == true and (EMPTY_SENDS[t] or 1) or sent_last[t]) - 1
    sent_last[t] = left > 0 and left or false
  end
end

-- Whether stream `t` (running every `interval` ticks while busy) looks this tick. Kept in
-- storage, like everything that decides what this module does, so every peer agrees. `idle`,
-- optional: the ticks between looks while it found nothing, instead of IDLE's.
local function due(t, interval, idle)
  local busy = storage.f3d.planets_busy or {}
  storage.f3d.planets_busy = busy
  local now = game.tick
  if (busy[t] or -1) >= now then
    return now % interval == 0
  end
  local every = idle or IDLE[t]
  local phase = settings.global["f3d-spread-jobs"].value and IDLE_PHASE[t] or 0
  return now % every == phase % every
end

-- lightning_planets (perf.lua): lightning is looked for every IDLE.lt ticks only on the planets whose
-- prototype has it (the data stage's zenith-planets list: Fulgora), elsewhere (another planet, a space
-- platform) only every LIGHTNING_QUIET ticks, for a script's execute_lightning; one found makes it busy
-- as anywhere. On Nauvis the look was a 3.4 ms search of the focus square every 12 ticks for nothing.
-- Without the list (a data stage that failed) every surface is looked at as before.
local LIGHTNING_QUIET = 300
local lightning_on = conditions.lightning_on

local function found(t, n)
  if n > 0 then
    storage.f3d.planets_busy[t] = game.tick + BUSY_FOR
  end
end

-- A demolisher's parts beyond explored ground are drawn where the last one on it is (`flat`: four values a part, `at`:
-- their places). False with none on it.
local function on_explored(surface, flat, at)
  local first, last
  for i = 1, #at do
    if not teams.unknown_at(surface, at[i], true) then
      first, last = first or i, i
    elseif last then
      for j = 2, 4 do
        flat[(i - 1) * 4 + j] = flat[(last - 1) * 4 + j]
      end
    end
  end
  for i = 1, (first or 1) - 1 do
    for j = 2, 4 do
      flat[(i - 1) * 4 + j] = flat[(first - 1) * 4 + j]
    end
  end
  return first ~= nil
end

-- [[unit, prototype id, [segment prototype id, x, y, orientation, ...]], ...] for segmented units
-- with a segment near the focus, head first.
local function segments(surface, f)
  local out = {}
  local ok, units = pcall(function() return surface.get_segmented_units() end)
  local n = ok and units and #units or 0
  if seg_count and n < seg_count then
    territories_due = true
  end
  seg_count = n
  for _, u in pairs(ok and units or {}) do
    local flat, close, at = {}, false, {}
    for _, seg in ipairs(u.segments) do
      local p = seg.position
      if p then
        close = close or near(p, f, f.r)
        at[#at + 1] = p
        flat[#flat + 1] = registry.entity_id(seg.prototype.name)
        flat[#flat + 1] = world.fixed(p.x)
        flat[#flat + 1] = world.fixed(p.y)
        flat[#flat + 1] = thousandths(seg.orientation or 0) % 1000
      end
    end
    if close and on_explored(surface, flat, at) then
      out[#out + 1] = { u.unit_number, registry.entity_id(u.prototype.name), flat }
    end
  end
  return out
end

-- A lightning entity stands where its bolt starts, up in the sky: the prototype's source_offset
-- (0, -25 for Fulgora's) from where it strikes, give or take half its source_variance (30 x 6),
-- and it stays put for its few ticks. 2.1 has no event or field for where the bolt lands, so the
-- ground point is estimated as the entity's position less the offset (within 3 tiles in y and
-- 15 in x). A strike that an attractor pulled in lands on the attractor, so an
-- attractor inside that window is taken to have caught it and is sent as the place it struck.
-- Derived only from prototypes.
local bolt_shapes = {}
local function bolt_shape(name)
  local shape = bolt_shapes[name]
  if not shape then
    local ok, off, var = pcall(function()
      local p = prototypes.entity[name]
      return p.source_offset, p.source_variance
    end)
    off = ok and type(off) == "table" and off or {}
    var = ok and type(var) == "table" and var or {}
    shape = { off[1] or off.x or 0, off[2] or off.y or 0, (var[1] or var.x or 0) / 2 + 0.5, (var[2] or var.y or 0) / 2 + 0.5 }
    bolt_shapes[name] = shape
  end
  return shape
end

-- The bolt's reach above the ground, the most a source can sit from the focus area.
local SKY_MARGIN = 45

-- Each strike is sent once, keyed by its (fixed) source position.
-- storage.f3d.strikes_seen: "x,y" -> tick seen, per client (each client is sent each strike once).
-- Returns the new strikes and how many bolts are in the sky (sent before or not).
local function lightning(surface, f)
  local out = {}
  if not registry.has_type("lightning") then
    return out, 0
  end
  local now = game.tick
  local strikes = storage.f3d.strikes_seen or {}
  storage.f3d.strikes_seen = strikes
  for key, t in pairs(strikes) do
    if now - t > STRIKE_MEMORY then
      strikes[key] = nil
    end
  end
  local attractors = registry.has_type("lightning-attractor")
  local bolts = surface.find_entities_filtered({ area = area(f, f.r + SKY_MARGIN), type = "lightning" })
  for _, e in pairs(bolts) do
    local p = e.position
    local key = world.fixed(p.x) .. "," .. world.fixed(p.y)
    local shape = bolt_shape(e.name)
    local x, y = p.x - shape[1], p.y - shape[2]
    if not strikes[key] and near({ x = x, y = y }, f, f.r) then
      strikes[key] = now
      local caught
      if attractors then
        local best = math.huge
        -- (Another team's rod out of sight is not given away: the bolt goes where it was heading.)
        for _, a in pairs(teams.only(surface.find_entities_filtered({
          area = { { x - shape[3], y - shape[4] }, { x + shape[3], y + shape[4] } }, type = "lightning-attractor",
        }))) do
          local ap = a.position
          local d = (ap.x - x) ^ 2 + (ap.y - y) ^ 2
          if d < best then
            best, caught = d, ap
          end
        end
      end
      if caught then
        x, y = caught.x, caught.y
      end
      if not teams.unknown_at(surface, { x = x, y = y }) then
        out[#out + 1] = { world.fixed(x), world.fixed(y), caught and 1 or 0 }
      end
    end
  end
  return out, #bolts
end

local EMPTY_TTL = 300
local EMPTY_MOVE = 16

local function empty_cached(key, f, radius)
  if not perf.gate_waits() then
    return false
  end
  local empty = storage.f3d.planets_empty
  local entry = empty and empty[key]
  if not entry then
    return false
  end
  return math.abs(f.x - entry.fx) <= EMPTY_MOVE
    and math.abs(f.y - entry.fy) <= EMPTY_MOVE
    and radius <= entry.r
    and game.tick - entry.tick < EMPTY_TTL
end

local function set_empty(key, f, radius, count)
  if not perf.gate_waits() then
    return
  end
  local empty = storage.f3d.planets_empty
  if count == 0 then
    if not empty then
      empty = {}
      storage.f3d.planets_empty = empty
    end
    empty[key] = { tick = game.tick, fx = f.x, fy = f.y, r = radius }
  elseif empty then
    empty[key] = nil
  end
end

-- [unit or 0, x, y, growth (thousandths), ...] for plants near the focus.
local function plants(surface, f, r)
  local flat = {}
  if not registry.has_type("plant") then
    return flat
  end
  if empty_cached("pg", f, r) then
    return flat
  end
  local now = game.tick
  local found = surface.find_entities_filtered({ area = area(f, r), type = "plant", limit = MAX_LIST })
  for _, e in pairs(teams.only(found)) do -- (the exact view: whether there are any goes into storage)
    local ok, grown, ticks = pcall(function() return e.tick_grown, e.prototype.growth_ticks end)
    if ok and grown and ticks and ticks > 0 then
      local p = e.position
      flat[#flat + 1] = e.unit_number or 0
      flat[#flat + 1] = world.fixed(p.x)
      flat[#flat + 1] = world.fixed(p.y)
      flat[#flat + 1] = math.max(0, math.min(1000, thousandths(1 - (grown - now) / ticks)))
    end
  end
  set_empty("pg", f, r, #flat)
  return flat
end

-- [unit, units out, ...] for spawners (biter nests, Gleba's egg rafts) near the focus; none without life_sp.
local function spawners(surface, f)
  local flat = {}
  if not perf.on("life_sp") or not registry.has_type("unit-spawner") then
    return flat
  end
  if empty_cached("sp", f, f.r) then
    return flat
  end
  for _, e in pairs(surface.find_entities_filtered({ area = area(f, f.r), type = "unit-spawner", limit = MAX_LIST })) do
    local ok, units = pcall(function() return e.units end)
    if e.unit_number and not teams.hides(e) then
      flat[#flat + 1] = e.unit_number
      flat[#flat + 1] = ok and #units or 0
    end
  end
  set_empty("sp", f, f.r, #flat)
  return flat
end

-- [[unit, [x, y, ...]], ...]: each leg's foot for spider units (pentapods) and spidertrons.
-- A leg is a spider-leg entity standing where its foot is. get_spider_legs only works on
-- spider-vehicles (spidertrons); a spider unit's legs have no link back to it in the 2.1 API, but
-- the game creates them right after the body, so they carry the next unit numbers (seen in
-- 2.1.23 for every pentapod, whether a spawner or a script made it).
local LEGGED = { "spider-unit", "spider-vehicle" }
local LEG_REACH = 16 -- tiles from the focus area a foot can stand

-- spider-unit prototype name -> how many legs it has. Derived only from prototypes.
local leg_counts = {}
local function leg_count(name)
  local n = leg_counts[name]
  if not n then
    local ok, engine = pcall(function() return prototypes.entity[name].spider_engine end)
    n = ok and type(engine) == "table" and type(engine.legs) == "table" and #engine.legs or 0
    leg_counts[name] = n
  end
  return n
end

local function feet_of(list)
  local feet = {}
  for _, leg in ipairs(list) do
    local p = leg.position
    feet[#feet + 1] = world.fixed(p.x)
    feet[#feet + 1] = world.fixed(p.y)
  end
  return feet
end

-- Returns the list and how many spiders were found (one_search: the movers' search's count, from storage).
local function legs(surface, f)
  local out = {}
  local types = {}
  for _, t in ipairs(LEGGED) do
    if registry.has_type(t) then
      types[#types + 1] = t
    end
  end
  if #types == 0 then
    return out, 0
  end
  local by_number -- unit number -> spider-leg entity, read once if a spider unit is near
  local spiders, n = movers.found("legs", surface)
  if not spiders then
    spiders = surface.find_entities_filtered({ area = area(f, f.r), type = types, limit = MAX_LIST })
  end
  n = n or #spiders
  for _, e in pairs(teams.only(spiders, true)) do
    local n = e.unit_number
    if n and e.type == "spider-vehicle" then
      local ok, list = pcall(function() return e.get_spider_legs() end)
      if ok and list then
        out[#out + 1] = { n, feet_of(list) }
      end
    elseif n then
      if not by_number then
        by_number = {}
        if registry.has_type("spider-leg") then
          for _, leg in pairs(surface.find_entities_filtered({ area = area(f, f.r + LEG_REACH), type = "spider-leg" })) do
            if leg.unit_number then
              by_number[leg.unit_number] = leg
            end
          end
        end
      end
      local list = {}
      for i = 1, leg_count(e.name) do
        list[#list + 1] = by_number[n + i]
        if not list[i] then
          break
        end
      end
      if #list > 0 then
        out[#out + 1] = { n, feet_of(list) }
      end
    end
  end
  return out, n
end

local destination_names
local function destination_name(t)
  if not destination_names then
    destination_names = {}
    for name, value in pairs(defines.cargo_destination) do
      destination_names[value] = name
    end
  end
  return destination_names[t] or ""
end

-- [[unit, state, destination type, destination surface or ""], ...] for cargo pods near the focus, and
-- how many were found (one_search: the movers' search's count, from storage).
local function cargo_pods(surface, f)
  local out = {}
  if not registry.has_type("cargo-pod") then
    return out, 0
  end
  local pods, n = movers.found("cp", surface)
  if not pods then
    pods = surface.find_entities_filtered({ area = area(f, f.r), type = "cargo-pod", limit = MAX_LIST })
  end
  n = n or #pods
  for _, e in pairs(teams.only(pods, true)) do
    local ok, state, dest = pcall(function() return e.cargo_pod_state, e.cargo_pod_destination end)
    if ok and e.unit_number then
      local to = dest and dest.surface
      local row = { e.unit_number, state or "", dest and destination_name(dest.type) or "", to and to.valid and to.name or "" }
      -- Coming down: where it lands, so the client can drop it straight onto that spot.
      if state == "descending" and dest then
        local station = dest.station
        local spot = station and station.valid and station.position or dest.position
        if spot then
          row[5] = world.fixed(spot.x)
          row[6] = world.fixed(spot.y)
        end
      end
      out[#out + 1] = row
    end
  end
  return out, n
end

-- For an agricultural tower's screen: {plants, ready} (plants it owns, how many are grown).
function M.tower_info(e)
  local ok, owned = pcall(function() return e.owned_plants end)
  if not ok then
    return nil
  end
  local ready = 0
  for _, plant in pairs(owned) do
    local ok2, grown = pcall(function() return plant.tick_grown end)
    if ok2 and grown and grown <= game.tick then
      ready = ready + 1
    end
  end
  return { plants = #owned, ready = ready }
end

---------------------------------------------------------------------------------------------
-- Events

local function client()
  return storage.f3d and storage.f3d.client
end

function M.on_rocket_launch_ordered(event)
  movers.wake()
  local silo = event.rocket_silo
  if client() and silo and silo.valid and not teams.hides(silo, true) then
    local p = silo.position
    transport.send_now({ t = "rk", u = silo.unit_number or 0, x = world.fixed(p.x), y = world.fixed(p.y), s = silo.surface.name })
  end
end

function M.on_platform_state(event)
  local p = event.platform
  if client() and p and p.valid and not (p.force and teams.foreign(p.force)) then
    local loc = p.space_location
    transport.send_now({ t = "pst", i = p.index, st = platforms.state_name(p.state), old = platforms.state_name(event.old_state), loc = loc and loc.name or "" })
  end
end

function M.register()
  script.on_event(defines.events.on_rocket_launch_ordered, M.on_rocket_launch_ordered)
  -- (one_search: a pod setting off or arriving is found by the movers' next search at once.)
  for _, name in ipairs({ "on_cargo_pod_started_ascending", "on_cargo_pod_finished_ascending",
      "on_cargo_pod_finished_descending" }) do
    local id = defines.events[name]
    if id then
      script.on_event(id, function() movers.wake() end)
    end
  end
  script.on_event(defines.events.on_space_platform_changed_state, M.on_platform_state)
  -- An agricultural tower's plants appear and go without the usual build and mine events.
  script.on_event(defines.events.on_tower_planted_seed, function(event)
    tracker.added(event.plant)
    event_sounds.tower(event, "pl")
    if storage.f3d and storage.f3d.planets_empty then
      storage.f3d.planets_empty.pg = nil
    end
  end)
  script.on_event(defines.events.on_tower_pre_mined_plant, function(event)
    event_sounds.tower(event, "hv")
    tracker.removed(event.plant)
  end)
  event_sounds.register()
end

---------------------------------------------------------------------------------------------
-- Landing on a planet

-- Where a cargo pod from a platform comes down on `surface`: the force's landing pad there if it
-- has one (a station, as Factorio sends a player to it), else a free spot by the force's spawn.
local function landing(c, surface)
  local pads = surface.find_entities_filtered({ type = "cargo-landing-pad", force = c.force, limit = 1 })
  if pads[1] then
    return { type = defines.cargo_destination.station, station = pads[1] }, pads[1].position
  end
  local spawn = c.force.get_spawn_position(surface)
  local spot = surface.find_non_colliding_position("character", spawn, 32, 0.5) or spawn
  return { type = defines.cargo_destination.surface, surface = surface, position = spot }, spot
end

-- {}: from a platform stopped at a planet, down to its surface in a cargo pod, as a player does
-- from the hub. Seen in 2.1.23: a character inside a hub can't be a pod's passenger (set_passenger
-- does nothing) and can't be teleported on its own surface; a teleport to another surface takes it
-- out. So it hops to the planet and straight back beside the hub within the tick (nothing is drawn
-- in between), gets into a pod the hub makes, and the pod is sent off: it waits about 1.5 s, climbs
-- for 7, changes surface and comes down in 10. If the pod can't take it, the character is moved
-- down directly (platforms.descend), and the message says which happened.
function M.land()
  local c = puppet.get()
  if not c then
    return
  end
  if puppet.pod(c) then
    return puppet.refuse_any("You're already on your way")
  end
  local p = platforms.of_surface(c.surface)
  local loc = p and p.space_location
  if not (p and loc and game.planets[loc.name]) then
    return puppet.refuse_any("Land from a platform that is stopped at a planet")
  end
  local planet = game.planets[loc.name]
  local surface = planet.surface or planet.create_surface()
  local dest, spot = landing(c, surface)
  local ok, err = pcall(function()
    local hub = p.hub
    if puppet.hub(c) then
      assert(c.teleport(spot, surface), "couldn't leave the hub")
      local beside = p.surface.find_non_colliding_position("character", hub.position, 16, 0.5) or hub.position
      assert(c.teleport(beside, p.surface), "couldn't come back beside the hub")
    end
    local pod = hub.create_cargo_pod()
    assert(pod, "the hub made no cargo pod")
    pod.set_passenger(c)
    if pod.get_passenger() ~= c then
      pod.destroy()
      error("the pod didn't take the character")
    end
    pod.cargo_pod_destination = dest
  end)
  if ok then
    storage.f3d.trip = { up = false, si = surface.index, land = { x = spot.x, y = spot.y } }
    puppet.message("Going down to " .. loc.name .. " in a cargo pod")
    return
  end
  local moved, why = platforms.descend(c, loc.name)
  if moved then
    puppet.message("Landed on " .. loc.name .. " directly (a cargo pod ride failed: " .. tostring(err) .. ")")
  else
    puppet.refuse_any(why)
  end
end

---------------------------------------------------------------------------------------------

local step_territories

function M.tick()
  event_sounds.tick()
  local s = storage.f3d
  local f = s.focus
  local t = game.tick
  local surface = world.surface()
  local gate = perf.gate_waits()
  local seg_due
  if gate then
    seg_due = due("seg", SEG_INTERVAL)
  else
    seg_due = rate.due("seg", SEG_INTERVAL)
  end
  if seg_due then
    send_list("seg", segments(surface, f))
    if gate then
      found("seg", seg_count or 0)
    end
  end
  local lt_idle = perf.on("lightning_planets") and not lightning_on(surface) and LIGHTNING_QUIET or nil
  if due("lt", LIGHTNING_INTERVAL, lt_idle) then
    local new, any = lightning(surface, f)
    found("lt", any)
    if #new > 0 then
      transport.send_now({ t = "lt", l = new })
    end
  end
  if due("legs", LEGS_INTERVAL) then
    local list, n = legs(surface, f)
    found("legs", n)
    send_list("legs", list)
  end
  if due("cp", POD_INTERVAL) then
    local list, n = cargo_pods(surface, f)
    found("cp", n)
    send_list("cp", list)
  end
  local spread = perf.on("spread_bursts")
  if not spread and terr_jobs[s] then
    terr_jobs[s] = nil
    territories_due = true
  end
  if s.ground_new and t - s.ground_new >= GROUND_WAIT then
    s.ground_new = nil
    territories_due = territories_due or has_territories[s] == true
  end
  if territories_due or (t % TERRITORY_INTERVAL == 0 and not terr_jobs[s]) then
    territories_due = false
    M.send_territories()
  elseif spread and terr_jobs[s] then
    step_territories(s, surface)
  end
  local cells = s.client and s.client.fzc -- (told of what is frozen cell by cell, on ticks of its own)
  if cells then
    frozen_cells.tick(surface, f)
  end
  if not spread then
    s.planets_life = nil
    if rate.due("life", LIFE_INTERVAL) then
      local r = detail_radius()
      local n = 0
      if r > 0 then
        local pg = plants(surface, f, r)
        n = n + #pg
        send_list("pg", pg)
      end
      local sp, fz = spawners(surface, f), cells and {} or frozen_cells.all(surface, f)
      send_list("sp", sp)
      if not cells then
        send_list("fz", fz)
      end
      rate.read("life", n + #sp + #fz)
    end
  else
    local job = s.planets_life
    if not job and rate.due("life", LIFE_INTERVAL) then
      job = { step = 1, n = 0 }
      s.planets_life = job
    end
    if job then
      if job.step == 1 then
        local r = detail_radius()
        if r > 0 then
          local pg = plants(surface, f, r)
          job.n = job.n + #pg
          send_list("pg", pg)
        end
        job.step = 2
      elseif job.step == 2 then
        local sp = spawners(surface, f)
        job.n = job.n + #sp
        send_list("sp", sp)
        job.step = 3
      else
        local fz = cells and {} or frozen_cells.all(surface, f)
        local total = job.n + #fz
        if not cells then
          send_list("fz", fz)
        end
        rate.read("life", total)
        s.planets_life = nil
      end
    end
  end
end

-- A territory whose demolisher is dead is cleared: Factorio no longer draws its border (I16).
-- One whose units can't be read counts as held.
local function held(territory)
  local ok, units = pcall(function() return territory.get_segmented_units() end)
  return not ok or units == nil or #units > 0
end

local function any_explored(surface, chunks)
  for _, c in pairs(chunks) do
    if not teams.unexplored(surface, c.x, c.y) then
      return true
    end
  end
  return false
end

local function finish_territories(job)
  job.parts[#job.parts + 1] = job.current
  for i, l in ipairs(job.parts) do
    transport.send_now({ t = "terr", part = i, parts = #job.parts, si = job.si, l = l, c = job.cleared })
  end
end

step_territories = function(s, surface)
  local job = terr_jobs[s]
  if not job then
    return
  end
  if not (surface and surface.valid and job.si == surface.index) then
    terr_jobs[s] = nil
    return
  end
  -- Read-only against budget.left() (terr_jobs is module-local, so never mutate storage.f3d.bud).
  local room = math.floor(math.max(0, budget.left("terr", TERRITORY_SHARE)))
  if room <= 0 then
    job.wait = (job.wait or 0) + 1
    if job.wait < 4 then
      return
    end
    room = 1
  end
  job.wait = 0
  local done = 0
  while job.ti <= #job.list and done < room do
    done = done + 1
    if not job.chunks then
      local territory = job.list[job.ti]
      local okc, chunks = pcall(function() return territory.get_chunks() end)
      if okc and chunks and #chunks > 0 and not held(territory) then
        job.cleared = job.cleared + (any_explored(surface, chunks) and 1 or 0)
        job.ti = job.ti + 1
      elseif okc and chunks and #chunks > 0 then
        job.chunks = chunks
        job.ci = 1
        job.flat = {}
      else
        job.ti = job.ti + 1
      end
    else
      local chunks = job.chunks
      local last = math.min(#chunks, job.ci + TERRITORY_CHUNK_SLICE - 1)
      local flat = job.flat
      for ci = job.ci, last do
        local c = chunks[ci]
        if not teams.unexplored(surface, c.x, c.y) then
          flat[#flat + 1] = c.x
          flat[#flat + 1] = c.y
        end
      end
      job.ci = last + 1
      if job.ci > #chunks then
        local n = #flat / 2
        if job.count > 0 and job.count + n > TERRITORY_PART then
          job.parts[#job.parts + 1] = job.current
          job.current, job.count = {}, 0
        end
        if n > 0 then
          job.current[#job.current + 1] = flat
        end
        job.count = job.count + n
        job.chunks, job.ci, job.flat = nil, 1, nil
        job.ti = job.ti + 1
      end
    end
  end
  if job.ti <= #job.list then
    return
  end
  terr_jobs[s] = nil
  finish_territories(job)
end

-- `terr` {part, parts, si, l: [[x1, y1, x2, y2, ...], ...]}: every demolisher territory on the
-- world's surface (`si`) that a demolisher still holds, as its explored chunks (LuaSurface.get_territories,
-- 2.1); `c`: how many cleared ones were left out. Immediate and sent again each minute, so a lost
-- part is made good, at once when a demolisher dies and a little after new ground is explored
-- (GROUND_WAIT); an empty `l` clears them.
function M.send_territories()
  local surface = world.surface()
  if not (surface and surface.valid) then
    return
  end
  local s = storage.f3d
  local ok, territories = pcall(function() return surface.get_territories() end)
  local list = ok and type(territories) == "table" and territories or {}
  if s then
    has_territories[s] = #list > 0 or nil
  end
  if not (s and perf.on("spread_bursts")) then
    if s then
      terr_jobs[s] = nil
    end
    local parts, current, count, cleared = {}, {}, 0, 0
    for _, territory in pairs(list) do
      local okc, chunks = pcall(function() return territory.get_chunks() end)
      if okc and chunks and #chunks > 0 and not held(territory) then
        cleared = cleared + (any_explored(surface, chunks) and 1 or 0)
      elseif okc and chunks and #chunks > 0 then
        local flat = {}
        for _, c in pairs(chunks) do
          if not teams.unexplored(surface, c.x, c.y) then
            flat[#flat + 1] = c.x
            flat[#flat + 1] = c.y
          end
        end
        local n = #flat / 2
        if count > 0 and count + n > TERRITORY_PART then
          parts[#parts + 1] = current
          current, count = {}, 0
        end
        if n > 0 then
          current[#current + 1] = flat
        end
        count = count + n
      end
    end
    parts[#parts + 1] = current
    for i, l in ipairs(parts) do
      transport.send_now({ t = "terr", part = i, parts = #parts, si = surface.index, l = l, c = cleared })
    end
    return
  end
  terr_jobs[s] = {
    si = surface.index,
    list = list,
    ti = 1,
    chunks = nil,
    ci = 1,
    flat = nil,
    parts = {},
    current = {},
    count = 0,
    cleared = 0,
  }
  step_territories(s, surface)
end

-- On a surface change: the new surface's territories with the next tick.
function M.territories_soon()
  territories_due = true
  seg_count = nil
  if storage.f3d then
    terr_jobs[storage.f3d] = nil
    storage.f3d.planets_empty = nil
    if storage.f3d.planets_busy then
      storage.f3d.planets_busy.seg = nil
    end
  end
end

-- After a handshake: the planet again, and every stream sends once even if empty.
function M.send_initial()
  storage.f3d.planets_sent = { seg = true, legs = true, cp = true, pg = true, sp = perf.on("life_sp"), fz = true }
  storage.f3d.planets_life = nil
  storage.f3d.planets_empty = nil
  frozen_cells.reset()
  terr_jobs[storage.f3d] = nil
  M.send_planet()
  territories_due = true  -- next tick: after the handshake's welcome
end

return M
