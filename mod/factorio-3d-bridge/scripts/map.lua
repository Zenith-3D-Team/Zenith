-- The map: a low-resolution chart of an area for a minimap or map view, drawn like Factorio's map
-- (tiles in their map colours, then ore, then trees and rocks, then buildings), and the map's
-- tags. Charts are sent on request, a few chunks per tick, and only for chunks the force has
-- charted, as in the game.
--
-- A player charts the map around themselves; a player-less character doesn't, so while a client
-- is connected the force charts around the bridge's character itself. A headless server with no
-- player connected queues those requests but never carries them out (is_chunk_charted stays false),
-- so the chunks the character has been near are also kept in storage and count as charted.

local transport = require("scripts.transport")
local registry = require("scripts.registry")
local world = require("scripts.world")
local puppet = require("scripts.puppet")
local tracker = require("scripts.tracker")
local budget = require("scripts.budget")
local profile = require("scripts.profile")
local perf = require("scripts.perf")
local rate = require("scripts.rate")
local map_search = require("scripts.map_search")
local map_inval = require("scripts.map_inval")
local teams = require("scripts.map_teams")
local nests = require("scripts.nests")
local platforms = require("scripts.platforms")

local M = {}

-- What was sent, since loading (tests): `same` answers (chart_same) and fg_cache_resume stats.
M.counts = {
  same = 0,
  chart_hits = 0,
  chart_misses = 0,
  ov_hits = 0,
  ov_misses = 0,
  invalidations = 0,
  resumes = 0,
  rechart_skipped = 0,
  rechart_invalidated = 0,
  touched_skipped = 0,
  gui_noop_skipped = 0,
  rp_cells_hits = 0,
  rp_cells_misses = 0,
  chart_trust_hits = 0,
  chart_trust_misses = 0,
}

if perf.OPTIONS.fg_cache_resume == nil then
  perf.OPTIONS.fg_cache_resume = true
  local seen = false
  for i = 1, #perf.ORDER do
    if perf.ORDER[i] == "fg_cache_resume" then
      seen = true
      break
    end
  end
  if not seen then
    perf.ORDER[#perf.ORDER + 1] = "fg_cache_resume"
  end
end

local CHUNK = 32
local MAX_CHUNKS = 1024        -- per request; the nearest to its centre are kept
local CHART_INTERVAL = 120
local CHART_RADIUS = 96        -- tiles the remote view sees round the character (what it charts: chart_reach)
local RESOLUTIONS = { 2, 4, 8, 16, 32 } -- tiles per pixel

-- Factorio's own chart colours (core/prototypes/utility-constants.lua, `chart`) for entities
-- whose prototype has no map colour, drawing layer order (highest layer wins per pixel), and
-- prototype-derived caches (styles, tile_colours).
local STYLE = {
  DEFAULT_FRIENDLY = { 0, 97, 145 },
  DEFAULT_ENEMY = { 255, 26, 26 },
  GHOST = { 145, 97, 145 },
  TREE = { 48, 99, 48 },
  FRIENDLY_BY_TYPE = {
    ["ammo-turret"] = { 202, 167, 24 }, ["electric-turret"] = { 217, 46, 46 },
    ["fluid-turret"] = { 235, 117, 26 }, ["transport-belt"] = { 204, 161, 71 },
    ["splitter"] = { 255, 209, 0 }, ["underground-belt"] = { 112, 92, 0 },
    ["solar-panel"] = { 31, 33, 36 }, ["accumulator"] = { 122, 122, 122 }, ["wall"] = { 204, 217, 204 },
    ["gate"] = { 128, 128, 128 }, ["heat-pipe"] = { 58, 130, 172 }, ["pipe"] = { 69, 130, 165 },
    ["pipe-to-ground"] = { 25, 103, 150 }, ["pump"] = { 109, 154, 181 }, ["storage-tank"] = { 131, 166, 188 },
    ["beacon"] = { 7, 68, 104 }, ["generator"] = { 0, 127, 160 }, ["fusion-generator"] = { 0, 127, 160 },
    ["fusion-reactor"] = { 140, 160, 20 }, ["cargo-bay"] = { 78, 146, 198 },
    ["cargo-landing-pad"] = { 103, 178, 235 }, ["space-platform-hub"] = { 103, 178, 235 },
    ["roboport"] = { 211, 207, 136 },
    ["straight-rail"] = { 140, 140, 140 }, ["half-diagonal-rail"] = { 140, 140, 140 },
    ["curved-rail-a"] = { 140, 140, 140 }, ["curved-rail-b"] = { 140, 140, 140 },
    ["legacy-straight-rail"] = { 140, 140, 140 }, ["legacy-curved-rail"] = { 140, 140, 140 },
    ["elevated-straight-rail"] = { 186, 186, 186 }, ["elevated-half-diagonal-rail"] = { 186, 186, 186 },
    ["elevated-curved-rail-a"] = { 186, 186, 186 }, ["elevated-curved-rail-b"] = { 186, 186, 186 },
    ["rail-ramp"] = { 166, 166, 166 },
  },
  LAYER_ORE = 1,
  LAYER_NATURE = 2,
  LAYER_BUILDING = 3,
  NATURE = { tree = true, ["simple-entity"] = true, cliff = true, fish = true, plant = true },
  styles = {},
  tile_colours = {},
}

local function rgb(color)
  if not color then
    return nil
  end
  local r, g, b = color.r or color[1] or 0, color.g or color[2] or 0, color.b or color[3] or 0
  local scale = (r > 1 or g > 1 or b > 1) and 1 or 255
  return { math.floor(r * scale + 0.5), math.floor(g * scale + 0.5), math.floor(b * scale + 0.5) }
end

-- side: "own" (the character's force), "neutral", "friend" (another team that is one) or "enemy". `e`: an
-- entity, or anything with its name, type and prototype.
local function style(e, side)
  local key = e.name .. "|" .. side
  local s = STYLE.styles[key]
  if s ~= nil then
    return s
  end
  local proto = e.prototype
  local t = e.type
  local colour
  if t == "entity-ghost" then
    colour = STYLE.GHOST
  elseif not map_inval.not_on_map(proto) then
    if side == "own" or side == "friend" then
      colour = rgb(proto.friendly_map_color) or rgb(proto.map_color) or STYLE.FRIENDLY_BY_TYPE[t] or STYLE.DEFAULT_FRIENDLY
    elseif side == "enemy" then
      colour = rgb(proto.enemy_map_color) or rgb(proto.map_color) or STYLE.DEFAULT_ENEMY
    else
      colour = rgb(proto.map_color) or (t == "tree" and STYLE.TREE or nil)
    end
  end
  local layer = t == "resource" and STYLE.LAYER_ORE or (STYLE.NATURE[t] and STYLE.LAYER_NATURE or STYLE.LAYER_BUILDING)
  s = colour and { colour, layer } or false
  STYLE.styles[key] = s
  return s
end

local function tile_colour(name)
  local c = STYLE.tile_colours[name]
  if not c then
    c = rgb(prototypes.tile[name].map_color) or { 0, 0, 0 }
    STYLE.tile_colours[name] = c
  end
  return c
end

-- Keep the legacy player table and separate other forces' headless exploration.
-- A cached chunk must not be confirmed by another force's visit.
-- Kept with the first client, for every client of the force: a team shares its chart, also with who joins later.
local function explored_by(force, create, state)
  local s = state or teams.first_state()
  if force == game.forces.player then
    if create and not s.explored then s.explored = {} end
    return s.explored
  end
  if create then
    s.explored_forces = s.explored_forces or {}
    s.explored_forces[force.name] = s.explored_forces[force.name] or {}
  end
  return s.explored_forces and s.explored_forces[force.name]
end

local function forget_explored(si, cx, cy)
  local function forget(t)
    if cx == nil then
      t[si] = nil
    elseif t[si] and t[si][cx] then
      t[si][cx][cy] = nil
    end
  end
  local s = storage.f3d
  if s.explored then forget(s.explored) end
  if s.explored_forces then
    for _, t in pairs(s.explored_forces) do forget(t) end
  end
  local late = storage.f3d_explore_late
  local on = late and late.c[si]
  if on and cx == nil then
    late.n, late.c[si] = late.n - table_size(on), nil
  elseif on and on[cx .. "," .. cy] then
    late.n, on[cx .. "," .. cy] = late.n - 1, nil
  end
end

-- One explored table's chunks into a force's own.
local function add_explored(old, into)
  local all = explored_by(into, true)
  for si, columns in pairs(old) do
    all[si] = all[si] or {}
    for cx, column in pairs(columns) do
      all[si][cx] = all[si][cx] or {}
      for cy in pairs(column) do
        if not all[si][cx][cy] then
          all[si][cx][cy] = true
          teams.new_ground(into, si, cx, cy)
        end
      end
    end
  end
end

-- (session.lua, on a configuration change) What other clients than the first explored was kept with each in older
-- saves: into the shared tables.
function M.share_explored()
  local first = teams.first_state()
  for _, state in pairs(storage.f3d_extra or {}) do
    if state ~= first then
      if state.explored then
        add_explored(state.explored, game.forces.player)
      end
      for name, old in pairs(state.explored_forces or {}) do
        if game.forces[name] then
          add_explored(old, game.forces[name])
        end
      end
      state.explored, state.explored_forces = nil, nil
    end
  end
end

-- Two forces are one now: what either explored is the one's that stays.
local function merge_explored(event)
  local s, from, into = teams.first_state(), event.source_name, event.destination
  local old = from and s.explored_forces and s.explored_forces[from]
  if not (old and into and into.valid) then
    return
  end
  s.explored_forces[from] = nil
  add_explored(old, into)
end

-- How many chunks round the character are charted: 2 (5 x 5), as Factorio charts round a player, or more when the
-- client asks for it (hello `chr`). With another team always 2: what is charted is in sight for the force (once it has
-- a player connected), so more would tell of the other team's things there.
local function chart_reach()
  local client = storage.f3d.client
  return not teams.on() and client and client.chr or teams.NEAR
end

local function mark_explored(surface, force, cx, cy)
  local explored = explored_by(force, true)
  local seen = explored[surface.index] or {}
  explored[surface.index] = seen
  seen[cx] = seen[cx] or {}
  if not seen[cx][cy] then
    seen[cx][cy] = true
    teams.new_ground(force, surface.index, cx, cy)
  end
end

local function is_explored(state, force, si, cx, cy)
  local explored = explored_by(force, false, state)
  local seen = explored and explored[si]
  return seen ~= nil and seen[cx] ~= nil and seen[cx][cy] == true
end

-- Chunks somebody came near before they were generated count as explored once they are, also when nobody is near any
-- more (a fast vehicle): storage.f3d_explore_late = { n = how many were noted, c = {[surface index] = {["cx,cy"] =
-- {[force name] = true}}} }. Begun afresh past LATE_MOST (at a map's edge some never come).
local LATE_MOST = 4096

local function explore_late(si, force, cx, cy)
  local late = storage.f3d_explore_late
  if not late or late.n >= LATE_MOST then
    late = { n = 0, c = {} }
    storage.f3d_explore_late = late
  end
  local on, k = late.c[si] or {}, cx .. "," .. cy
  late.c[si] = on
  if not on[k] then
    on[k] = {}
    late.n = late.n + 1
  end
  on[k][force.name] = true
end

-- A chunk was generated: explored for whoever was near it before.
local function came_late(surface, cx, cy)
  local late = storage.f3d_explore_late
  local on, k = late and late.c[surface.index], cx .. "," .. cy
  local names = on and on[k]
  if not names then
    return
  end
  on[k], late.n = nil, late.n - 1
  for name in pairs(names) do
    if game.forces[name] then
      mark_explored(surface, game.forces[name], cx, cy)
    end
  end
end

-- The chunks `r` round a place that are generated; the others as soon as they are. True when all are.
local function explore(surface, force, p, r)
  local cx0, cy0 = math.floor(p.x / CHUNK), math.floor(p.y / CHUNK)
  local all = true
  for cx = cx0 - r, cx0 + r do
    for cy = cy0 - r, cy0 + r do
      if surface.is_chunk_generated({ cx, cy }) then
        mark_explored(surface, force, cx, cy)
        world.ground_known(surface.index, cx, cy)
      else
        all = false
        if perf.on("chart_gate") then
          explore_late(surface.index, force, cx, cy)
        end
      end
    end
  end
  return all
end

-- The ground to be explored next, and one chunk round it, is generated ahead. (Factorio does this round a player's own
-- character; chart_gate.) A chunk that was deleted too: to Factorio it is one that isn't generated (LuaSurface.delete_chunk
-- names no exception, and its developers say such a chunk is generated again). What world.lua keeps as deleted (s.gone) is
-- about ground that is only looked at.
local function generate_ahead(surface, p, r)
  local cx0, cy0 = math.floor(p.x / CHUNK), math.floor(p.y / CHUNK)
  for cx = cx0 - r, cx0 + r do
    for cy = cy0 - r, cy0 + r do
      if not surface.is_chunk_generated({ cx, cy }) then
        surface.request_to_generate_chunks(p, r)
        return
      end
    end
  end
end

-- The ground round the character onto the map, every CHART_INTERVAL and as it enters a chunk. Factorio does it itself
-- round a character a player holds, but no further than teams.NEAR.
local function chart_round(c)
  local reach = chart_reach()
  if c.player and reach <= teams.NEAR then
    return
  end
  local p, r = c.position, reach * CHUNK
  if perf.on("chart_gate") then
    generate_ahead(c.surface, p, reach + 1)
  end
  pcall(c.force.chart, c.surface, { { p.x - r, p.y - r }, { p.x + r, p.y + r } })
  if not c.player then
    explore(c.surface, c.force, p, reach)
    teams.look_round(c)
    nests.round(c.surface_index, p, reach)
  end
end

-- Whether somebody has asked for the chunk to be charted (a scenario, `chart_all`, a mod): Factorio does it in the next
-- ticks, but on a server without a player only once one joins. So does freeplay's start of a new world, 200 tiles round
-- the spawn, which takeover.lua asks for in its place; what the bridge asks for round its characters it explores anyway.
-- Generated chunks only, as for what is explored.
local function read_asked(force, surface, chunk)
  return force.is_chunk_requested_for_charting(surface, chunk)
end

local function asked_for(surface, force, cx, cy)
  if not perf.on("chart_gate") then
    return false
  end
  local chunk = { cx, cy }
  local ok, asked = pcall(read_asked, force, surface, chunk)
  return ok and asked and surface.is_chunk_generated(chunk) or false
end

-- Whether the force's chart or the bridge's own list has the chunk.
local function recorded(surface, force, cx, cy)
  if force.is_chunk_charted(surface, { cx, cy }) then
    return true
  end
  -- A force sees all of its own platforms (a headless server never charts them: 2.1.23), as far as
  -- they are generated: an ungenerated chunk's tiles are invalid, which stopped the map (F6).
  local ok, platform = pcall(function() return surface.platform end)
  if ok and platform and platform.valid and platform.force == force then
    return surface.is_chunk_generated({ cx, cy })
  end
  local si, first = surface.index, teams.first_state()
  -- (Its own too: a second client's from an older save.)
  return is_explored(first, force, si, cx, cy) or storage.f3d ~= first and is_explored(storage.f3d, force, si, cx, cy)
end

local function charted(surface, force, cx, cy)
  return recorded(surface, force, cx, cy) or asked_for(surface, force, cx, cy)
end

M.chunk_charted = charted
map_search.charted = charted

-- Whether the force has charted the chunk at a map position (remote building needs it, as in the
-- game).
function M.is_charted(surface, force, position)
  local x = position.x or position[1]
  local y = position.y or position[2]
  return charted(surface, force, math.floor(x / CHUNK), math.floor(y / CHUNK))
end

-- Remote building (ghosts, blueprints, planners away from the character) only on charted ground,
-- as in the game. Says so and returns false otherwise.
function M.check_charted(c, position)
  if M.is_charted(puppet.surface(c), c.force, position) then
    return true
  end
  puppet.refuse_any("You can't build in an uncharted area")
  return false
end

-- Something reaching past where the character asks (a rail's pieces): said and refused on ground not explored yet.
function M.check_known(c, position)
  return not teams.unknown_at(puppet.surface(c), position) or M.check_charted(c, position)
end

-- Factorio's remote view opens what radars cover (and what is near a player's character). A
-- headless server with no player connected reveals nothing: in 2.1.23 is_chunk_visible stays false
-- beside a working radar. So the coverage is worked out here: the ground round the character (as
-- `charted` counts it), and the chunks within a working radar's nearby reveal distance.
---------------------------------------------------------------------------------------------
-- Radars. Looking for every radar on a surface reads every entity there: 67 ms on the owner's
-- save (381,000 entities), and the map's trains, the 3D remote view and its `cov` all need them.
-- So each surface's radars are kept in storage.f3d_radars[surface index] (one list for every
-- client): found once by a scan that walks squares of RADAR_REGION tiles in rings out from the
-- map's centre, a few squares a tick under the work budget, until a whole ring holds nothing; and
-- kept current by tracker.listeners (built and removed radars; M.tick drops removed ones every
-- RADAR_PRUNE_TICKS, never the reads, which a module-local cache times). The scan starts again now and then (RADAR_RESCAN_TICKS) for radars made
-- without an event. The same scan finds the cargo landing pads (reg.pads), which the map view
-- centres on when it switches to a planet (H23), and the vehicles that aren't rolling stock (cars, tanks,
-- spidertrons: reg.vehicles), which the map draws as Factorio's chart does (`mtr` `v`; trains come from the
-- train manager).
local RADAR = {
  SCANNED = { "radar", "cargo-landing-pad", "car", "spider-vehicle" },
  MAP_VEHICLE = { car = true, ["spider-vehicle"] = true },
  REGION = 4 * CHUNK,
  REGION_PRICE = 32,       -- units for one square (16 chunks; ~0.4 ms on a busy base)
  SHARE = 0.3,
  RESCAN_TICKS = 36000,
  PRUNE_TICKS = 600,       -- how often gone radars and pads leave the lists
  reveal_of_proto = {},
}

local function radar_registry(surface)
  storage.f3d_radars = storage.f3d_radars or {}
  local reg = storage.f3d_radars[surface.index]
  if not reg then
    reg = { list = {}, pads = {}, vehicles = {}, ring = 0, i = 0, empty = true, done = false }
    storage.f3d_radars[surface.index] = reg
  elseif not reg.pads or not reg.vehicles then
    -- Kept from before the scan also looked for landing pads or vehicles: scan again.
    reg.pads, reg.vehicles = reg.pads or {}, {}
    reg.done, reg.ring, reg.i, reg.empty = false, 0, 0, true
  end
  return reg
end

-- Square i of ring `ring` (max(|x|, |y|) == ring), in region coordinates.
local function ring_square(ring, i)
  if ring == 0 then
    return 0, 0
  end
  local side = 2 * ring
  local leg, at = math.floor(i / side), i % side
  if leg == 0 then
    return -ring + at, -ring
  elseif leg == 1 then
    return ring, -ring + at
  elseif leg == 2 then
    return ring - at, ring
  end
  return -ring, ring - at
end

-- One slice of the surface's scan: squares while the budget allows.
local function scan_radars(surface)
  local reg = radar_registry(surface)
  if reg.done then
    if game.tick - (reg.done_tick or 0) < RADAR.RESCAN_TICKS then
      return
    end
    reg.done, reg.ring, reg.i, reg.empty = false, 0, 0, true
  end
  while budget.can(RADAR.REGION_PRICE, "radars", RADAR.SHARE) do
    budget.spend(RADAR.REGION_PRICE, "radars")
    local rx, ry = ring_square(reg.ring, reg.i)
    local area = { { rx * RADAR.REGION, ry * RADAR.REGION }, { (rx + 1) * RADAR.REGION, (ry + 1) * RADAR.REGION } }
    if surface.count_entities_filtered({ area = area, limit = 1 }) > 0 then
      reg.empty = false
      for _, r in pairs(surface.find_entities_filtered({ area = area, type = RADAR.SCANNED })) do
        if r.unit_number then
          if r.type == "radar" then
            reg.list[r.unit_number] = r
          elseif RADAR.MAP_VEHICLE[r.type] then
            reg.vehicles[r.unit_number] = r
          else
            reg.pads[r.unit_number] = r
          end
        end
      end
    end
    reg.i = reg.i + 1
    if reg.i >= math.max(1, 8 * reg.ring) then
      if reg.empty and reg.ring > 0 then
        reg.done, reg.done_tick = true, game.tick
        return
      end
      reg.ring, reg.i, reg.empty = reg.ring + 1, 0, true
    end
  end
end

-- Built or removed radars and landing pads (tracker.listeners), on surfaces being kept.
local function radar_touched(entity)
  if not (entity and entity.valid) then
    return
  end
  map_inval.on_radar_touched(entity)
  if not entity.unit_number then
    return
  end
  local reg = storage.f3d_radars and storage.f3d_radars[entity.surface.index]
  if reg and entity.type == "radar" then
    reg.list[entity.unit_number] = entity
  elseif reg and reg.pads and entity.type == "cargo-landing-pad" then
    reg.pads[entity.unit_number] = entity
  elseif reg and reg.vehicles and RADAR.MAP_VEHICLE[entity.type] then
    reg.vehicles[entity.unit_number] = entity
  end
end
tracker.listeners[#tracker.listeners + 1] = radar_touched

-- How many chunks round itself a radar or a cargo landing pad (`radar_range`: 4 in 2.1) keeps revealed, by its
-- prototype and quality: the same on every peer.
local function reveal_of(r)
  local okq, q = pcall(function() return r.quality.name end)
  q = okq and q or "normal"
  local key = r.name .. "/" .. q
  local d = RADAR.reveal_of_proto[key]
  if not d then
    local proto = r.prototype
    local ok, v = pcall(function() return proto.get_max_distance_of_nearby_sector_revealed(q) end)
    if not (ok and v) then
      ok, v = pcall(function() return proto.max_distance_of_nearby_sector_revealed end) -- 2.0
    end
    d = ok and tonumber(v) or (r.type == "radar" and 3 or 0)
    RADAR.reveal_of_proto[key] = d
  end
  return d
end

-- Whether it sees now: a radar while it works, a landing pad always (it needs no power).
function RADAR.sees(r)
  if r.type ~= "radar" then
    return true
  end
  local status = r.status
  return status == defines.entity_status.working or status == defines.entity_status.low_power
end

-- The force's radars and the landing pads that see as they do, as far as they are known (valid ones). Read only: it is
-- called where a module-local cache decides (radar_coverage), so it must not change storage; gone
-- radars are dropped by prune_radars from M.tick.
local function radars_of(surface, force)
  local out = {}
  local reg = storage.f3d_radars and storage.f3d_radars[surface.index]
  for _, r in pairs(reg and reg.list or {}) do
    if r.valid and r.force == force then
      out[#out + 1] = r
    end
  end
  for _, pad in pairs(reg and reg.pads or {}) do
    if pad.valid and pad.force == force and reveal_of(pad) > 0 then
      out[#out + 1] = pad
    end
  end
  return out
end

-- Drops radars and landing pads no longer valid from a surface's lists (from M.tick).
local function prune_radars(reg)
  for unit, r in pairs(reg.list) do
    if not r.valid then
      reg.list[unit] = nil
    end
  end
  for unit, pad in pairs(reg.pads or {}) do
    if not pad.valid then
      reg.pads[unit] = nil
    end
  end
  for unit, v in pairs(reg.vehicles or {}) do
    if not v.valid then
      reg.vehicles[unit] = nil
    end
  end
  for unit in pairs(reg.went or {}) do
    -- (a surface listed by an older bridge and not looked at since has pads but no vehicles)
    if not (reg.vehicles and reg.vehicles[unit] or reg.pads and reg.pads[unit]) then
      reg.went[unit] = nil
    end
  end
end

-- What else explores by itself in Factorio, but not on a server without a player: a spidertron (three chunks round it)
-- and a cargo landing pad (four), by their prototypes. From the lists above, every EXPLORER.EVERY ticks; one that stands
-- still, its ground all there, only every EXPLORER.AGAIN. reg.went: unit number -> { cx, cy, tick }.
local EXPLORER = { EVERY = 60, AGAIN = 600, reach = {} }

local function read_reach(proto)
  return proto.chunk_exploration_radius
end

local function explorer_reach(e)
  if e.type == "cargo-landing-pad" then
    return math.min(reveal_of(e), 14)
  end
  local r = EXPLORER.reach[e.name]
  if not r then
    local ok, v = pcall(read_reach, e.prototype)
    r = ok and math.floor(math.min(tonumber(v) or 0, 14)) or 0
    EXPLORER.reach[e.name] = r
  end
  return r
end

local function explorers_step(force)
  if not perf.on("chart_gate") or game.tick % EXPLORER.EVERY ~= 0 then
    return
  end
  for _, reg in pairs(storage.f3d_radars or {}) do
    for _, list in ipairs({ reg.vehicles or {}, reg.pads or {} }) do
      for unit, e in pairs(list) do
        local r = e.valid and explorer_reach(e) or 0
        if r > 0 and e.force == force then
          local p, surface = e.position, e.surface
          local cx, cy = math.floor(p.x / CHUNK), math.floor(p.y / CHUNK)
          local went = reg.went and reg.went[unit]
          if not (went and went[1] == cx and went[2] == cy and game.tick - went[3] < EXPLORER.AGAIN) then
            generate_ahead(surface, p, r + 1)
            reg.went = reg.went or {}
            reg.went[unit] = explore(surface, force, p, r) and { cx, cy, game.tick } or nil
          end
        end
      end
    end
  end
end

-- Starts (or keeps) the look for a surface's radars, which M.tick then carries on. Only from
-- commands and events: M.covered and radar_coverage only read the lists.
function M.watch_radars(surface)
  if surface and surface.valid then
    radar_registry(surface)
  end
end

-- Whether the surface has been looked through for radars once: until then its list is short or empty, which would
-- read as "no radar sees this" (the map greyed out and its 3D view refused for the first seconds on a planet).
local function radars_known(surface)
  local reg = storage.f3d_radars and storage.f3d_radars[surface.index]
  return reg ~= nil and reg.done_tick ~= nil
end

-- Surfaces whose radars are still being looked for.
function M.radar_queue()
  local n = 0
  for _, reg in pairs(storage.f3d_radars or {}) do
    if not reg.done then
      n = n + 1
    end
  end
  return n
end
budget.register_queue("radars", M.radar_queue)

-- Roboports reveal too (owner's H13; Factorio's own don't): a chunk counts as seen when its centre
-- lies in a roboport's construction area, the larger of its two and where its robots reach, so a
-- network shows whole. Mobile cells (a character's or a spidertron's personal roboport) don't count.
-- Read from the game (a few API calls), so it is the same on every peer.
local function roboport_sees(surface, force, cx, cy)
  local centre = { x = cx * CHUNK + CHUNK / 2, y = cy * CHUNK + CHUNK / 2 }
  local ok, nets = pcall(surface.find_logistic_networks_by_construction_area, centre, force)
  if not (ok and nets) then
    return false
  end
  for _, net in pairs(nets) do
    local okc, inside = pcall(function()
      local cell = net.valid and net.find_cell_closest_to(centre)
      return cell and cell.valid and not cell.mobile and cell.is_in_construction_range(centre)
    end)
    if okc and inside then
      return true
    end
  end
  return false
end

-- roboport_sees for what is only sent (the remote view's filter, the map's trains): kept one to two
-- seconds per chunk (spread, so the chunks round the view aren't all read again in one tick).
local RP_SEEN = {
  ttl = 60,
  map = {},  -- "si,force,cx,cy" -> {seen, until}
  count = 0,
  lookups = 0, -- roboport_sees calls made (the map trains' job prices them)
}

local function roboport_seen(surface, force, cx, cy)
  local key = surface.index .. "," .. force.name .. "," .. cx .. "," .. cy
  local hit = RP_SEEN.map[key]
  if hit and game.tick < hit[2] then
    return hit[1]
  end
  if not hit then
    if RP_SEEN.count >= 8192 then
      RP_SEEN.map, RP_SEEN.count = {}, 0
    end
    RP_SEEN.count = RP_SEEN.count + 1
  end
  RP_SEEN.lookups = RP_SEEN.lookups + 1
  local seen = roboport_sees(surface, force, cx, cy)
  RP_SEEN.map[key] = { seen, game.tick + RP_SEEN.ttl + (cx * 7 + cy * 13) % RP_SEEN.ttl }
  return seen
end

teams.init({ radars_of = radars_of, reveal_of = reveal_of, radar_sees = RADAR.sees, roboport_sees = roboport_sees,
  roboport_seen = roboport_seen, charted = charted, recorded = recorded, explored = mark_explored })

function M.covered(surface, force, position)
  local x = position.x or position[1]
  local y = position.y or position[2]
  local c = puppet.get()
  if c and c.valid and c.surface == surface then
    local dx, dy = c.position.x - x, c.position.y - y
    if dx * dx + dy * dy <= CHART_RADIUS * CHART_RADIUS then
      return true
    end
  end
  -- A force sees all of its own platforms (the remote view from the hub reaches every building).
  local okp, platform = pcall(function() return surface.platform end)
  if okp and platform and platform.valid and platform.force == force then
    return true
  end
  local cx, cy = math.floor(x / CHUNK), math.floor(y / CHUNK)
  local ok, visible = pcall(function() return force.is_chunk_visible(surface, { cx, cy }) end)
  if ok and visible then
    return true
  end
  for _, r in pairs(radars_of(surface, force)) do
    if RADAR.sees(r) then
      local d = reveal_of(r)
      if math.abs(math.floor(r.position.x / CHUNK) - cx) <= d and math.abs(math.floor(r.position.y / CHUNK) - cy) <= d then
        return true
      end
    end
  end
  return roboport_sees(surface, force, cx, cy)
end

-- Whether the client's force has the chunk in view now, for what the planners and the copy tool take: what map_teams.lua
-- says it sees (5 x 5 chunks round every Zenith character of the force, players, radars, landing pads, roboports, its own
-- platforms, friends that share their chart), and what is kept charted round the client's own character, which the 3D view
-- shows without fog. Read from storage and the game in this tick only: the same on every peer. Until M.radars_known a
-- radar may be missing from it.
function M.in_view(surface, cx, cy)
  local c = puppet.get()
  if c and c.valid and c.surface_index == surface.index then
    local p, r = c.position, chart_reach()
    if math.abs(math.floor(p.x / CHUNK) - cx) <= r and math.abs(math.floor(p.y / CHUNK) - cy) <= r then
      return true
    end
  end
  return teams.looks_at(surface, cx, cy)
end

-- What asking M.in_view costs once a tick, units: the state of every radar and landing pad there.
function M.view_price(surface)
  local reg = storage.f3d_radars and storage.f3d_radars[surface.index]
  return reg and math.ceil((table_size(reg.list) + table_size(reg.pads or {})) / 8) or 0
end

M.radars_known = radars_known

local COV_TICKS = 60
local cov_sent = false

local function state()
  local s = storage.f3d
  s.map = s.map or { queue = {}, head = 1, res = 4 }
  return s.map
end

function M.reset()
  cov_sent = false
  storage.f3d.map = nil
  storage.f3d.map_rp = nil
  storage.f3d.map_rp_next = nil
  storage.f3d.lpad_wait = nil
  storage.f3d.msearch = nil
  map_inval.reset()
end

---------------------------------------------------------------------------------------------
-- Map view layers: what Factorio's map view switches show over the chart (electric networks,
-- logistic networks, turret coverage, train stop names, rail signal states, recipe icons, worker
-- robots), sent with each chunk's chart.

local OV = {
  MAX = 400, -- per chunk
  TURRET_TYPES = { ["ammo-turret"] = true, ["electric-turret"] = true, ["fluid-turret"] = true },
  SIGNAL_TYPES = { ["rail-signal"] = true, ["rail-chain-signal"] = true },
  ROBOT_TYPES = { "construction-robot", "logistic-robot" },
  TYPES = {
    "electric-pole", "ammo-turret", "electric-turret", "fluid-turret",
    "roboport", "train-stop", "rail-signal", "rail-chain-signal",
    "assembling-machine", "furnace", "artillery-turret",
  },
  SET = {},
  -- Derived only from prototypes: name -> radius (or {logistic, construction}), false for none.
  radii = {},
  NO_STOP_LIMIT = 4294967295, -- how 2.1 reads a stop without a limit
}
for _, t in ipairs(OV.TYPES) do
  OV.SET[t] = true
end
M.ROBOT_TYPES = OV.ROBOT_TYPES
-- fn(surface, force name, x0, y0, x1, y1) -> the force's robots in that box, or nil when it can't say
-- (movers.lua sets it: the movers its last search found, where the search covered the box).
M.robots_in = nil

local function first_number(proto, getters)
  for _, get in ipairs(getters) do
    local ok, v = pcall(get, proto)
    if ok and type(v) == "number" then
      return v
    end
  end
  return nil
end

local function radius(proto, t)
  local r = OV.radii[proto.name]
  if r ~= nil then
    return r
  end
  if t == "electric-pole" then
    r = first_number(proto, {
      function(p) return p.get_supply_area_distance() end,
      function(p) return p.supply_area_distance end,
    })
  elseif OV.TURRET_TYPES[t] then
    r = first_number(proto, {
      function(p) return p.attack_parameters.range end,
      function(p) return p.turret_range end,
    })
  elseif t == "roboport" then
    local l = first_number(proto, {
      function(p) return p.logistic_radius end,
      function(p) return p.get_logistic_radius() end,
    })
    local c = first_number(proto, {
      function(p) return p.construction_radius end,
      function(p) return p.get_construction_radius() end,
    })
    r = (l or c) and { l or 0, c or 0 } or false
  elseif t == "artillery-turret" then
    -- Aimed by hand (the remote), without the force's range research.
    r = first_number(proto, {
      function(p) return p.attack_parameters.range end,
      function(p)
        for _, gun in pairs(p.guns) do
          return gun.attack_parameters.range
        end
      end,
    })
    r = r and r * (first_number(proto, { function(p) return p.manual_range_modifier end }) or 1)
  end
  OV.radii[proto.name] = r or false
  return OV.radii[proto.name]
end

local function rounded(v)
  return math.floor(v * 100 + 0.5) / 100
end

-- [[kind, x, y (fixed), ...], ...] for the chunk at x0, y0: "e" pole and supply radius, "w" a copper
-- wire from a pole to x2, y2, "t" turret
-- and range, "l" roboport and logistic and construction radius, "s" train stop, name and state (0,
-- 1 disabled, 2 full), "g" rail signal and state (defines.signal_state; a chain signal's
-- defines.chain_signal_state after it), "c" machine and recipe, "b" worker robot, "a" artillery turret and
-- how far the remote can aim it.
-- Adds what stays put to `out`, and the signals, stops and artillery ({entity, x, y}) whose state is read when
-- it is sent to `signals`, for entities whose centre lies in the chunk's rows ya..yb (a chart is read in
-- strips, and an entity across two strips is found in both).
local function overlay(found, own, x0, y0, ya, yb, out, signals)
  local function inside(p)
    return p.x >= x0 and p.x < x0 + CHUNK and p.y >= ya and p.y < yb
  end
  for _, e in pairs(found) do
    if #out + #signals >= OV.MAX then
      break
    end
    if e.force.name == own and inside(e.position) then
      local t = e.type
      local x, y = world.fixed(e.position.x), world.fixed(e.position.y)
      if t == "electric-pole" or OV.TURRET_TYPES[t] then
        local r = radius(e.prototype, t)
        if r then
          out[#out + 1] = { t == "electric-pole" and "e" or "t", x, y, rounded(r) }
        end
        if t == "electric-pole" then
          -- Its copper wires, each once (from the pole with the lower unit number).
          local ok, connector = pcall(e.get_wire_connector, defines.wire_connector_id.pole_copper, false)
          for _, c in pairs(ok and connector and connector.connections or {}) do
            local other = c.target.owner
            if other.unit_number and e.unit_number and other.unit_number > e.unit_number and #out < OV.MAX then
              out[#out + 1] = { "w", x, y, world.fixed(other.position.x), world.fixed(other.position.y) }
            end
          end
        end
      elseif t == "roboport" then
        local r = radius(e.prototype, t)
        if r then
          out[#out + 1] = { "l", x, y, rounded(r[1]), rounded(r[2]) }
        end
      elseif t == "train-stop" or OV.SIGNAL_TYPES[t] or t == "artillery-turret" then
        -- (A stop's name and whether it is disabled or full change without an event, as a signal's state;
        -- an artillery turret's range with the force's research.)
        signals[#signals + 1] = { e, x, y }
      elseif t == "assembling-machine" or t == "furnace" then
        local ok, recipe = pcall(e.get_recipe)
        if ok and recipe then
          out[#out + 1] = { "c", x, y, recipe.name }
        end
      end
    end
  end
end

-- A train stop's map label (Factorio's chart_train_stop_*_text_color): 1 disabled by its circuit
-- condition (red), 2 full, as many trains on the way as its limit (blue), 0 neither (white).
local function stop_state(e)
  local okd, disabled = pcall(function()
    local cb = e.get_control_behavior()
    return cb ~= nil and cb.disabled
  end)
  if okd and disabled then
    return 1
  end
  local okf, full = pcall(function()
    local limit = e.trains_limit
    return limit ~= nil and limit < OV.NO_STOP_LIMIT and e.trains_count >= limit
  end)
  return (okf and full) and 2 or 0
end

-- The row of one of overlay's `signals` as it is now, nil when its entity is gone.
local function live_row(sig)
  local e = sig[1]
  if not e.valid then
    return nil
  end
  if e.type == "train-stop" then
    return { "s", sig[2], sig[3], e.backer_name or "", stop_state(e) }
  elseif e.type == "artillery-turret" then
    local r = radius(e.prototype, e.type)
    return r and { "a", sig[2], sig[3], rounded(r * (1 + e.force.artillery_range_modifier)) } or nil
  end
  local ok, state = pcall(function() return e.signal_state end)
  local row = { "g", sig[2], sig[3], ok and state or 0 }
  if e.type == "rail-chain-signal" then
    -- A chain signal's colour is its chain state (blue while some exits are free).
    local okc, chain = pcall(function() return e.chain_signal_state end)
    row[5] = okc and chain or 0
  end
  return row
end

-- The overlay as sent: what stays put, the signals' states and stops now, and the robots there now.
local function live_overlay(surface, own, x0, y0, fixed_part, signals)
  local out = {}
  for i, row in ipairs(fixed_part) do
    out[i] = row
  end
  for _, sig in ipairs(signals) do
    if #out >= OV.MAX then
      break
    end
    out[#out + 1] = live_row(sig)
  end
  if #out < OV.MAX then
    -- (From the movers' last search where it covers the chunk (M.robots_in, set by movers.lua): a
    -- search of the chunk for every chunk asked for was the other half of a refresh's cost.)
    local robots = M.robots_in and M.robots_in(surface, own, x0, y0, x0 + CHUNK, y0 + CHUNK)
      or surface.find_entities_filtered({
        area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } }, type = OV.ROBOT_TYPES, force = own, limit = OV.MAX - #out,
      })
    for _, e in pairs(robots) do
      if #out >= OV.MAX then
        break
      end
      out[#out + 1] = { "b", world.fixed(e.position.x), world.fixed(e.position.y) }
    end
  end
  return out
end

---------------------------------------------------------------------------------------------
-- Charts

-- A busy chunk's chart costs about 4 ms (13 us an entity in 2.1.23 on a laptop, tools/busy_base.py
-- --big), and the minimap asks for its area again every few seconds, so a chunk's picture is kept
-- and sent again while the chunk looks the same: as many entities in it, nothing built, mined,
-- rotated or destroyed there since (tracker.listeners), and younger than CHART_KEEP_TICKS. What
-- changes without an event is read each time: pollution, signal states, robots. Only what is sent
-- depends on this cache.
local CHART_KEEP_TICKS = 1800
local CHART_CACHE_MAX = 4096
local chart_cache = {} -- "si,cx,cy,res" -> {tick, rv, count, own, pal, px, ov, signals, ...}
local CC = { map = chart_cache, count = 0, order = {}, head = 1, tail = 0 }
local OC = { map = {}, count = 0, order = {}, head = 1, tail = 0 } -- "si,cx,cy" -> {tick, rv, count, own, ov, ov_json_inner, signals}
local hooked_events = {}

local function hook_event(id, fn)
  if not id then
    return
  end
  local cur = script.get_event_handler(id)
  if cur and cur == hooked_events[id] then
    return
  end
  local before = cur
  local function wrapper(event)
    if before then
      before(event)
    end
    fn(event)
  end
  hooked_events[id] = wrapper
  script.on_event(id, wrapper)
end

local function chart_key(si, cx, cy, res)
  return si .. "," .. cx .. "," .. cy .. "," .. res
end

local function ov_key(si, cx, cy)
  return si .. "," .. cx .. "," .. cy
end

local function ensure_ov_json(entry)
  if entry.ov_json_inner == nil then
    entry.ov_json_inner = (entry.ov and #entry.ov > 0) and helpers.table_to_json(entry.ov):sub(2, -2) or ""
  end
  return entry.ov_json_inner
end

local function ensure_hit_json(hit)
  if hit.pal_json == nil then
    hit.pal_json = helpers.table_to_json(hit.pal)
    hit.px_json = helpers.table_to_json(hit.px)
    hit.rc_json = hit.rc and helpers.table_to_json(hit.rc) or nil
  end
  ensure_ov_json(hit)
end

local function put_chart_cache(key, hit, fifo, cx, cy)
  if fifo then
    ensure_hit_json(hit)
    local o34 = map_inval.map034()
    if o34 and cx and cy then
      hit.exp = game.tick + map_inval.keep_ttl(cx, cy)
    end
    local existing = chart_cache[key]
    if existing then
      if o34 and existing.seq then
        CC.order[existing.seq] = nil
      end
    else
      if o34 then
        CC.map = chart_cache
        map_inval.prune_fifo_expired(CC, game.tick)
      end
      while CC.count >= CHART_CACHE_MAX and CC.head <= CC.tail do
        local oldk = CC.order[CC.head]
        CC.order[CC.head] = nil
        CC.head = CC.head + 1
        if oldk and chart_cache[oldk] then
          chart_cache[oldk] = nil
          CC.count = CC.count - 1
        end
      end
      if CC.count >= CHART_CACHE_MAX then
        chart_cache, CC.count = {}, 0
        CC.map = chart_cache
        CC.order, CC.head, CC.tail = {}, 1, 0
      end
      CC.count = CC.count + 1
    end
    if CC.head > CC.tail then
      CC.head, CC.tail = 1, 0
    end
    CC.tail = CC.tail + 1
    if o34 then
      hit.seq = CC.tail
    end
    CC.order[CC.tail] = key
    chart_cache[key] = hit
    return
  end
  if not chart_cache[key] then
    if CC.count >= CHART_CACHE_MAX then
      chart_cache, CC.count = {}, 0
      CC.map = chart_cache
    end
    CC.count = CC.count + 1
  end
  chart_cache[key] = hit
end

local function put_overlay_cache(okey, entry, cx, cy)
  ensure_ov_json(entry)
  local o34 = map_inval.map034()
  if o34 and cx and cy then
    entry.exp = game.tick + map_inval.keep_ttl(cx, cy)
  end
  local existing = OC.map[okey]
  if existing then
    if o34 and existing.seq then
      OC.order[existing.seq] = nil
    end
  else
    if o34 then
      map_inval.prune_fifo_expired(OC, game.tick)
    end
    while OC.count >= CHART_CACHE_MAX and OC.head <= OC.tail do
      local oldk = OC.order[OC.head]
      OC.order[OC.head] = nil
      OC.head = OC.head + 1
      if oldk and OC.map[oldk] then
        OC.map[oldk] = nil
        OC.count = OC.count - 1
      end
    end
    if OC.count >= CHART_CACHE_MAX then
      OC.map, OC.count = {}, 0
      OC.order, OC.head, OC.tail = {}, 1, 0
    end
    OC.count = OC.count + 1
  end
  if OC.head > OC.tail then
    OC.head, OC.tail = 1, 0
  end
  OC.tail = OC.tail + 1
  if o34 then
    entry.seq = OC.tail
  end
  OC.order[OC.tail] = okey
  OC.map[okey] = entry
end

-- Something was built, mined, rotated or destroyed: its chunk's charts are made again.
-- A chunk's entity count as its chart found it, by chart key, in storage.f3d_charts (every client's,
-- like storage.f3d_radars): {tick, count, force name[, done_rv]}. A chart younger than M.chart_trust ticks of a
-- chunk nothing was built, mined, rotated or destroyed in since (tracker.listeners forget it) is
-- trusted and its count not read again: the count was most of what a minimap refresh cost
-- (count_entities_filtered over every chunk asked for, a thousand a request, 1 ms a tick at
-- -62,-26: the perfbridge2 round). From storage, so every peer prices and slices the job alike.
-- (A field for tests: 0 counts every time, as before.)
-- `done_rv`: the chunk's change count when its chart was made, kept only while count and force stay the same.
-- (-1 less it: only its overlay was.) It alone says that a chart is in the module-local caches (chart_cache, OC): what a job costs and what it writes
-- here go by it, never by whether this peer has the chart. A peer that loaded since (a player who joins) reads the
-- chunk again then, for the same price and without a word in storage.
M.chart_trust = 1200

local function prune_storage_charts(charts)
  local now = game.tick
  local keep = 0
  for k, v in pairs(charts) do
    if k ~= "n" and k ~= "_o" and k ~= "_h" and k ~= "_t" then
      if type(v) == "table" and now - (v[1] or 0) < M.chart_trust then
        keep = keep + 1
      else
        charts[k] = nil
      end
    end
  end
  if keep > CHART_CACHE_MAX then
    local entries = {}
    for k, v in pairs(charts) do
      if k ~= "n" and k ~= "_o" and k ~= "_h" and k ~= "_t" and type(v) == "table" then
        entries[#entries + 1] = { k, v[1] or 0 }
      end
    end
    table.sort(entries, function(a, b)
      if a[2] ~= b[2] then
        return a[2] < b[2]
      end
      return a[1] < b[1]
    end)
    local drop = math.floor(#entries / 2)
    for i = 1, drop do
      charts[entries[i][1]] = nil
      keep = keep - 1
    end
  end
  charts.n = keep
end

local function remember_count(key, own, count, done_rv, cx, cy)
  local o34 = map_inval.map034()
  local charts = storage.f3d_charts
  if not charts then
    charts = o34 and { n = 0, _o = {}, _h = 1, _t = 0 } or { n = 0 }
    storage.f3d_charts = charts
  elseif o34 and not charts._o then
    charts._o, charts._h, charts._t = {}, 1, 0
  end
  local existing = charts[key]
  if not o34 then
    if not existing then
      charts.n = (charts.n or 0) + 1
      if charts.n > CHART_CACHE_MAX then
        if perf.on("fg_cache_resume") then
          prune_storage_charts(charts)
          charts.n = (charts.n or 0) + 1
        else
          -- (Emptied rather than pruned: a request's chunks are counted again, once.)
          charts = { n = 1 }
          storage.f3d_charts = charts
        end
      end
    end
    local keep_rv = done_rv or (existing and existing[2] == count and existing[3] == own and existing[4]) or nil
    charts[key] = keep_rv and { game.tick, count, own, keep_rv } or { game.tick, count, own }
    return
  end
  map_inval.put_storage_chart_034(charts, key, existing, own, count, done_rv, cx, cy)
end

local function trusted_count(key, own, si, cx, cy)
  local ttl = map_inval.trust_ttl(cx, cy)
  if ttl <= 0 then
    return nil
  end
  local charts = storage.f3d_charts
  if not charts then
    return nil
  end
  local now = game.tick
  local c = charts[key]
  if c and c[3] == own and now - c[1] < ttl then
    return c[2]
  end
  if perf.on("fg_cache_resume") and si and cx and cy then
    for _, r in ipairs(RESOLUTIONS) do
      local ck = chart_key(si, cx, cy, r)
      local oc = charts[ck]
      if oc and oc[3] == own and now - oc[1] < ttl then
        remember_count(key, own, oc[2], nil, cx, cy)
        charts[key][1] = oc[1]
        if charts[key][5] ~= nil and oc[5] ~= nil then
          charts[key][5] = oc[5]
        end
        return oc[2]
      end
    end
  end
  return nil
end

local function has_trusted_meta(si, cx, cy, res, own)
  local ttl = map_inval.trust_ttl(cx, cy)
  if ttl <= 0 then
    return false
  end
  local charts = storage.f3d_charts
  if not charts then
    return false
  end
  local now = game.tick
  local c = charts[chart_key(si, cx, cy, res)]
  if c and c[3] == own and now - c[1] < ttl then
    return true
  end
  for _, r in ipairs(RESOLUTIONS) do
    local oc = charts[chart_key(si, cx, cy, r)]
    if oc and oc[3] == own and now - oc[1] < ttl then
      return true
    end
  end
  return false
end

local function has_done_meta(si, cx, cy, res, own, cur_rv, has_st)
  local charts = storage.f3d_charts
  local c = charts and charts[chart_key(si, cx, cy, res)]
  return c ~= nil and c[3] == own and c[4] ~= false and c[4] == cur_rv
      and (has_st or game.tick - c[1] < map_inval.keep_ttl(cx, cy))
end

local function has_any_done_meta(si, cx, cy, own, count, cur_rv, has_st)
  local charts = storage.f3d_charts
  if not charts then
    return false
  end
  local ttl = map_inval.keep_ttl(cx, cy)
  local now = game.tick
  for _, r in ipairs(RESOLUTIONS) do
    local c = charts[chart_key(si, cx, cy, r)]
    if c and c[2] == count and c[3] == own and (c[4] == cur_rv or c[4] == -1 - cur_rv) and (has_st or now - c[1] < ttl) then
      return true
    end
  end
  return false
end

local function invalidate_chunk(si, cx, cy)
  local charts = storage.f3d_charts
  local changed = false
  for _, res in ipairs(RESOLUTIONS) do
    local key = chart_key(si, cx, cy, res)
    local cached = chart_cache[key]
    if cached then
      if cached.seq then
        CC.order[cached.seq] = nil
      end
      chart_cache[key] = nil
      CC.count = math.max(0, CC.count - 1)
      changed = true
    end
    local old = charts and charts[key]
    if old then
      if old[6] and charts._o then
        charts._o[old[6]] = nil
      end
      charts[key] = nil
      if charts.n and charts.n > 0 then
        charts.n = charts.n - 1
      end
      changed = true
    end
  end
  local okey = ov_key(si, cx, cy)
  local oentry = OC.map[okey]
  if oentry then
    if oentry.seq then
      OC.order[oentry.seq] = nil
    end
    OC.map[okey] = nil
    OC.count = math.max(0, OC.count - 1)
    changed = true
  end
  local m = storage.f3d and storage.f3d.map
  if m and m.job and m.job.cx == cx and m.job.cy == cy then
    local ms = m.si or (world.surface() and world.surface().index)
    if ms == si then
      m.job.dirty = true
      changed = true
    end
  end
  if changed then
    M.counts.invalidations = M.counts.invalidations + 1
    map_inval.note_count("map_inval")
  end
end

map_inval.init({
  map = M,
  chunk = CHUNK,
  chart_keep_ticks = CHART_KEEP_TICKS,
  chart_cache_max = CHART_CACHE_MAX,
  overlay_set = OV.SET,
  map_vehicle = RADAR.MAP_VEHICLE,
  invalidate_chunk = invalidate_chunk,
})

local function invalidate_surface(si)
  local prefix = si .. ","
  local plen = #prefix
  for k, v in pairs(chart_cache) do
    if k:sub(1, plen) == prefix then
      if v and v.seq then
        CC.order[v.seq] = nil
      end
      chart_cache[k] = nil
      CC.count = math.max(0, CC.count - 1)
    end
  end
  for k, v in pairs(OC.map) do
    if k:sub(1, plen) == prefix then
      if v and v.seq then
        OC.order[v.seq] = nil
      end
      OC.map[k] = nil
      OC.count = math.max(0, OC.count - 1)
    end
  end
  local charts = storage.f3d_charts
  if charts then
    for k, v in pairs(charts) do
      if k ~= "n" and k ~= "_o" and k ~= "_h" and k ~= "_t" and k:sub(1, plen) == prefix then
        if type(v) == "table" and v[6] and charts._o then
          charts._o[v[6]] = nil
        end
        charts[k] = nil
        if charts.n and charts.n > 0 then
          charts.n = charts.n - 1
        end
      end
    end
  end
  map_inval.clear_rp_cell_cache(si)
end

local function chunk_touched(entity)
  if not (entity and entity.valid) then
    return
  end
  local o34 = map_inval.map034()
  if o34 and map_inval.touched_skip_entity(entity) then
    M.counts.touched_skipped = M.counts.touched_skipped + 1
    map_inval.note_count("map_touched_skipped")
    return
  end
  local si = entity.surface.index
  if not perf.on("fg_cache_resume") then
    local p = entity.position
    local cx, cy = math.floor(p.x / CHUNK), math.floor(p.y / CHUNK)
    local charts = storage.f3d_charts
    for _, res in ipairs(RESOLUTIONS) do
      local key = chart_key(si, cx, cy, res)
      local cached = chart_cache[key]
      if cached then
        if cached.seq then
          CC.order[cached.seq] = nil
        end
        chart_cache[key] = nil
        CC.count = CC.count - 1
      end
      local old = charts and charts[key]
      if old then
        if old[6] and charts._o then
          charts._o[old[6]] = nil
        end
        charts[key] = nil
        if charts.n and charts.n > 0 then
          charts.n = charts.n - 1
        end
      end
    end
    return
  end
  local p = entity.position
  local x1, y1, x2, y2 = p.x, p.y, p.x, p.y
  local okb, box
  if o34 then
    okb, box = pcall(map_inval.read_bounding_box, entity)
  else
    okb, box = pcall(function() return entity.bounding_box end)
  end
  if okb and box and box.left_top and box.right_bottom then
    x1 = math.min(x1, tonumber(box.left_top.x or box.left_top[1]) or x1)
    y1 = math.min(y1, tonumber(box.left_top.y or box.left_top[2]) or y1)
    x2 = math.max(x2, tonumber(box.right_bottom.x or box.right_bottom[1]) or x2)
    y2 = math.max(y2, tonumber(box.right_bottom.y or box.right_bottom[2]) or y2)
  end
  local cx1, cy1 = math.floor(x1 / CHUNK), math.floor(y1 / CHUNK)
  local cx2 = math.max(cx1, math.floor((x2 - 0.001) / CHUNK))
  local cy2 = math.max(cy1, math.floor((y2 - 0.001) / CHUNK))
  for cy = cy1, cy2 do
    for cx = cx1, cx2 do
      invalidate_chunk(si, cx, cy)
    end
  end
  if entity.type == "electric-pole" then
    local okc, connector = pcall(entity.get_wire_connector, defines.wire_connector_id.pole_copper, false)
    if okc and connector then
      for _, conn in pairs(connector.connections or {}) do
        local other = conn.target and conn.target.owner
        if other and other.valid and other.surface.index == si then
          local op = other.position
          local ocx, ocy = math.floor(op.x / CHUNK), math.floor(op.y / CHUNK)
          if ocx < cx1 or ocx > cx2 or ocy < cy1 or ocy > cy2 then
            invalidate_chunk(si, ocx, ocy)
          end
        end
      end
    end
  end
end
tracker.listeners[#tracker.listeners + 1] = chunk_touched
tracker.listeners[#tracker.listeners + 1] = teams.touched

-- {t = "chart", cx, cy, n, pal, px}: n x n pixels (32 / res), row by row from the north-west,
-- each an index into pal ([[r, g, b], ...], 0-based). n = 0 for a chunk not charted yet.
--
-- A chunk is charted as a job in slices under the work budget (budget.lua), so a busy chunk (a
-- thousand entities and more) never makes one slow tick: first how many entities it has and its
-- tiles, then its entities in strips of rows (1, 2, 4 or 8 strips, so each holds about half a
-- budget's worth), then the message. The job's place (storage.f3d.map.job) and its price come from
-- the game only (counts), so it moves the same way on every peer; the pixels being built are
-- module-local (`scratches`, one per client), as they only decide what is sent. A cached chart (chart_cache) is still
-- walked through slice by slice and priced the same, it just reads nothing.
local MAP_SLICE = {
  SHARE = 0.6,
  SHARE_WALK = 0.3,
  CHARTS_PER_TICK = 2,
  CHARTS_WALK = 1,
  WALK_HOLD_TICKS = 30,
}
local scratches = {}  -- client port -> {id, cached, pal, index, px, layers, ov, signals}

local function strips_for(count)
  local per = budget.slice(50)
  local strips = 1
  while strips < 8 and count > per * strips do
    strips = strips * 2
  end
  return strips
end

-- What the job's next slice costs, in units.
local function job_price(job, res, si, own)
  local fg = perf.on("fg_cache_resume")
  if job.step < 0 then
    if fg and si and own and has_trusted_meta(si, job.cx, job.cy, res, own) then
      return 1
    end
    return 2
  elseif job.same then
    if fg and job.cached then
      return 1
    end
    return 4
  elseif fg and job.cached then
    return 1
  elseif job.step == 0 then
    local n = CHUNK / res
    return 1 + math.ceil(n * n / budget.TILES_PER_UNIT)
  end
  return 2 + math.ceil(job.count / job.strips)
end

local function colour_index(sc, c)
  local ckey = c[1] * 65536 + c[2] * 256 + c[3]
  local i = sc.index[ckey]
  if not i then
    sc.pal[#sc.pal + 1] = c
    i = #sc.pal - 1
    sc.index[ckey] = i
  end
  return i
end

-- chart_same (perf.lua): each chart carries a stamp (`st`) of what its picture was made from: the chunk's
-- change count (world.rev: every build, mine, rotation, death and tile change there) and its entity count,
-- decoupled from zoom resolution so zooming out never invalidates sharper cached tiles. A client that holds
-- pictures names their stamps in its request (`map` h), and a chunk whose stamp is still the same is answered
-- with `same` (the live parts only: pollution, signals, robots) instead of the picture again; the cache keeps a
-- picture until something touched the chunk or its count changed, not CHART_KEEP_TICKS, so the job finds it
-- and reads nothing.
local RES_CELL = 8

local function stamp_of(si, cx, cy, count, _res)
  local rv = world.rev(si, cx .. "," .. cy)
  if rv >= 1073741824 or count >= 1048576 then
    return nil -- (past what a double holds exactly)
  end
  return rv * 1048576 + count
end

local function add_resource_cell(res_cells, e)
  local p = e.position
  local okp, proto = pcall(function() return e.prototype end)
  if not (okp and proto) then
    return
  end
  local cx8 = math.floor(p.x / RES_CELL)
  local cy8 = math.floor(p.y / RES_CELL)
  local name = e.name
  local k = name .. ":" .. cx8 .. ":" .. cy8
  local cell = res_cells[k]
  if not cell then
    local okr, sr = pcall(function() return proto.resource_patch_search_radius end)
    local r = math.max(1, math.floor((okr and tonumber(sr)) or 3))
    local oki, inf = pcall(function() return proto.infinite_resource end)
    local okn, norm = pcall(function() return proto.normal_resource_amount end)
    local nval = (okn and tonumber(norm)) or 1
    if nval <= 0 then
      nval = 1
    end
    cell = {
      n = name, x = cx8, y = cy8, a = 0, c = 0, r = r,
      sx = 0, sy = 0, inf = (oki and inf) and true or false, norm = nval, ysum = 0,
    }
    res_cells[k] = cell
  end
  local oka, amt = pcall(function() return e.amount end)
  local amount = (oka and tonumber(amt)) or 0
  cell.a = cell.a + amount
  cell.c = cell.c + 1
  cell.sx = cell.sx + p.x
  cell.sy = cell.sy + p.y
  if cell.inf then
    cell.ysum = cell.ysum + amount / cell.norm * 100
  end
end

local function pack_resources(res_cells)
  if not res_cells then
    return nil
  end
  local out = {}
  for _, cell in pairs(res_cells) do
    local row = {
      cell.n, cell.x, cell.y, math.floor(cell.a + 0.5), cell.c, cell.r,
      world.fixed(cell.sx / cell.c), world.fixed(cell.sy / cell.c),
    }
    if cell.inf then
      row[9] = math.floor(cell.ysum + 0.5)
    end
    out[#out + 1] = row
  end
  if #out == 0 then
    return nil
  end
  table.sort(out, function(a, b)
    if a[1] ~= b[1] then return a[1] < b[1] end
    if a[2] ~= b[2] then return a[2] < b[2] end
    return a[3] < b[3]
  end)
  return out
end

local function live_parts(msg, surface, own, cx, cy, hit)
  local x0, y0 = cx * CHUNK, cy * CHUNK
  -- The chunk's pollution, for the map view's pollution layer (owner's C12).
  local okp, pollution = pcall(surface.get_pollution, { x0 + 16, y0 + 16 })
  if okp and pollution and pollution >= 0.5 then
    msg.pol = math.floor(pollution + 0.5)
  end
  local ov = live_overlay(surface, own, x0, y0, hit.ov, hit.signals)
  if #ov > 0 then
    msg.ov = ov
  end
end

local function live_parts_text(surface, own, cx, cy, fixed_count, ov_json_inner, signals)
  local x0, y0 = cx * CHUNK, cy * CHUNK
  local okp, pollution = pcall(surface.get_pollution, { x0 + 16, y0 + 16 })
  local pol_str = (okp and pollution and pollution >= 0.5) and (',"pol":' .. math.floor(pollution + 0.5)) or ""
  local live_rows = {}
  for _, sig in ipairs(signals) do
    if fixed_count + #live_rows >= OV.MAX then
      break
    end
    live_rows[#live_rows + 1] = live_row(sig)
  end
  if fixed_count + #live_rows < OV.MAX then
    local robots = M.robots_in and M.robots_in(surface, own, x0, y0, x0 + CHUNK, y0 + CHUNK)
      or surface.find_entities_filtered({
        area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } }, type = OV.ROBOT_TYPES, force = own,
        limit = OV.MAX - (fixed_count + #live_rows),
      })
    for _, e in pairs(robots) do
      if fixed_count + #live_rows >= OV.MAX then
        break
      end
      live_rows[#live_rows + 1] = { "b", world.fixed(e.position.x), world.fixed(e.position.y) }
    end
  end
  local ov_str = ""
  if #live_rows == 0 then
    if ov_json_inner and ov_json_inner ~= "" then
      ov_str = ',"ov":[' .. ov_json_inner .. ']'
    end
  else
    local live_inner = helpers.table_to_json(live_rows):sub(2, -2)
    if ov_json_inner and ov_json_inner ~= "" then
      ov_str = ',"ov":[' .. ov_json_inner .. ',' .. live_inner .. ']'
    else
      ov_str = ',"ov":[' .. live_inner .. ']'
    end
  end
  return pol_str, ov_str
end

local function send_chart_fast(surface, own, cx, cy, n, hit, st)
  ensure_hit_json(hit)
  local pol_str, ov_str = live_parts_text(surface, own, cx, cy, #hit.ov, hit.ov_json_inner, hit.signals)
  local fields = ',"cx":' .. cx .. ',"cy":' .. cy .. ',"n":' .. n
    .. ',"pal":' .. hit.pal_json .. ',"px":' .. hit.px_json .. ',"si":' .. surface.index
    .. (st and (',"st":' .. st) or "")
    .. (hit.rc_json and (',"rc":' .. hit.rc_json) or "")
    .. pol_str .. ov_str
  transport.send_text("chart", fields)
end

local function send_same_fast(surface, own, cx, cy, st, ov_part, ov_json_inner, sig_part)
  local pol_str, ov_str = live_parts_text(surface, own, cx, cy, #ov_part, ov_json_inner, sig_part)
  local fields = ',"cx":' .. cx .. ',"cy":' .. cy .. ',"si":' .. surface.index .. ',"same":' .. st .. pol_str .. ov_str
  transport.send_text("chart", fields)
end

local function send_chart(surface, own, cx, cy, n, hit, st)
  local msg = { t = "chart", cx = cx, cy = cy, n = n, pal = hit.pal, px = hit.px, si = surface.index, st = st }
  if hit.rc then
    msg.rc = hit.rc
  end
  live_parts(msg, surface, own, cx, cy, hit)
  transport.send_now(msg)
end

local function init_chart_scratch(id, surface, x0, y0, n, res)
  local sc = { id = id, pal = {}, index = {}, px = {}, layers = {}, ov = {}, signals = {}, res_cells = {} }
  local half = math.floor(res / 2)
  for py = 0, n - 1 do
    for pxx = 0, n - 1 do
      local tile = surface.get_tile(x0 + pxx * res + half, y0 + py * res + half)
      sc.px[py * n + pxx + 1] = colour_index(sc, tile_colour(tile.name))
      sc.layers[py * n + pxx + 1] = 0
    end
  end
  return sc
end

-- Paints what stands in `box` with style `st`, over what is under its layer.
local function paint(sc, st, x0, y0, n, res, box)
  local i1 = math.max(0, math.floor((box.left_top.x - x0) / res))
  local i2 = math.min(n - 1, math.floor((box.right_bottom.x - x0 - 0.001) / res))
  local j1 = math.max(0, math.floor((box.left_top.y - y0) / res))
  local j2 = math.min(n - 1, math.floor((box.right_bottom.y - y0 - 0.001) / res))
  local ci, layer = nil, st[2]
  for j = j1, j2 do
    for i = i1, i2 do
      local k = j * n + i + 1
      if layer >= sc.layers[k] then
        ci = ci or colour_index(sc, st[1])
        sc.px[k], sc.layers[k] = ci, layer
      end
    end
  end
end

-- (map_teams.lua) How another team's entity is drawn in a chunk with some: as a friend's or an enemy's, or not at
-- all: its ghosts, and out of sight (`tm` 2) all that stands there now (paint_remembered draws what was seen).
local function team_side(e, force_name, tm)
  local side, other = teams.side(force_name)
  if other and (tm == 2 or e.type == "entity-ghost" or e.type == "tile-ghost") then
    return nil
  end
  return side
end

-- Other teams' buildings in a chunk out of sight, as the force last saw them.
local function paint_remembered(sc, surface, cx, cy, n, res)
  local entry = teams.memory(surface, cx, cy)
  if not entry then
    return
  end
  local x0, y0 = cx * CHUNK, cy * CHUNK
  teams.each(entry, cx, cy, function(name, side, x, y, direction)
    local proto = prototypes.entity[name]
    local st = style({ name = name, type = proto.type, prototype = proto }, side)
    if st then
      local b = teams.box(name, direction)
      paint(sc, st, x0, y0, n, res, { left_top = { x = x + b[1], y = y + b[2] }, right_bottom = { x = x + b[3], y = y + b[4] } })
    end
  end)
end

-- map_decon_tint: the map's colour of what is marked for deconstruction, its own times utility-constants'
-- chart_deconstruct_tint (the player's install's, by data-final-fixes.lua). false: none to be had.
local decon = {}

local function decon_tint()
  if decon.tint == nil then
    local ok, c = pcall(function() return prototypes.mod_data["zenith-planets"].get("decon_tint") end)
    decon.tint = ok and type(c) == "table" and { c.r or c[1] or 0, c.g or c[2] or 0, c.b or c[3] or 0 } or false
    decon.styles = {}
  end
  return decon.tint
end

local function marked_style(st, tint)
  local s = decon.styles[st]
  if not s then
    local c = st[1]
    s = { { math.floor(c[1] * tint[1] + 0.5), math.floor(c[2] * tint[2] + 0.5), math.floor(c[3] * tint[3] + 0.5) }, st[2] }
    decon.styles[st] = s
  end
  return s
end

-- Paints what is marked in the strip over itself, tinted: one search of the marked alone, not a question of each
-- entity. Of another team's, only what that team's chunk shows anyway (`tm`).
local function paint_marked(sc, surface, own, x0, y0, n, res, ya, yb, unseen, tm)
  local tint = decon_tint()
  if not tint then
    return
  end
  local skip = {}
  for _, t in pairs(registry.excluded_types()) do
    skip[t] = true
  end
  for _, e in pairs(surface.find_entities_filtered({ area = { { x0, ya }, { x0 + CHUNK, yb } }, to_be_deconstructed = true })) do
    local f = e.force.name
    local side = f == own and "own" or (f == "neutral" and "neutral" or "enemy")
    if side == "enemy" then
      if unseen and unseen[e.unit_number] then
        side = nil
      elseif tm then
        side = team_side(e, f, tm)
      end
    end
    local st = side and not skip[e.type] and style(e, side)
    if st then
      paint(sc, marked_style(st, tint), x0, y0, n, res, e.bounding_box)
    end
  end
end

local function run_chart_strip(sc, surface, own, x0, y0, n, res, step, strips, tm)
  local h = CHUNK / strips
  local ya = y0 + (step - 1) * h
  local yb = ya + h
  local found = surface.find_entities_filtered({ area = { { x0, ya }, { x0 + CHUNK, yb } },
    type = registry.excluded_types(), invert = true })
  local unseen = nests.near(surface.index, x0 / CHUNK, y0 / CHUNK) -- (nests.lua)
  for _, e in pairs(found) do
    local f = e.force.name
    local side = f == own and "own" or (f == "neutral" and "neutral" or "enemy")
    if side == "enemy" then
      if unseen and unseen[e.unit_number] then
        side = nil
      elseif tm then
        side = team_side(e, f, tm)
      end
    end
    local st = side and style(e, side)
    if st then
      paint(sc, st, x0, y0, n, res, e.bounding_box)
    end
    if e.type == "resource" then
      local p = e.position
      if p.x >= x0 and p.x < x0 + CHUNK and p.y >= ya and p.y < yb then
        add_resource_cell(sc.res_cells, e)
      end
    end
  end
  if perf.on("map_decon_tint") then
    paint_marked(sc, surface, own, x0, y0, n, res, ya, yb, unseen, tm)
  end
  overlay(found, own, x0, y0, ya, yb, sc.ov, sc.signals)
end

-- One slice of the job in m.job; clears m.job when the chart is sent.
local function chart_step(surface, force, m)
  local fg = perf.on("fg_cache_resume")
  local job, res = m.job, m.res
  local port = storage.f3d.client and storage.f3d.client.port or 0
  if fg and job.dirty then
    job.dirty = nil
    job.step = -1
    job.cached = nil
    job.started = game.tick
    scratches[port] = nil
  end
  local cx, cy = job.cx, job.cy
  local n = CHUNK / res
  local x0, y0 = cx * CHUNK, cy * CHUNK
  local own = force.name
  local area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } }
  local key = chart_key(surface.index, cx, cy, res)
  local id = key .. "@" .. job.started
  local cur_rv = fg and world.rev(surface.index, cx .. "," .. cy) or nil
  if job.step < 0 then
    if not charted(surface, force, cx, cy) then
      transport.send_now({ t = "chart", cx = cx, cy = cy, n = 0, si = surface.index })
      m.job = nil
      return
    end
    -- (map_teams.lua) `tm`: the chunk has something of another team, 1 in sight, 2 out of sight. Its picture is
    -- the force's own: made afresh, never from or for the caches. `dark`: out of sight, whatever is in it.
    job.tm, job.dark = nil, nil
    if teams.on() then
      local seen, entry = teams.chunk(surface, cx, cy)
      job.dark = not seen or nil
      job.tm = (entry or teams.holds(surface, cx, cy)) and (seen and 1 or 2) or nil
    end
    local trusted = trusted_count(key, own, surface.index, cx, cy)
    if trusted then
      job.count = trusted
      M.counts.chart_trust_hits = M.counts.chart_trust_hits + 1
      map_inval.note_count("map_chart_trust_hit")
    else
      job.count = surface.count_entities_filtered({ area = area, type = registry.excluded_types(), invert = true })
      M.counts.chart_trust_misses = M.counts.chart_trust_misses + 1
      map_inval.note_count("map_chart_trust_miss")
      map_inval.note_count("map_count_entities")
      remember_count(key, own, job.count, nil, cx, cy)
    end
    -- (chart_same: the client's picture is still this one: fast-path directly to one overlay pass. The stamp counts
    -- every change in the chunk, so it would tell of another team's out of sight: none there.)
    job.st = not (job.dark or job.tm) and perf.on("chart_same") and stamp_of(surface.index, cx, cy, job.count, res) or nil
    local have = m.have and m.have[cx .. "," .. cy]
    job.same = job.st ~= nil and have == job.st or nil
    if fg and not job.tm then
      if job.same then
        job.cached = has_any_done_meta(surface.index, cx, cy, own, job.count, cur_rv, true) or nil
      else
        job.cached = has_done_meta(surface.index, cx, cy, res, own, cur_rv, job.st ~= nil) or nil
      end
    end
    if job.same then
      job.strips = 1
      job.step = 1
    else
      job.strips = strips_for(job.count)
      job.step = 0
    end
    return
  end
  if job.same then
    local okey = ov_key(surface.index, cx, cy)
    local now = game.tick
    local hit
    -- (Under fg_cache_resume the caches are read only where storage says the chart is in them: M.chart_trust.)
    if fg and job.cached then
      local oc = OC.map[okey]
      if oc and oc.count == job.count and oc.own == own and (not oc.rv or oc.rv == cur_rv)
          and (job.st or map_inval.is_chart_kept(oc, cx, cy, now)) then
        hit = oc
        M.counts.ov_hits = M.counts.ov_hits + 1
        map_inval.note_count("map_ov_hit")
      end
    end
    if not hit and (job.cached or not fg) then
      for _, r in ipairs(RESOLUTIONS) do
        local c = chart_cache[chart_key(surface.index, cx, cy, r)]
        if c and c.count == job.count and c.own == own
            and (not fg or not c.rv or c.rv == cur_rv)
            and (job.st or map_inval.is_chart_kept(c, cx, cy, now)) then
          hit = c
          if fg then
            M.counts.ov_hits = M.counts.ov_hits + 1
            map_inval.note_count("map_ov_hit")
            put_overlay_cache(okey, {
              tick = c.tick, rv = c.rv or cur_rv, count = c.count, own = own,
              ov = c.ov, signals = c.signals, ov_json_inner = c.ov_json_inner,
            }, cx, cy)
          end
          break
        end
      end
    end
    local ov_part, sig_part, ov_json_inner
    if hit then
      ov_part, sig_part = hit.ov, hit.signals
      ov_json_inner = fg and ensure_ov_json(hit) or nil
    else
      if fg then
        M.counts.ov_misses = M.counts.ov_misses + 1
        map_inval.note_count("map_ov_miss")
      end
      ov_part, sig_part = {}, {}
      local found = surface.find_entities_filtered({
        area = area,
        type = OV.TYPES,
        force = own,
      })
      overlay(found, own, x0, y0, y0, y0 + CHUNK, ov_part, sig_part)
      if fg then
        local entry = { tick = game.tick, rv = cur_rv, count = job.count, own = own, ov = ov_part, signals = sig_part }
        put_overlay_cache(okey, entry, cx, cy)
        ov_json_inner = entry.ov_json_inner
        if not job.cached then
          remember_count(key, own, job.count, -1 - cur_rv, cx, cy) -- (its overlay only, no picture)
        end
      end
    end
    m.job = nil
    local st = job.st and stamp_of(surface.index, cx, cy, job.count, m.res) == job.st and job.st or nil
    if st then
      if fg then
        send_same_fast(surface, own, cx, cy, st, ov_part, ov_json_inner, sig_part)
      else
        local msg = { t = "chart", cx = cx, cy = cy, si = surface.index, same = st }
        live_parts(msg, surface, own, cx, cy, { ov = ov_part, signals = sig_part })
        transport.send_now(msg)
      end
      M.counts.same = M.counts.same + 1
      map_inval.note_count("map_same")
    end
    return
  end
  local sc = scratches[port]
  local now = game.tick
  if job.step == 0 then
    local hit = (job.cached or not fg) and not job.tm and chart_cache[key]
    if hit and hit.count == job.count and hit.own == own
        and (not fg or not hit.rv or hit.rv == cur_rv)
        and (job.st or map_inval.is_chart_kept(hit, cx, cy, now)) then
      if fg then
        M.counts.chart_hits = M.counts.chart_hits + 1
        map_inval.note_count("map_chart_hit")
      end
      scratches[port] = { id = id, cached = hit }
    else
      if fg then
        M.counts.chart_misses = M.counts.chart_misses + 1
        map_inval.note_count("map_chart_miss")
      end
      scratches[port] = init_chart_scratch(id, surface, x0, y0, n, res)
    end
    job.step = 1
    return
  end
  -- Without the job's scratch (the game was loaded part way or a peer joined mid-job), fg_cache_resume
  -- reconstructs `sc` module-locally without mutating `storage` so peers stay deterministic and no chunk is dropped.
  if fg and not (sc and sc.id == id) then
    local hit = job.cached and not job.tm and chart_cache[key]
    if hit and hit.count == job.count and hit.own == own
        and (not hit.rv or hit.rv == cur_rv)
        and (job.st or map_inval.is_chart_kept(hit, cx, cy, now)) then
      sc = { id = id, cached = hit }
    else
      sc = init_chart_scratch(id, surface, x0, y0, n, res)
      for prev = 1, job.step - 1 do
        run_chart_strip(sc, surface, own, x0, y0, n, res, prev, job.strips, job.dark and 2 or job.tm)
      end
    end
    scratches[port] = sc
    M.counts.resumes = M.counts.resumes + 1
  end
  -- A strip of rows.
  if sc and sc.id == id and not sc.cached then
    run_chart_strip(sc, surface, own, x0, y0, n, res, job.step, job.strips, job.dark and 2 or job.tm)
    if job.tm == 2 and job.step == job.strips then
      paint_remembered(sc, surface, cx, cy, n, res)
    end
  end
  if job.step < job.strips then
    job.step = job.step + 1
    return
  end
  m.job = nil
  if not (sc and sc.id == id) then
    return
  end
  scratches[port] = nil
  local hit = sc.cached
  if not hit then
    hit = {
      tick = game.tick, rv = cur_rv, count = job.count, own = own,
      pal = sc.pal, px = sc.px, ov = sc.ov, signals = sc.signals,
      rc = pack_resources(sc.res_cells),
    }
    if not job.tm then
      put_chart_cache(key, hit, fg, cx, cy)
    end
    if fg and not job.tm then
      put_overlay_cache(ov_key(surface.index, cx, cy), {
        tick = hit.tick, rv = cur_rv, count = job.count, own = own,
        ov = hit.ov, signals = hit.signals, ov_json_inner = hit.ov_json_inner,
      }, cx, cy)
      if not job.cached then
        remember_count(key, own, job.count, cur_rv, cx, cy)
      end
    end
  end
  -- (A stamp only when nothing changed in the chunk since the job began: the picture may predate it.)
  local st = job.st and stamp_of(surface.index, cx, cy, job.count, m.res) == job.st and job.st or nil
  if st and job.same then
    if fg then
      ensure_hit_json(hit)
      send_same_fast(surface, own, cx, cy, st, hit.ov, hit.ov_json_inner, hit.signals)
    else
      local msg = { t = "chart", cx = cx, cy = cy, si = surface.index, same = st }
      live_parts(msg, surface, own, cx, cy, hit)
      transport.send_now(msg)
    end
    M.counts.same = M.counts.same + 1
    map_inval.note_count("map_same")
    return
  end
  if fg then
    send_chart_fast(surface, own, cx, cy, n, hit, st)
  else
    send_chart(surface, own, cx, cy, n, hit, st)
  end
end

---------------------------------------------------------------------------------------------
-- Tags

-- {t = "tags", l = [[id, x, y, text, icon type, icon name], ...]}: every tag on the surface,
-- positions fixed, "" for no icon.
local function send_tags(surface)
  local c = puppet.get()
  if not c then
    return
  end
  surface = surface or c.surface
  local list = {}
  for _, tag in pairs(c.force.find_chart_tags(surface)) do
    local icon = tag.icon
    list[#list + 1] = {
      tag.tag_number, world.fixed(tag.position.x), world.fixed(tag.position.y), tag.text or "",
      icon and (icon.type or "item") or "", icon and icon.name or "",
    }
  end
  transport.send_now({ t = "tags", l = list, si = surface.index })
end

---------------------------------------------------------------------------------------------
-- Surfaces the map can show (Factorio's map surface switcher): the planets that exist and the
-- force's space platforms.

local SURFACES_INTERVAL = 300

-- The surface a command names by index (`si`), else the character's.
local function surface_of(cmd, c)
  local si = tonumber(cmd and cmd.si)
  local surface = si and game.get_surface(math.floor(si))
  return surface or (c and c.surface) or world.surface()
end

-- [[index, name, planet ("" on a platform), platform name ("" on a planet), platform index (0)]]. As in Factorio's
-- list, not the platforms being deleted (`plat` `dl`) nor hidden ones.
-- Surfaces that are neither (a mod's, an editor's) come last with both "": Factorio's "Other".
local function surface_list(force)
  local out, others = {}, {}
  for _, surface in pairs(game.surfaces) do
    local okp, platform = pcall(function() return surface.platform end)
    local okq, planet = pcall(function() return surface.planet end)
    platform = okp and platform or nil
    planet = okq and planet or nil
    if platform and platform.valid and platform.force == force then
      if platforms.listed(platform) then
        out[#out + 1] = { surface.index, surface.name, "", platform.name, platform.index }
      end
    elseif planet or surface.index == 1 then
      out[#out + 1] = { surface.index, surface.name, planet and planet.name or surface.name, "", 0 }
    elseif not platform then
      others[#others + 1] = { surface.index, surface.name, "", "", 0 }
    end
  end
  for _, r in ipairs(others) do
    out[#out + 1] = r
  end
  return out
end

local function send_surfaces(force, always)
  local s = storage.f3d
  local list = surface_list(force)
  local parts = {}
  for i, r in ipairs(list) do
    parts[i] = table.concat(r, ":")
  end
  local sig = table.concat(parts, ",")
  if always or sig ~= s.surfs_sig then
    s.surfs_sig = sig
    transport.send_reliable({ t = "surfs", l = list })
  end
end

-- A platform was renamed, or is being deleted or not: at once, not at the next look.
function M.surfaces_now(force)
  send_surfaces(force, false)
end

function M.send_initial()
  local c = puppet.get()
  storage.f3d.surfs_sig = nil
  send_surfaces(c and c.force or game.forces.player, true)
end

function M.on_tags_changed()
  if storage.f3d and storage.f3d.client then
    state().tags_dirty = true
  end
end

local function on_tiles_invalidated(event)
  if not perf.on("fg_cache_resume") then
    return
  end
  local si = event and event.surface_index
  if not (si and type(event.tiles) == "table") then
    return
  end
  local seen = {}
  for _, t in pairs(event.tiles) do
    local p = t.position
    if p then
      local cx = math.floor((p.x or p[1]) / CHUNK)
      local cy = math.floor((p.y or p[2]) / CHUNK)
      local k = cx .. "," .. cy
      if not seen[k] then
        seen[k] = true
        invalidate_chunk(si, cx, cy)
      end
    end
  end
end

function M.on_chunk_charted(event)
  teams.on_chunk_charted(event)
  local p = event.position
  if p and event.surface_index and storage.f3d.client then
    world.ground_known(event.surface_index, p.x or p[1], p.y or p[2])
  end
  map_inval.on_chunk_charted(event)
end

function M.register()
  script.on_event({
    defines.events.on_chart_tag_added,
    defines.events.on_chart_tag_modified,
    defines.events.on_chart_tag_removed,
  }, M.on_tags_changed)

  for _, id in ipairs({
    defines.events.on_player_built_tile,
    defines.events.on_robot_built_tile,
    defines.events.on_space_platform_built_tile,
    defines.events.on_player_mined_tile,
    defines.events.on_robot_mined_tile,
    defines.events.on_space_platform_mined_tile,
    defines.events.script_raised_set_tiles,
  }) do
    hook_event(id, on_tiles_invalidated)
  end
  world.hull_listeners[#world.hull_listeners + 1] = function(si, cx, cy)
    if perf.on("fg_cache_resume") then
      invalidate_chunk(si, cx, cy)
    end
  end

  hook_event(defines.events.on_chunk_generated, function(event)
    local s, pos = event and event.surface, event and event.position
    if s and s.valid and pos then
      local cx, cy = pos.x or pos[1], pos.y or pos[2]
      came_late(s, cx, cy)
      if storage.f3d.client then
        world.ground_known(s.index, cx, cy)
      end
    end
    if not perf.on("fg_cache_resume") then
      return
    end
    if s and s.valid and pos then
      invalidate_chunk(s.index, pos.x or pos[1], pos.y or pos[2])
    end
  end)

  hook_event(defines.events.on_chunk_charted, M.on_chunk_charted)

  hook_event(defines.events.on_chunk_deleted, function(event)
    world.clear_skip_region_bump()
    local si, positions = event and event.surface_index, event and event.positions
    if si and type(positions) == "table" then
      local fg = perf.on("fg_cache_resume")
      for _, pos in pairs(positions) do
        local cx, cy = pos.x or pos[1], pos.y or pos[2]
        if cx and cy then
          forget_explored(si, cx, cy)
          map_inval.forget_chunk_charted(si, cx, cy)
          teams.forget_chunk(si, cx, cy)
          if fg then
            invalidate_chunk(si, cx, cy)
          end
        end
      end
    end
  end)

  local ok_go, id_go = pcall(function() return defines.events.on_gui_opened end)
  if ok_go and id_go then
    hook_event(id_go, map_inval.on_gui_opened)
  end
  local ok_gc, id_gc = pcall(function() return defines.events.on_gui_closed end)
  if ok_gc and id_gc then
    local prev_gui_closed = script.get_event_handler(id_gc)
    if prev_gui_closed ~= hooked_events[id_gc] then
      local function gui_closed_wrapper(event)
        local active_o34 = map_inval.map034()
        local suppress, entity, changed = false, nil, false
        if active_o34 then
          suppress, entity, changed = map_inval.on_gui_closed_pre(event)
        end
        if prev_gui_closed then
          prev_gui_closed(event)
        end
        if active_o34 then
          map_inval.on_gui_closed_post(suppress, entity, changed)
        end
      end
      hooked_events[id_gc] = gui_closed_wrapper
      script.on_event(id_gc, gui_closed_wrapper)
    end
  end

  local ok_up, id_up = pcall(function() return defines.events.on_entity_upgraded end)
  if ok_up and id_up then
    hook_event(id_up, function(event)
      if perf.on("fg_cache_resume") and event and event.entity then
        chunk_touched(event.entity)
      end
    end)
  end
  hook_event(defines.events.on_forces_merged, function(event)
    merge_explored(event)
    teams.on_forces_merged(event)
  end)
  for _, ev_name in ipairs({ "on_surface_deleted", "on_surface_cleared" }) do
    local ok_ev, ev_id = pcall(function() return defines.events[ev_name] end)
    if ok_ev and ev_id then
      hook_event(ev_id, function(event)
        world.clear_skip_region_bump()
        if event and event.surface_index then
          forget_explored(event.surface_index)
          map_inval.forget_surface_charted(event.surface_index)
          teams.forget_surface(event.surface_index)
          map_inval.clear_rp_cell_cache(event.surface_index)
          if perf.on("fg_cache_resume") then
            invalidate_surface(event.surface_index)
          end
        end
      end)
    end
  end
end

---------------------------------------------------------------------------------------------
-- Commands

-- {cx1, cy1, cx2, cy2 (chunks, inclusive), res (tiles per pixel: 2, 4, 8, 16 or 32)}: charts
-- for that area, nearest its centre first. A new request replaces the one still being sent.
-- A chunk coordinate from the client, or nil. Huge floats would make `cx + 1 == cx` and the loops
-- below endless; Factorio's maps end at 2^20 tiles, 32768 chunks from the centre.
local function chunk_coord(v)
  v = tonumber(v)
  if v and v == v and v > -40000 and v < 40000 then
    return math.floor(v)
  end
  return nil
end

function M.request(cmd)
  local x1, y1 = chunk_coord(cmd.cx1) or 0, chunk_coord(cmd.cy1) or 0
  local x2, y2 = chunk_coord(cmd.cx2) or x1, chunk_coord(cmd.cy2) or y1
  x1, x2 = math.min(x1, x2), math.max(x1, x2)
  y1, y2 = math.min(y1, y2), math.max(y1, y2)
  local res = 4
  for _, r in ipairs(RESOLUTIONS) do
    if tonumber(cmd.res) == r then
      res = r
    end
  end
  local mx, my = (x1 + x2) / 2, (y1 + y2) / 2
  -- Only the MAX_CHUNKS nearest the centre: a square of that many chunks around it.
  local half = math.floor(math.sqrt(MAX_CHUNKS) / 2)
  x1, x2 = math.max(x1, math.floor(mx) - half + 1), math.min(x2, math.floor(mx) + half)
  y1, y2 = math.max(y1, math.floor(my) - half + 1), math.min(y2, math.floor(my) + half)
  local m = state()
  -- `h`: [[cx, cy, stamp], ...], the pictures the client holds (chart_same), by chunk.
  local new_have = nil
  if type(cmd.h) == "table" then
    local have, n = {}, 0
    for _, e in pairs(cmd.h) do
      if n >= MAX_CHUNKS then
        break
      end
      local hx, hy, st = type(e) == "table" and chunk_coord(e[1]), type(e) == "table" and chunk_coord(e[2]),
        type(e) == "table" and tonumber(e[3])
      if hx and hy and st and st == st then
        have[hx .. "," .. hy] = st
        n = n + 1
      end
    end
    new_have = n > 0 and have or nil
  end
  -- `si`: another surface's map (the map view's surface switcher); else the character's.
  local c = puppet.get()
  local si_in = tonumber(cmd.si)
  local new_surface = (si_in and game.get_surface(math.floor(si_in))) or world.surface()
  local new_si = new_surface and new_surface.index or nil
  local def_si = world.surface() and world.surface().index
  local keep_job = perf.on("fg_cache_resume") and m.job and not m.job.dirty and not m.job.same and m.res == res
    and (m.si or def_si) == (new_si or def_si)
    and m.job.cx >= x1 and m.job.cx <= x2 and m.job.cy >= y1 and m.job.cy <= y2
    and not (new_have and new_have[m.job.cx .. "," .. m.job.cy])
  local queue = {}
  for cy = y1, y2 do
    for cx = x1, x2 do
      if not (keep_job and cx == m.job.cx and cy == m.job.cy) then
        queue[#queue + 1] = { cx, cy, (cx - mx) ^ 2 + (cy - my) ^ 2 }
      end
    end
  end
  table.sort(queue, function(a, b)
    if a[3] ~= b[3] then
      return a[3] < b[3]
    end
    if a[2] ~= b[2] then
      return a[2] < b[2]
    end
    return a[1] < b[1]
  end)
  m.queue, m.head, m.res = queue, 1, res
  if keep_job then
    M.counts.resumes = M.counts.resumes + 1
  else
    m.job = nil
  end
  m.have = new_have
  m.si = new_si
  if teams.on() then
    M.watch_radars(new_surface) -- (what the force sees there)
  end
  m.tags_dirty = true
end

-- {x, y (fixed), text, icon: [type, name] (optional)}: a new tag on the map.
function M.add_tag(cmd)
  local c = puppet.get()
  local x, y = tonumber(cmd.x), tonumber(cmd.y)
  if not (c and x and y) then
    return
  end
  local spec = { position = { x / 256, y / 256 }, text = tostring(cmd.text or "") }
  if type(cmd.icon) == "table" and cmd.icon[2] then
    spec.icon = { type = tostring(cmd.icon[1] or "item"), name = tostring(cmd.icon[2]) }
  end
  local surface = surface_of(cmd, c)
  local tag = c.force.add_chart_tag(surface, spec)
  if not tag then
    puppet.refuse_any("Can't put a tag there (not charted yet?)")
  end
  state().tags_dirty = true
end

-- {x, y, si?, q}: right-click on the map. Removes the character's force's ghost under that point
-- (a building's before a tile's), as Factorio does, and answers `unghost` {q, n} (n removed: the
-- client adds a tag where there was none).
function M.unghost(cmd)
  local c = puppet.get()
  local x, y = tonumber(cmd.x), tonumber(cmd.y)
  if not (c and x and y) then
    return
  end
  local at = { x / 256, y / 256 }
  local surface = surface_of(cmd, c)
  local n = 0
  for _, kind in ipairs({ "entity-ghost", "tile-ghost" }) do
    local found = surface.find_entities_filtered({ position = at, type = kind, force = c.force })
    if #found == 0 and kind == "entity-ghost" then
      -- position only finds what covers the point's exact spot; ghosts' boxes are often a hair short.
      found = surface.find_entities_filtered({ area = { { at[1] - 0.3, at[2] - 0.3 }, { at[1] + 0.3, at[2] + 0.3 } }, type = kind, force = c.force })
    end
    local g = found[1]
    if g and g.valid then
      tracker.everyone(tracker.removed, g)
      g.destroy()
      n = 1
      break
    end
  end
  transport.send_now({ t = "unghost", q = math.floor(tonumber(cmd.q) or 0), n = n })
end

-- Entities a click on the map never picks: ground, plants, ghosts and what has no window.
local PICK = {
  SKIP = {
    resource = true, character = true, corpse = true, ["entity-ghost"] = true, ["tile-ghost"] = true,
    ["item-entity"] = true, ["item-request-proxy"] = true, tree = true, ["simple-entity"] = true,
    ["simple-entity-with-owner"] = true, cliff = true, fish = true, ["highlight-box"] = true,
    ["deconstructible-tile-proxy"] = true,
  },
  MAP_PICKABLE = {
    ["train-stop"] = true,
    locomotive = true,
    ["cargo-wagon"] = true,
    ["fluid-wagon"] = true,
    ["artillery-wagon"] = true,
  },
  CARS_MAX = 32, -- carriages a pick reply lists (keeps it inside one datagram)
  WAGON_TYPES = {
    ["cargo-wagon"] = true,
    ["fluid-wagon"] = true,
    ["artillery-wagon"] = true,
  },
}

-- Train/coverage/remote-view config and module-local caches (shared by pick, trains, view_filter).
local TR = {
  TRAIN_PART = 400,
  TRAIN_ASK_TICKS = 20,      -- more asks than this are ignored (a client can't make it busy)
  LOCO_COLOR = 0xEB1200,     -- Factorio's default locomotive colour {0.92, 0.07, 0}
  WAGON_COLOR = 0x9A9A9A,
  carriage_size = {},        -- prototype name -> {length, width}: prototypes only
  COVERAGE_TICKS = 60,       -- the radars' statuses are read at most this often (only what is sent)
  coverage = { tick = -60 },
  coverage_sets = { key = nil, set = nil },
  VIEW_NEAR = (CHART_RADIUS + CHUNK / 2) ^ 2,
  views = { [false] = { tick = -1 }, [true] = { tick = -1 } },
  TRAIN_SHARE = 0.3,
  TRAIN_LEAST = 24,
  CAR_PRICE = 1,
  LOOKUP_PRICE = 20,
  TRAIN_STALE_TICKS = 600,
  -- A client's state -> its pass {id, si, asked, trains?, i, cars?, k, parts, current} (weak: a client gone takes it).
  jobs = setmetatable({}, { __mode = "k" }),
  seq = 0,
}

local function size_of(car)
  local size = TR.carriage_size[car.name]
  if not size then
    local box = car.prototype.collision_box
    size = { world.fixed(box.right_bottom.y - box.left_top.y), world.fixed(box.right_bottom.x - box.left_top.x) }
    TR.carriage_size[car.name] = size
  end
  return size
end

-- {x, y, r?, si?, q}: a click or hover on the map. Answers `pick` {q, u?, p?, x?, y?} with the building,
-- rolling stock or vehicle of the character's force under that point, as the world view's selection
-- does: the highest selection priority wins, then the nearest centre. `r` is how many 1/256 tiles
-- round the point count (a map pixel is many tiles when zoomed out). Opening it, and the radar and
-- roboport coverage rule, are screens.open's (it is then asked with `rv`).
function M.pick(cmd)
  local c = puppet.get()
  local x, y = tonumber(cmd.x), tonumber(cmd.y)
  if not (c and x and y) then
    return
  end
  local px, py = x / 256, y / 256
  local r = math.max(0.05, math.min(12, (tonumber(cmd.r) or 0) / 256))
  local surface = surface_of(cmd, c)
  local map_only = tonumber(cmd.map) == 1
  local best, best_pri, best_d
  local filter = { area = { { px - r, py - r }, { px + r, py + r } }, force = c.force }
  if map_only then
    filter.type = { "train-stop", "locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon" }
  end
  for _, e in pairs(surface.find_entities_filtered(filter)) do
    if e.valid and e.unit_number and not PICK.SKIP[e.type] and e.force == c.force
        and (not map_only or PICK.MAP_PICKABLE[e.type]) then
      local ok, pri = pcall(function()
        local proto = e.prototype
        if proto.selectable_in_game == false then
          return nil
        end
        return proto.selection_priority or 50
      end)
      if ok and pri then
        local d = (e.position.x - px) ^ 2 + (e.position.y - py) ^ 2
        if not best or pri > best_pri or (pri == best_pri and d < best_d) then
          best, best_pri, best_d = e, pri, d
        end
      end
    end
  end
  -- On the 2D map (or outside radar coverage), clicking any carriage of a train opens its locomotive.
  if best and PICK.WAGON_TYPES[best.type] and (map_only or not M.covered(surface, c.force, best.position)) then
    local ok_t, tr = pcall(function() return best.train end)
    if ok_t and tr and tr.valid then
      local locos = tr.locomotives
      local pick_loco = (locos and locos.front_movers and locos.front_movers[1])
        or (locos and locos.back_movers and locos.back_movers[1])
      if pick_loco and pick_loco.valid then
        best = pick_loco
      end
    end
  end
  local msg = { t = "pick", q = math.floor(tonumber(cmd.q) or 0) }
  if best then
    msg.u = best.unit_number
    msg.p = registry.entity_id(best.name)
    msg.x = world.fixed(best.position.x)
    msg.y = world.fixed(best.position.y)
    if best.type == "locomotive" or PICK.WAGON_TYPES[best.type] then
      local ok_t, tr = pcall(function() return best.train end)
      if ok_t and tr and tr.valid then
        local cars = {}
        for _, car in pairs(tr.carriages or {}) do
          if #cars >= PICK.CARS_MAX * 5 then
            break
          end
          if car.valid then
            local p = car.position
            local sz = size_of(car)
            local n = #cars
            cars[n + 1] = world.fixed(p.x)
            cars[n + 2] = world.fixed(p.y)
            cars[n + 3] = math.floor(car.orientation * 1000 + 0.5) % 1000
            cars[n + 4] = sz[1]
            cars[n + 5] = sz[2]
          end
        end
        if #cars > 0 then
          msg.cars = cars
        end
      end
    end
  end
  transport.send_now(msg)
end

-- {si?}: the trains on the map, which Factorio draws live where radars see them. The client asks
-- about once a second while its map view or minimap is open, and gets `mtr` {si, part, parts, l:
-- [x, y, orientation (1/1000 turn), length, width (1/256 tile), colour 0xRRGGBB, ...]}: one
-- carriage per six numbers, in parts small enough for a datagram. The first part also carries
-- `cov`: [cx, cy, d, ...], each working radar's chunk and how many chunks round it it keeps
-- revealed, so the map can dim what no radar covers (with the ground round the character).
-- Each part has `lp`: the carriages' entity prototype ids, one per carriage of `l`, for their
-- minimap_representation; the last part has `v`: the other vehicles seen (cars, tanks, spidertrons:
-- reg.vehicles) as [x, y, orientation, length, width, entity prototype id, ...].

-- The chunks a radar list ([cx, cy, d, ...]) covers ("cx,cy" -> true), made again only when the
-- list changed: worked out from the list alone, so the same on every peer.
local function coverage_set(si, list)
  local key = si .. ":" .. table.concat(list, ",")
  if TR.coverage_sets.key == key then
    return TR.coverage_sets.set
  end
  local set = {}
  for i = 1, #list, 3 do
    local rx, ry, d = list[i], list[i + 1], list[i + 2]
    for cx = rx - d, rx + d do
      for cy = ry - d, ry + d do
        set[cx .. "," .. cy] = true
      end
    end
  end
  TR.coverage_sets.key, TR.coverage_sets.set = key, set
  return set
end

-- [cx, cy, d, ...] for the force's working radars on the surface (as far as the scan has found
-- them), and a set of the chunks they cover ("cx,cy" -> true). Kept a second, which only suits what
-- is sent: a peer that loaded since has another second's statuses (or none). With `exact`, read
-- now, for what decides what goes in storage (belt items' rounds).
local function radar_coverage(surface, force, exact)
  if not exact and TR.coverage.surface == surface.index and TR.coverage.force == force.name
    and game.tick - TR.coverage.tick < TR.COVERAGE_TICKS then
    return TR.coverage.list, TR.coverage.set
  end
  local list = {}
  for _, r in pairs(radars_of(surface, force)) do
    if RADAR.sees(r) then
      list[#list + 1] = math.floor(r.position.x / CHUNK)
      list[#list + 1] = math.floor(r.position.y / CHUNK)
      list[#list + 1] = reveal_of(r)
    end
  end
  local set = coverage_set(surface.index, list)
  if not exact then
    TR.coverage = { tick = game.tick, surface = surface.index, force = force.name, list = list, set = set }
  end
  return list, set
end

-- The 3D remote view (`focus` with rv = 1) shows moving things only where radars or the character
-- see, as Factorio's remote view does elsewhere: there the client greys the world out. A chunk is
-- seen when a working radar covers it or its centre lies within the character's charting radius
-- (as the map's dimming counts it). Platforms are always seen.
--
-- Multiplayer: the plain filter keeps radars' statuses a second and roboports' coverage one to two
-- (radar_coverage, roboport_seen), module-local, so a peer that loaded since sees a little
-- differently: it may only decide what is sent. What decides what goes in storage (belt items'
-- rounds keep the belts they found) asks for the `exact` one: the game as it is this tick.

-- nil outside the remote view (everything is sent), else a function (x, y) -> whether that map
-- position is seen. Built once a tick per client, chunks memoised.
function M.view_filter(exact)
  local s = storage.f3d
  if not s.remote_view then
    return nil
  end
  exact = exact and true or false
  local view = TR.views[exact]
  if view.tick == game.tick and view.state == s then
    return view.fn
  end
  view.tick, view.state = game.tick, s
  view.fn = nil
  local surface = world.surface()
  local okp, platform = pcall(function() return surface.platform end)
  if okp and platform then
    return nil
  end
  local c = puppet.get()
  local force = c and c.force or game.forces.player
  local _, set = radar_coverage(surface, force, exact)
  local near = c and c.valid and c.surface == surface and c.position or nil
  local f = s.focus
  if near and f then
    -- The whole focus square inside the character's sight: nothing to leave out.
    local dx, dy = math.abs(near.x - f.x) + f.r + CHUNK, math.abs(near.y - f.y) + f.r + CHUNK
    if dx * dx + dy * dy <= CHART_RADIUS * CHART_RADIUS then
      return nil
    end
  end
  local sees = exact and roboport_sees or roboport_seen
  local floor, memo = math.floor, {}
  view.fn = function(x, y)
    local cx, cy = floor(x / CHUNK), floor(y / CHUNK)
    local row = memo[cx]
    if not row then
      row = {}
      memo[cx] = row
    end
    local seen = row[cy]
    if seen == nil then
      seen = set[cx .. "," .. cy] == true
      if not seen and near then
        local dx, dy = near.x - (cx * CHUNK + CHUNK / 2), near.y - (cy * CHUNK + CHUNK / 2)
        seen = dx * dx + dy * dy <= TR.VIEW_NEAR
      end
      if not seen then
        seen = sees(surface, force, cx, cy)
      end
      row[cy] = seen
    end
    return seen
  end
  return view.fn
end

-- The entities of a list the client may be told of: those the remote view sees (all of them outside it), less other
-- teams' ones out of sight (map_teams.lua); `exact` as view_filter.
function M.view_only(entities, exact, reach)
  entities = teams.only(entities, not exact, reach)
  local seen = M.view_filter(exact)
  if not seen then
    return entities
  end
  local out = {}
  for _, e in pairs(entities) do
    local p = e.position
    if seen(p.x, p.y) then
      out[#out + 1] = e
    end
  end
  return out
end

-- `cov` {si, l: [cx, cy, d, ...], x?, y?, cr?}: what the 3D remote view sees, about once a second
-- while it is on: each working radar's chunk and reveal distance, and the character's position
-- (1/256 tile) and charting radius (tiles) when it is on that surface. `all` = 1 on a platform.
local function send_view_coverage(c)
  local on = storage.f3d.remote_view ~= nil
  if not on then
    cov_sent = false
    return
  end
  if cov_sent and game.tick % COV_TICKS ~= 0 then
    return
  end
  cov_sent = true
  local surface = world.surface()
  local msg = { t = "cov", si = surface.index }
  local okp, platform = pcall(function() return surface.platform end)
  if okp and platform then
    msg.l = {}
    msg.all = 1
  else
    local force = c and c.force or game.forces.player
    msg.l = radar_coverage(surface, force)
    if c and c.valid and c.surface == surface then
      msg.x, msg.y, msg.cr = world.fixed(c.position.x), world.fixed(c.position.y), CHART_RADIUS
    end
  end
  transport.send_now(msg)
end

local function colour_of(car)
  local ok, c = pcall(function() return car.color end)
  if ok and c then
    local r, g, b = c.r or c[1] or 0, c.g or c[2] or 0, c.b or c[3] or 0
    if r <= 1 and g <= 1 and b <= 1 then
      r, g, b = r * 255, g * 255, b * 255
    end
    return math.floor(r + 0.5) * 65536 + math.floor(g + 0.5) * 256 + math.floor(b + 0.5)
  end
  return car.type == "locomotive" and TR.LOCO_COLOR or TR.WAGON_COLOR
end

-- Whether the map sees position `p`: a working radar's chunk, the character's charting radius, or a
-- roboport's construction area.
local function map_sees(p, surface, force, covered_set, near)
  local cx, cy = math.floor(p.x / CHUNK), math.floor(p.y / CHUNK)
  local seen = covered_set[cx .. "," .. cy]
  if not seen and near then
    local dx, dy = near.x - p.x, near.y - p.y
    seen = dx * dx + dy * dy <= CHART_RADIUS * CHART_RADIUS
  end
  if not seen then
    seen = roboport_seen(surface, force, cx, cy)
  end
  return seen
end

-- One carriage into a pass's numbers (`acc` {parts, current, id_parts, ids}) when the map sees it
-- or its chunk is charted (Factorio draws trains on all charted chunks, even outside radar view).
local function add_carriage(acc, car, surface, force, covered_set, near)
  local p = car.position
  local cx, cy = math.floor(p.x / CHUNK), math.floor(p.y / CHUNK)
  local shown = map_sees(p, surface, force, covered_set, near)
  if not shown then
    local okc, is_ch = pcall(function() return force.is_chunk_charted(surface, { cx, cy }) end)
    shown = okc and is_ch == true
  end
  if shown then
    local current = acc.current
    local size = size_of(car)
    local n = #current
    current[n + 1] = world.fixed(p.x)
    current[n + 2] = world.fixed(p.y)
    current[n + 3] = math.floor(car.orientation * 1000 + 0.5) % 1000
    current[n + 4] = size[1]
    current[n + 5] = size[2]
    current[n + 6] = colour_of(car)
    acc.ids = acc.ids or {}
    acc.ids[#acc.ids + 1] = registry.entity_id(car.name)
    if n + 6 >= TR.TRAIN_PART * 6 then
      acc.parts[#acc.parts + 1] = current
      acc.id_parts = acc.id_parts or {}
      acc.id_parts[#acc.parts] = acc.ids
      acc.current, acc.ids = {}, {}
    end
  end
end

-- The surface's other vehicles the map sees (the force's cars, tanks and spidertrons, reg.vehicles):
-- [x, y, orientation, length, width, entity prototype id, ...]. Read only (the list is kept by the scan
-- and the events), so it suits a module-local pass.
local function map_vehicles(surface, force, covered_set, near)
  local out = {}
  local reg = storage.f3d_radars and storage.f3d_radars[surface.index]
  for _, v in pairs(reg and reg.vehicles or {}) do
    if v.valid and v.force == force and v.surface == surface then
      local p = v.position
      if map_sees(p, surface, force, covered_set, near) then
        local size = size_of(v)
        local n = #out
        out[n + 1] = world.fixed(p.x)
        out[n + 2] = world.fixed(p.y)
        out[n + 3] = math.floor(v.orientation * 1000 + 0.5) % 1000
        out[n + 4] = size[1]
        out[n + 5] = size[2]
        out[n + 6] = registry.entity_id(v.name)
      end
    end
  end
  return out
end

-- A pass's `mtr` messages, in order (the first with `cov`, and `all` on a platform; the last with `v`).
local function train_messages(surface, radars, acc)
  local parts = acc.parts
  acc.id_parts = acc.id_parts or {}
  if #acc.current > 0 or #parts == 0 then
    parts[#parts + 1] = acc.current
    acc.id_parts[#parts] = acc.ids or {}
  end
  local okp, platform = pcall(function() return surface.platform end)
  local msgs = {}
  for i, l in ipairs(parts) do
    local msg = { t = "mtr", si = surface.index, part = i, parts = #parts, l = l, lp = acc.id_parts[i] or {} }
    if i == #parts then
      msg.v = acc.vehicles or {}
    end
    if i == 1 then
      -- A space platform is seen whole (as `cov` says with `all`); it has no radars to list.
      if okp and platform then
        msg.cov, msg.all = radars, 1
      elseif radars_known(surface) then
        msg.cov = radars
      end
    end
    msgs[i] = msg
  end
  return msgs
end

local function send_trains(surface, radars, acc)
  for _, msg in ipairs(train_messages(surface, radars, acc)) do
    transport.send_now(msg)
  end
end

-- map_trains_slice (perf.lua): the ask only starts a pass; M.tick reads it a carriage at a time and sends `mtr`
-- when it ends. On the megabase every carriage in the handler took 63-110 ms once a second. What a carriage costs
-- depends on module-local caches (a chunk no radar covers asks the roboport networks, roboport_seen, kept a second
-- or two; the radars' statuses kept a second), so the pass is module-local and spends nothing from the work budget:
-- it reads what is left of it (read-only, as inserters.lua's look does) and takes up to TRAIN_SHARE of the budget, at
-- least TRAIN_LEAST, pricing a carriage CAR_PRICE and each roboport lookup LOOKUP_PRICE. Only what is sent depends on
-- it, so peers may differ; after a load the pass is gone and the next ask starts another. Its parts go one a tick,
-- the first as it ends (the client keeps the parts until the last). An ask while a pass for that surface is under way (or sending)
-- waits for it (one older than TRAIN_STALE_TICKS starts again).
local function trains_step(c)
  local job = TR.jobs[storage.f3d]
  if not job then
    return
  end
  local surface = game.get_surface(job.si)
  if not (surface and surface.valid) then
    TR.jobs[storage.f3d] = nil
    return
  end
  local force = c and c.force or game.forces.player
  local tp = profile.start()
  if job.sending then
    -- (A part a tick: written as JSON, 400 carriages are 4.3 ms; the megabase's 4,124 were 45 ms in one tick.)
    local msg = job.sending[job.sent + 1]
    job.sent = job.sent + 1
    if msg then
      transport.send_now(msg)
    end
    if job.sent >= #job.sending then
      TR.jobs[storage.f3d] = nil
    end
    profile.stop("map.trains_send", tp)
    return
  end
  if not job.trains then
    local ok, list = pcall(function() return game.train_manager.get_trains({ surface = surface, force = force }) end)
    job.trains = ok and list or {}
    job.i, job.k = 1, 1
    profile.stop("map.trains_list", tp)
    tp = profile.start()
  end
  local radars, covered_set = radar_coverage(surface, force)
  profile.stop("map.trains_cov", tp)
  tp = profile.start()
  local limit = budget.limit()
  local allowance = math.max(TR.TRAIN_LEAST, math.min(budget.left(), math.floor(limit * TR.TRAIN_SHARE)))
  local near = c and c.valid and c.surface == surface and c.position or nil
  local trains = job.trains
  local units = 0
  while units < allowance do
    local cars = job.cars
    if not cars then
      local train = trains[job.i]
      if not train then
        break
      end
      job.i = job.i + 1
      cars = train.valid and train.carriages or {}
      job.cars, job.k = cars, 1
      units = units + TR.CAR_PRICE
    end
    local car = cars[job.k]
    if car then
      job.k = job.k + 1
      if car.valid then
        local before = RP_SEEN.lookups
        add_carriage(job, car, surface, force, covered_set, near)
        units = units + TR.CAR_PRICE + (RP_SEEN.lookups - before) * TR.LOOKUP_PRICE
      end
    else
      job.cars = nil
    end
  end
  profile.stop("map.trains_cars", tp)
  if job.cars == nil and not trains[job.i] then
    -- Done: its first part now, the rest one a tick (the other vehicles, few, read now).
    job.vehicles = map_vehicles(surface, force, covered_set, near)
    job.sending, job.sent = train_messages(surface, radars, job), 1
    transport.send_now(job.sending[1])
    if #job.sending <= 1 then
      TR.jobs[storage.f3d] = nil
    end
  end
end

-- The trains' pass under way (tests, /c): nil, or {id, si, i, n}.
function M.trains_job()
  local job = TR.jobs[storage.f3d]
  return job and { id = job.id, si = job.si, i = job.i, n = job.trains and #job.trains or nil } or nil
end

-- When the last ask was answered, and for which surface, is kept in storage, the same on every peer.
function M.trains(cmd)
  local c = puppet.get()
  local surface = surface_of(cmd, c)
  M.watch_radars(surface)  -- from the command itself, not behind the limit below
  local s = storage.f3d
  if s.mtr_si == surface.index and game.tick - (s.mtr_ask or -TR.TRAIN_ASK_TICKS) < TR.TRAIN_ASK_TICKS then
    return
  end
  s.mtr_ask = game.tick
  s.mtr_si = surface.index
  if perf.on("map_trains_slice") then
    local job = TR.jobs[s]
    -- (One that hasn't moved for TRAIN_STALE_TICKS, the map's step not running without a character, starts again.)
    if job and job.si == surface.index and game.tick - job.asked < TR.TRAIN_STALE_TICKS then
      return
    end
    TR.seq = TR.seq + 1
    TR.jobs[s] = { id = TR.seq, si = surface.index, asked = game.tick, parts = {}, current = {} }
    return
  end
  local force = c and c.force or game.forces.player
  local ok, list = pcall(function() return game.train_manager.get_trains({ surface = surface, force = force }) end)
  local radars, covered_set = radar_coverage(surface, force)
  local near = c and c.valid and c.surface == surface and c.position or nil
  local acc = { parts = {}, current = {} }
  for _, train in pairs(ok and list or {}) do
    for _, car in pairs(train.carriages) do
      add_carriage(acc, car, surface, force, covered_set, near)
    end
  end
  acc.vehicles = map_vehicles(surface, force, covered_set, near)
  send_trains(surface, radars, acc)
end

-- The map's logistic networks layer (H13): Factorio's map draws every roboport's logistic and
-- construction area on the surface, not only the ones in the charts the client happened to load,
-- and the client counts the ground in their construction areas as seen (roboport_sees).
-- {si?, q}: the client asks every few seconds while a map or the remote view needs them, and gets
-- `mrp` {si, q, part, last, l: [x, y, logistic radius, construction radius, ...]} (all 1/256 tile),
-- the force's roboports from its logistic networks' cells (no entity search), ROBOPORT_PART to a
-- part, `last` 1 on the final one. Cells are read in slices under the work budget
-- (storage.f3d.map_rp is the job: which network and cell is next). An ask for another surface while
-- one is listed waits for it (map_rp_next); asks for the same surface within ROBOPORT_ASK_TICKS of
-- the last are ignored.
-- A request id or surface index from a packet: a whole number, 0 for anything else (NaN, huge).
local function small_int(v)
  v = tonumber(v)
  if v and v == v and v > -2147483648 and v < 2147483648 then
    return math.floor(v)
  end
  return 0
end

local RP_CFG = {
  PART = 500,
  ASK_TICKS = 60,
  SHARE = 0.3,
  CELLS_PER_UNIT = 4, -- a cell's owner, position and two radii: a few API reads
}

local function start_roboports(si, q)
  map_inval.clear_rp_cell_cache()
  storage.f3d.map_rp = { si = si, q = q, net = 1, cell = 1, part = 0, l = {}, started = game.tick }
end

function M.roboports(cmd)
  local s = storage.f3d
  local surface = surface_of(cmd, puppet.get())
  local q = small_int(cmd.q)
  local job = s.map_rp
  if job and not job.done then
    if job.si ~= surface.index then
      s.map_rp_next = { si = surface.index, q = q }
    end
    return
  end
  if job and job.si == surface.index and game.tick - job.started < RP_CFG.ASK_TICKS then
    return
  end
  start_roboports(surface.index, q)
end

local function send_roboports(job, last)
  job.part = job.part + 1
  transport.send_now({ t = "mrp", si = job.si, q = job.q, part = job.part, last = last and 1 or 0, l = job.l })
  job.l = {}
end

local function roboports_step(force)
  local s = storage.f3d
  local job = s.map_rp
  if job and job.done and s.map_rp_next then
    local nxt = s.map_rp_next
    s.map_rp_next = nil
    start_roboports(nxt.si, nxt.q)
    job = s.map_rp
  end
  if not job or job.done then
    return
  end
  local surface = game.get_surface(job.si)
  if not (surface and surface.valid) then
    s.map_rp = nil
    map_inval.clear_rp_cell_cache()
    return
  end
  local nets = (force.logistic_networks or {})[surface.name] or {}
  while true do
    local net = nets[job.net]
    if not net then
      send_roboports(job, true)
      job.done = true
      map_inval.clear_rp_cell_cache()
      return
    end
    -- net.cells makes a table of every cell each time it is read: kept within the tick under map_inval_034.
    local cells = map_inval.get_net_cells(job, force, net)
    local count = math.max(0, math.min(#cells - job.cell + 1, budget.slice(25) * RP_CFG.CELLS_PER_UNIT))
    local price = 1 + math.ceil(count / RP_CFG.CELLS_PER_UNIT) + math.floor(#cells / (8 * RP_CFG.CELLS_PER_UNIT))
    if not budget.can(price, "roboports", RP_CFG.SHARE) then
      return
    end
    budget.spend(price, "roboports")
    for i = job.cell, job.cell + count - 1 do
      local cell = cells[i]
      if cell and not cell.valid then
        map_inval.clear_rp_cell_cache()
      end
      local owner = cell and cell.valid and cell.owner
      if owner and owner.valid and owner.type == "roboport" then
        local lr, cr = tonumber(cell.logistic_radius), tonumber(cell.construction_radius)
        if not (lr and cr) then
          local r = radius(owner.prototype, "roboport") or { 0, 0 }
          lr, cr = lr or r[1], cr or r[2]
        end
        local p = owner.position
        local l = job.l
        local n = #l
        l[n + 1] = world.fixed(p.x)
        l[n + 2] = world.fixed(p.y)
        l[n + 3] = world.fixed(lr)
        l[n + 4] = world.fixed(cr)
        if n + 4 >= RP_CFG.PART * 4 then
          send_roboports(job, false)
        end
      end
    end
    job.cell = job.cell + count
    if job.cell > #cells then
      job.net, job.cell = job.net + 1, 1
      map_inval.clear_rp_cell_cache()
    end
  end
end

function M.roboport_queue()
  local s = storage.f3d
  local job = s and s.map_rp
  return ((job and not job.done) and 1 or 0) + ((s and s.map_rp_next) and 1 or 0)
end
budget.register_queue("roboports", M.roboport_queue)

-- {si, q}: where the map view centres on switching to a planet (H23), the force's cargo landing pad
-- there (the lowest unit number if there are several): `lpad` {si, q, x?, y?} (1/256 tile), without
-- x, y when the surface has none. The pads come from the radars' scan of that surface (started now
-- if it hasn't been), so the answer waits until a pad is found or the scan is done (at most
-- LPAD_WAIT_TICKS).
local LPAD_WAIT_TICKS = 600

function M.landing_pad(cmd)
  local si = small_int(cmd.si)
  local surface = si > 0 and game.get_surface(si) or nil
  local q = small_int(cmd.q)
  if not (surface and surface.valid) then
    transport.send_now({ t = "lpad", si = si, q = q })
    return
  end
  radar_registry(surface)
  storage.f3d.lpad_wait = { si = si, q = q, tick = game.tick }
end

local function answer_landing_pad(force)
  local s = storage.f3d
  local wait = s.lpad_wait
  if not wait then
    return
  end
  local surface = game.get_surface(wait.si)
  if not (surface and surface.valid) then
    s.lpad_wait = nil
    transport.send_now({ t = "lpad", si = wait.si, q = wait.q })
    return
  end
  local reg = radar_registry(surface)
  local best
  for unit, pad in pairs(reg.pads) do
    if not pad.valid then
      reg.pads[unit] = nil
    elseif pad.force == force and (not best or unit < best.unit_number) then
      best = pad
    end
  end
  if not (best or reg.done or game.tick - wait.tick >= LPAD_WAIT_TICKS) then
    return
  end
  s.lpad_wait = nil
  local msg = { t = "lpad", si = wait.si, q = wait.q }
  if best then
    msg.x, msg.y = world.fixed(best.position.x), world.fixed(best.position.y)
  end
  transport.send_now(msg)
end

-- {id}: removes that tag.
function M.remove_tag(cmd)
  local c = puppet.get()
  local id = tonumber(cmd.id)
  if not (c and id) then
    return
  end
  for _, tag in pairs(c.force.find_chart_tags(surface_of(cmd, c))) do
    if tag.tag_number == id then
      tag.destroy()
    end
  end
  state().tags_dirty = true
end

-- {id, x, y (fixed), si?}: M5, Factorio's move-tag (a tag dragged on the map) puts that tag at (x, y), its
-- text, icon and last user kept. 2.0.68 made LuaCustomChartTag.position writable (2.1.24 has it); where
-- writing it fails, the tag is made again there with the same text, icon and last user and the old one
-- destroyed. Only onto charted ground, as a new tag.
function M.move_tag(cmd)
  local c = puppet.get()
  local id, x, y = tonumber(cmd.id), tonumber(cmd.x), tonumber(cmd.y)
  if not (c and id and x and y and x == x and y == y) then
    return
  end
  local surface = surface_of(cmd, c)
  local at = { x = x / 256, y = y / 256 }
  for _, tag in pairs(c.force.find_chart_tags(surface)) do
    if tag.valid and tag.tag_number == id then
      if not charted(surface, c.force, math.floor(at.x / CHUNK), math.floor(at.y / CHUNK)) then
        puppet.message("Can't put a tag there (not charted yet?)")
      elseif not pcall(function() tag.position = at end) then
        local spec = { position = at, text = tag.text }
        if tag.icon then
          spec.icon = tag.icon
        end
        local okl, user = pcall(function() return tag.last_user end)
        if okl and user then
          spec.last_user = user
        end
        local made = c.force.add_chart_tag(surface, spec)
        if made then
          tag.destroy()
        else
          puppet.message("Can't put a tag there (not charted yet?)")
        end
      end
      break
    end
  end
  state().tags_dirty = true
end

---------------------------------------------------------------------------------------------

local function run_map_step(fn, force)
  local ok, err = pcall(fn, force)
  if not ok then
    storage.f3d.map_rp, storage.f3d.map_rp_next, storage.f3d.lpad_wait = nil, nil, nil
    map_inval.clear_rp_cell_cache()
    transport.send_now({ t = "msg", text = "Map error: " .. tostring(err) })
  end
end

function M.tick()
  map_inval.sync_perf_if_needed()
  local m = storage.f3d.map
  local c = puppet.get()
  if not c then
    return
  end
  local s = storage.f3d
  local cp = c.position
  local tx, ty = math.floor(cp.x), math.floor(cp.y)
  local entered = false  -- another chunk
  if s.map_px ~= nil and (s.map_px ~= tx or s.map_py ~= ty) then
    s.map_move_t = game.tick
    entered = math.floor(s.map_px / CHUNK) ~= math.floor(tx / CHUNK) or math.floor(s.map_py / CHUNK) ~= math.floor(ty / CHUNK)
  end
  s.map_px, s.map_py = tx, ty
  if entered or game.tick % CHART_INTERVAL == 0 then
    chart_round(c)
  end
  explorers_step(c.force)
  teams.tick()
  if game.tick % SURFACES_INTERVAL == 0 then
    send_surfaces(c.force, false)
  end
  send_view_coverage(c)
  do
    local ok, err = pcall(trains_step, c)
    if not ok then
      TR.jobs[storage.f3d] = nil
      log("[factorio-3d-bridge] map trains: " .. tostring(err))
    end
  end
  local o34 = map_inval.map034()
  if not o34 or (s.map_rp and not s.map_rp.done) or s.map_rp_next then
    run_map_step(roboports_step, c.force)
  end
  if not o34 or s.lpad_wait then
    run_map_step(answer_landing_pad, c.force)
  end
  do
    -- M4: the map search's squares (map_search.lua).
    local ok, err = pcall(map_search.tick, c.force)
    if not ok then
      storage.f3d.msearch = nil
      transport.send_now({ t = "msg", text = "Map error: " .. tostring(err) })
    end
  end
  -- Radars still being looked for on any surface (the shown surface's, and those asked about:
  -- M.watch_radars, M.landing_pad).
  radar_registry(world.surface())
  local prune = game.tick % RADAR.PRUNE_TICKS == 0
  for si, reg in pairs(storage.f3d_radars) do
    if prune then
      prune_radars(reg)
    end
    if not reg.done or game.tick - (reg.done_tick or 0) >= RADAR.RESCAN_TICKS then
      local surface = game.get_surface(si)
      if surface and surface.valid then
        local tp = profile.start()
        scan_radars(surface)
        profile.stop("map.radars", tp)
      else
        storage.f3d_radars[si] = nil
      end
    end
  end
  if not m then
    return
  end
  local surface = (m.si and game.get_surface(m.si)) or (c and c.valid and c.surface) or world.surface()
  if m.tags_dirty then
    m.tags_dirty = nil
    local ok, err = pcall(send_tags, surface)
    if not ok then
      transport.send_now({ t = "msg", text = "Map error: " .. tostring(err) })
    end
  end
  local cap_on = perf.on("map_chart_cap")
  local moving = cap_on and ((s.map_move_t and (game.tick - s.map_move_t) <= MAP_SLICE.WALK_HOLD_TICKS) or rate.level() >= 1)
  local share = moving and MAP_SLICE.SHARE_WALK or MAP_SLICE.SHARE
  local chart_limit = moving and MAP_SLICE.CHARTS_WALK or MAP_SLICE.CHARTS_PER_TICK
  local charts_done = 0
  local force = c.force
  while true do
    if not m.job then
      local entry = m.queue[m.head]
      if not entry then
        m.queue, m.head = {}, 1
        return
      end
      m.head = m.head + 1 -- (it stays in the list: `#` of one with its front taken out says 0)
      m.job = { cx = entry[1], cy = entry[2], step = -1, started = game.tick }
    end
    local price = job_price(m.job, m.res, surface.index, force.name)
    if not budget.can(price, "map", share) then
      return
    end
    budget.spend(price, "map")
    -- This runs in on_tick, where an error would stop the game: report it and drop the request.
    -- (Timed by step: map.count the entity count, map.tiles, map.strip the entities of a strip of rows
    -- and, on the last strip, the overlay and the send.)
    local step = m.job.step
    local tp = profile.start()
    local ok, err = pcall(chart_step, surface, force, m)
    profile.stop(step < 0 and "map.count" or step == 0 and "map.tiles" or "map.strip", tp)
    if not ok then
      m.queue, m.head, m.job = {}, 1, nil
      transport.send_now({ t = "msg", text = "Map error: " .. tostring(err) })
      return
    end
    if cap_on and not m.job then
      charts_done = charts_done + 1
      if charts_done >= chart_limit then
        return
      end
    end
  end
end

-- Chunks still to chart (the one being charted counts).
function M.chart_queue()
  local m = storage.f3d.map
  if not m then
    return 0
  end
  return #m.queue - m.head + 1 + (m.job and 1 or 0)
end
budget.register_queue("map", M.chart_queue)

return M
