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
local map_search = require("scripts.map_search")

local M = {}

-- What was sent, since loading (tests): `same` answers (chart_same).
M.counts = { same = 0 }

local CHUNK = 32
local MAX_CHUNKS = 1024        -- per request; the nearest to its centre are kept
local CHART_INTERVAL = 120
local CHART_RADIUS = 96        -- tiles charted around a player-less character
local RESOLUTIONS = { 2, 4, 8, 16, 32 } -- tiles per pixel

-- Factorio's own chart colours (core/prototypes/utility-constants.lua, `chart`) for entities
-- whose prototype has no map colour.
local DEFAULT_FRIENDLY = { 0, 97, 145 }
local DEFAULT_ENEMY = { 255, 26, 26 }
local GHOST = { 145, 97, 145 }
local TREE = { 48, 99, 48 }
local FRIENDLY_BY_TYPE = {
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
}

-- Drawing order: a pixel shows the highest layer covering it.
local LAYER_ORE, LAYER_NATURE, LAYER_BUILDING = 1, 2, 3
local NATURE = { tree = true, ["simple-entity"] = true, cliff = true, fish = true, plant = true }

local function rgb(color)
  if not color then
    return nil
  end
  local r, g, b = color.r or color[1] or 0, color.g or color[2] or 0, color.b or color[3] or 0
  local scale = (r > 1 or g > 1 or b > 1) and 1 or 255
  return { math.floor(r * scale + 0.5), math.floor(g * scale + 0.5), math.floor(b * scale + 0.5) }
end

local function not_on_map(proto)
  local ok, flags = pcall(function() return proto.flags end)
  return ok and type(flags) == "table" and flags["not-on-map"] == true
end

-- Derived only from prototypes (see registry.lua): name .. "|" .. side -> {colour, layer} or false.
local styles = {}
local tile_colours = {}

-- side: "own" (the character's force), "neutral" or "enemy".
local function style(e, side)
  local key = e.name .. "|" .. side
  local s = styles[key]
  if s ~= nil then
    return s
  end
  local proto = e.prototype
  local t = e.type
  local colour
  if t == "entity-ghost" then
    colour = GHOST
  elseif not not_on_map(proto) then
    if side == "own" then
      colour = rgb(proto.friendly_map_color) or rgb(proto.map_color) or FRIENDLY_BY_TYPE[t] or DEFAULT_FRIENDLY
    elseif side == "enemy" then
      colour = rgb(proto.enemy_map_color) or rgb(proto.map_color) or DEFAULT_ENEMY
    else
      colour = rgb(proto.map_color) or (t == "tree" and TREE or nil)
    end
  end
  local layer = t == "resource" and LAYER_ORE or (NATURE[t] and LAYER_NATURE or LAYER_BUILDING)
  s = colour and { colour, layer } or false
  styles[key] = s
  return s
end

local function tile_colour(name)
  local c = tile_colours[name]
  if not c then
    c = rgb(prototypes.tile[name].map_color) or { 0, 0, 0 }
    tile_colours[name] = c
  end
  return c
end

-- storage.f3d.explored[surface index][cx][cy] = true: chunks the bridge's character has charted
-- around itself. Kept across clients, like the game's own chart.
local function explore(c)
  local s = storage.f3d
  s.explored = s.explored or {}
  local surface = c.surface
  local seen = s.explored[surface.index] or {}
  s.explored[surface.index] = seen
  local p = c.position
  local r = CHART_RADIUS / CHUNK
  local cx0, cy0 = math.floor(p.x / CHUNK), math.floor(p.y / CHUNK)
  for cx = cx0 - r, cx0 + r do
    for cy = cy0 - r, cy0 + r do
      if surface.is_chunk_generated({ cx, cy }) then
        seen[cx] = seen[cx] or {}
        seen[cx][cy] = true
      end
    end
  end
end

local function charted(surface, force, cx, cy)
  if force.is_chunk_charted(surface, { cx, cy }) then
    return true
  end
  -- A force sees all of its own platforms (a headless server never charts them: 2.1.23), as far as
  -- they are generated: an ungenerated chunk's tiles are invalid, which stopped the map (F6).
  local ok, platform = pcall(function() return surface.platform end)
  if ok and platform and platform.valid and platform.force == force then
    return surface.is_chunk_generated({ cx, cy })
  end
  local seen = storage.f3d.explored and storage.f3d.explored[surface.index]
  return seen ~= nil and seen[cx] ~= nil and seen[cx][cy] == true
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
-- centres on when it switches to a planet (H23).
local SCANNED = { "radar", "cargo-landing-pad" }
local RADAR_REGION = 4 * CHUNK
local RADAR_REGION_PRICE = 32       -- units for one square (16 chunks; ~0.4 ms on a busy base)
local RADAR_SHARE = 0.3
local RADAR_RESCAN_TICKS = 36000
local RADAR_PRUNE_TICKS = 600    -- how often gone radars and pads leave the lists

local function radar_registry(surface)
  storage.f3d_radars = storage.f3d_radars or {}
  local reg = storage.f3d_radars[surface.index]
  if not reg then
    reg = { list = {}, pads = {}, ring = 0, i = 0, empty = true, done = false }
    storage.f3d_radars[surface.index] = reg
  elseif not reg.pads then
    -- Kept from before the scan also looked for landing pads: scan again.
    reg.pads, reg.done, reg.ring, reg.i, reg.empty = {}, false, 0, 0, true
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
    if game.tick - (reg.done_tick or 0) < RADAR_RESCAN_TICKS then
      return
    end
    reg.done, reg.ring, reg.i, reg.empty = false, 0, 0, true
  end
  while budget.can(RADAR_REGION_PRICE, "radars", RADAR_SHARE) do
    budget.spend(RADAR_REGION_PRICE, "radars")
    local rx, ry = ring_square(reg.ring, reg.i)
    local area = { { rx * RADAR_REGION, ry * RADAR_REGION }, { (rx + 1) * RADAR_REGION, (ry + 1) * RADAR_REGION } }
    if surface.count_entities_filtered({ area = area, limit = 1 }) > 0 then
      reg.empty = false
      for _, r in pairs(surface.find_entities_filtered({ area = area, type = SCANNED })) do
        if r.unit_number then
          if r.type == "radar" then
            reg.list[r.unit_number] = r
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
  if not (entity and entity.valid and entity.unit_number) then
    return
  end
  local reg = storage.f3d_radars and storage.f3d_radars[entity.surface.index]
  if reg and entity.type == "radar" then
    reg.list[entity.unit_number] = entity
  elseif reg and reg.pads and entity.type == "cargo-landing-pad" then
    reg.pads[entity.unit_number] = entity
  end
end
tracker.listeners[#tracker.listeners + 1] = radar_touched

-- The force's radars on the surface, as far as they are known (valid ones). Read only: it is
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
  return out
end

-- How many chunks round itself a radar keeps revealed: its prototype's, the same on every peer.
local reveal_of_proto = {}
local function reveal_of(r)
  local d = reveal_of_proto[r.name]
  if not d then
    local okd, v = pcall(function() return r.prototype.max_distance_of_nearby_sector_revealed end)
    d = okd and tonumber(v) or 3
    reveal_of_proto[r.name] = d
  end
  return d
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
end

-- Starts (or keeps) the look for a surface's radars, which M.tick then carries on. Only from
-- commands and events: M.covered and radar_coverage only read the lists.
function M.watch_radars(surface)
  if surface and surface.valid then
    radar_registry(surface)
  end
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
local ROBOPORT_SEEN_TICKS = 60
local rp_seen = {}  -- "si,force,cx,cy" -> {seen, until}
local rp_seen_count = 0
local rp_lookups = 0     -- roboport_sees calls made (the map trains' job prices them)

local function roboport_seen(surface, force, cx, cy)
  local key = surface.index .. "," .. force.name .. "," .. cx .. "," .. cy
  local hit = rp_seen[key]
  if hit and game.tick < hit[2] then
    return hit[1]
  end
  if not hit then
    if rp_seen_count >= 8192 then
      rp_seen, rp_seen_count = {}, 0
    end
    rp_seen_count = rp_seen_count + 1
  end
  rp_lookups = rp_lookups + 1
  local seen = roboport_sees(surface, force, cx, cy)
  rp_seen[key] = { seen, game.tick + ROBOPORT_SEEN_TICKS + (cx * 7 + cy * 13) % ROBOPORT_SEEN_TICKS }
  return seen
end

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
  local working, low = defines.entity_status.working, defines.entity_status.low_power
  for _, r in pairs(radars_of(surface, force)) do
    local status = r.status
    if status == working or status == low then
      local d = reveal_of(r)
      if math.abs(math.floor(r.position.x / CHUNK) - cx) <= d and math.abs(math.floor(r.position.y / CHUNK) - cy) <= d then
        return true
      end
    end
  end
  return roboport_sees(surface, force, cx, cy)
end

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
end

---------------------------------------------------------------------------------------------
-- Map view layers: what Factorio's map view switches show over the chart (electric networks,
-- logistic networks, turret coverage, train stop names, rail signal states, recipe icons, worker
-- robots), sent with each chunk's chart.

local MAX_OVERLAY = 400 -- per chunk
local TURRET_TYPES = { ["ammo-turret"] = true, ["electric-turret"] = true, ["fluid-turret"] = true }
local SIGNAL_TYPES = { ["rail-signal"] = true, ["rail-chain-signal"] = true }
local ROBOT_TYPES = { "construction-robot", "logistic-robot" }
local OVERLAY_TYPES = {
  "electric-pole", "ammo-turret", "electric-turret", "fluid-turret",
  "roboport", "train-stop", "rail-signal", "rail-chain-signal",
  "assembling-machine", "furnace",
}
M.ROBOT_TYPES = ROBOT_TYPES
-- fn(surface, force name, x0, y0, x1, y1) -> the force's robots in that box, or nil when it can't say
-- (movers.lua sets it: the movers its last search found, where the search covered the box).
M.robots_in = nil

-- Derived only from prototypes: name -> radius (or {logistic, construction}), false for none.
local radii = {}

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
  local r = radii[proto.name]
  if r ~= nil then
    return r
  end
  if t == "electric-pole" then
    r = first_number(proto, {
      function(p) return p.get_supply_area_distance() end,
      function(p) return p.supply_area_distance end,
    })
  elseif TURRET_TYPES[t] then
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
  end
  radii[proto.name] = r or false
  return radii[proto.name]
end

local function rounded(v)
  return math.floor(v * 100 + 0.5) / 100
end

-- [[kind, x, y (fixed), ...], ...] for the chunk at x0, y0: "e" pole and supply radius, "w" a copper
-- wire from a pole to x2, y2, "t" turret
-- and range, "l" roboport and logistic and construction radius, "s" train stop, name and state (0,
-- 1 disabled, 2 full), "g" rail signal and state (defines.signal_state; a chain signal's
-- defines.chain_signal_state after it), "c" machine and recipe, "b" worker robot.
-- Adds what stays put to `out`, and the signals and stops ({entity, x, y}) whose state is read when
-- it is sent to `signals`, for entities whose centre lies in the chunk's rows ya..yb (a chart is read in
-- strips, and an entity across two strips is found in both).
local function overlay(found, own, x0, y0, ya, yb, out, signals)
  local function inside(p)
    return p.x >= x0 and p.x < x0 + CHUNK and p.y >= ya and p.y < yb
  end
  for _, e in pairs(found) do
    if #out + #signals >= MAX_OVERLAY then
      break
    end
    if e.force.name == own and inside(e.position) then
      local t = e.type
      local x, y = world.fixed(e.position.x), world.fixed(e.position.y)
      if t == "electric-pole" or TURRET_TYPES[t] then
        local r = radius(e.prototype, t)
        if r then
          out[#out + 1] = { t == "electric-pole" and "e" or "t", x, y, rounded(r) }
        end
        if t == "electric-pole" then
          -- Its copper wires, each once (from the pole with the lower unit number).
          local ok, connector = pcall(e.get_wire_connector, defines.wire_connector_id.pole_copper, false)
          for _, c in pairs(ok and connector and connector.connections or {}) do
            local other = c.target.owner
            if other.unit_number and e.unit_number and other.unit_number > e.unit_number and #out < MAX_OVERLAY then
              out[#out + 1] = { "w", x, y, world.fixed(other.position.x), world.fixed(other.position.y) }
            end
          end
        end
      elseif t == "roboport" then
        local r = radius(e.prototype, t)
        if r then
          out[#out + 1] = { "l", x, y, rounded(r[1]), rounded(r[2]) }
        end
      elseif t == "train-stop" or SIGNAL_TYPES[t] then
        -- (A stop's name and whether it is disabled or full change without an event, as a signal's state.)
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
local NO_STOP_LIMIT = 4294967295 -- how 2.1 reads a stop without a limit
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
    return limit ~= nil and limit < NO_STOP_LIMIT and e.trains_count >= limit
  end)
  return (okf and full) and 2 or 0
end

-- The overlay as sent: what stays put, the signals' states and stops now, and the robots there now.
local function live_overlay(surface, own, x0, y0, fixed_part, signals)
  local out = {}
  for i, row in ipairs(fixed_part) do
    out[i] = row
  end
  for _, sig in ipairs(signals) do
    if #out >= MAX_OVERLAY then
      break
    end
    local e = sig[1]
    if e.valid and e.type == "train-stop" then
      out[#out + 1] = { "s", sig[2], sig[3], e.backer_name or "", stop_state(e) }
    elseif e.valid then
      local ok, state = pcall(function() return e.signal_state end)
      local row = { "g", sig[2], sig[3], ok and state or 0 }
      if e.type == "rail-chain-signal" then
        -- A chain signal's colour is its chain state (blue while some exits are free).
        local okc, chain = pcall(function() return e.chain_signal_state end)
        row[5] = okc and chain or 0
      end
      out[#out + 1] = row
    end
  end
  if #out < MAX_OVERLAY then
    -- (From the movers' last search where it covers the chunk (M.robots_in, set by movers.lua): a
    -- search of the chunk for every chunk asked for was the other half of a refresh's cost.)
    local robots = M.robots_in and M.robots_in(surface, own, x0, y0, x0 + CHUNK, y0 + CHUNK)
      or surface.find_entities_filtered({
        area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } }, type = ROBOT_TYPES, force = own, limit = MAX_OVERLAY - #out,
      })
    for _, e in pairs(robots) do
      if #out >= MAX_OVERLAY then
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
local chart_cache = {}  -- "si,cx,cy,res" -> {tick, count, own, pal, px, ov, signals}
local chart_cached = 0

local function chart_key(si, cx, cy, res)
  return si .. "," .. cx .. "," .. cy .. "," .. res
end

-- Something was built, mined, rotated or destroyed: its chunk's charts are made again.
-- A chunk's entity count as its chart found it, by chart key, in storage.f3d_charts (every client's,
-- like storage.f3d_radars): {tick, count, force name}. A chart younger than M.chart_trust ticks of a
-- chunk nothing was built, mined, rotated or destroyed in since (tracker.listeners forget it) is
-- trusted and its count not read again: the count was most of what a minimap refresh cost
-- (count_entities_filtered over every chunk asked for, a thousand a request, 1 ms a tick at
-- -62,-26: the perfbridge2 round). From storage, so every peer prices and slices the job alike.
-- (A field for tests: 0 counts every time, as before.)
M.chart_trust = 1200

local function trusted_count(key, own)
  local c = storage.f3d_charts and storage.f3d_charts[key]
  if c and c[3] == own and game.tick - c[1] < M.chart_trust then
    return c[2]
  end
  return nil
end

local function remember_count(key, own, count)
  local charts = storage.f3d_charts
  if not charts then
    charts = { n = 0 }
    storage.f3d_charts = charts
  end
  if not charts[key] then
    charts.n = (charts.n or 0) + 1
    if charts.n > CHART_CACHE_MAX then
      -- (Emptied rather than pruned: a request's chunks are counted again, once.)
      charts = { n = 1 }
      storage.f3d_charts = charts
    end
  end
  charts[key] = { game.tick, count, own }
end

local function chunk_touched(entity)
  if not (entity and entity.valid) then
    return
  end
  local p, si = entity.position, entity.surface.index
  local cx, cy = math.floor(p.x / CHUNK), math.floor(p.y / CHUNK)
  local charts = storage.f3d_charts
  for _, res in ipairs(RESOLUTIONS) do
    local key = chart_key(si, cx, cy, res)
    if chart_cache[key] then
      chart_cache[key] = nil
      chart_cached = chart_cached - 1
    end
    if charts and charts[key] then
      charts[key] = nil
    end
  end
end
tracker.listeners[#tracker.listeners + 1] = chunk_touched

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
local MAP_SHARE = 0.6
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
local function job_price(job, res)
  if job.step < 0 then
    return 2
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
-- change count (world.rev: every build, mine, rotation, death and tile change there), its entity count and the
-- resolution. A client that holds pictures names their stamps in its request (`map` h), and a chunk whose stamp
-- is still the same is answered with `same` (the live parts only: pollution, signals, robots) instead of the
-- picture again; the cache keeps a picture until something touched the chunk or its count changed, not
-- CHART_KEEP_TICKS, so the job finds it and reads nothing. The minimap asks for its whole area every few
-- seconds: the picture remade every 30 s and sent again was most of what it cost.
local RES_INDEX = { [2] = 0, [4] = 1, [8] = 2, [16] = 3, [32] = 4 }

local function stamp_of(si, cx, cy, count, res)
  local rv = world.rev(si, cx .. "," .. cy)
  if rv >= 1073741824 or count >= 1048576 then
    return nil -- (past what a double holds exactly)
  end
  return (rv * 1048576 + count) * 8 + (RES_INDEX[res] or 0)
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

local function send_chart(surface, own, cx, cy, n, hit, st)
  local msg = { t = "chart", cx = cx, cy = cy, n = n, pal = hit.pal, px = hit.px, si = surface.index, st = st }
  live_parts(msg, surface, own, cx, cy, hit)
  transport.send_now(msg)
end

-- One slice of the job in m.job; clears m.job when the chart is sent.
local function chart_step(surface, force, m)
  local job, res = m.job, m.res
  local cx, cy = job.cx, job.cy
  local n = CHUNK / res
  local x0, y0 = cx * CHUNK, cy * CHUNK
  local own = force.name
  local area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } }
  local key = chart_key(surface.index, cx, cy, res)
  local id = key .. "@" .. job.started
  if job.step < 0 then
    if not charted(surface, force, cx, cy) then
      transport.send_now({ t = "chart", cx = cx, cy = cy, n = 0, si = surface.index })
      m.job = nil
      return
    end
    local trusted = trusted_count(key, own)
    if trusted then
      job.count = trusted
    else
      job.count = surface.count_entities_filtered({ area = area, type = registry.excluded_types(), invert = true })
      remember_count(key, own, job.count)
    end
    -- (chart_same: the client's picture is still this one: the live parts alone, sent at the job's end. The job
    -- still walks its slices, priced the same, reading nothing where chart_cache has the picture: its place in
    -- storage must not depend on that module-local cache, which a peer that loaded since hasn't got.)
    job.st = perf.on("chart_same") and stamp_of(surface.index, cx, cy, job.count, res) or nil
    local have = m.have and m.have[cx .. "," .. cy]
    job.same = job.st ~= nil and have == job.st or nil
    job.strips = strips_for(job.count)
    job.step = 0
    return
  end
  local port = storage.f3d.client and storage.f3d.client.port or 0
  local sc = scratches[port]
  if job.step == 0 then
    local hit = chart_cache[key]
    if hit and hit.count == job.count and hit.own == own and (job.st or game.tick - hit.tick < CHART_KEEP_TICKS) then
      scratches[port] = { id = id, cached = hit }
    elseif job.same then
      scratches[port] = { id = id, same_only = true, ov = {}, signals = {} }
    else
      sc = { id = id, pal = {}, index = {}, px = {}, layers = {}, ov = {}, signals = {} }
      local half = math.floor(res / 2)
      for py = 0, n - 1 do
        for pxx = 0, n - 1 do
          local tile = surface.get_tile(x0 + pxx * res + half, y0 + py * res + half)
          sc.px[py * n + pxx + 1] = colour_index(sc, tile_colour(tile.name))
          sc.layers[py * n + pxx + 1] = 0
        end
      end
      scratches[port] = sc
    end
    job.step = 1
    return
  end
  -- A strip of rows. Without the job's scratch (the game was loaded part way) nothing is read and
  -- nothing sent; the client asks again.
  if sc and sc.id == id and not sc.cached then
    local h = CHUNK / job.strips
    local ya = y0 + (job.step - 1) * h
    local yb = ya + h
    if sc.same_only then
      local found = surface.find_entities_filtered({
        area = { { x0, ya }, { x0 + CHUNK, yb } },
        type = OVERLAY_TYPES,
        force = own,
      })
      overlay(found, own, x0, y0, ya, yb, sc.ov, sc.signals)
    else
      local found = surface.find_entities_filtered({ area = { { x0, ya }, { x0 + CHUNK, yb } },
        type = registry.excluded_types(), invert = true })
      for _, e in pairs(found) do
        local f = e.force.name
        local st = style(e, f == own and "own" or (f == "neutral" and "neutral" or "enemy"))
        if st then
          local box = e.bounding_box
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
      end
      overlay(found, own, x0, y0, ya, yb, sc.ov, sc.signals)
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
  if sc.same_only then
    local st = job.st and stamp_of(surface.index, cx, cy, job.count, m.res) == job.st and job.st or nil
    if st and job.same then
      local msg = { t = "chart", cx = cx, cy = cy, si = surface.index, same = st }
      live_parts(msg, surface, own, cx, cy, sc)
      transport.send_now(msg)
      M.counts.same = M.counts.same + 1
    end
    return
  end
  local hit = sc.cached
  if not hit then
    if not chart_cache[key] then
      if chart_cached >= CHART_CACHE_MAX then
        chart_cache, chart_cached = {}, 0
      end
      chart_cached = chart_cached + 1
    end
    hit = { tick = game.tick, count = job.count, own = own, pal = sc.pal, px = sc.px, ov = sc.ov, signals = sc.signals }
    chart_cache[key] = hit
  end
  -- (A stamp only when nothing changed in the chunk since the job began: the picture may predate it.)
  local st = job.st and stamp_of(surface.index, cx, cy, job.count, m.res) == job.st and job.st or nil
  if st and job.same then
    local msg = { t = "chart", cx = cx, cy = cy, si = surface.index, same = st }
    live_parts(msg, surface, own, cx, cy, hit)
    transport.send_now(msg)
    M.counts.same = M.counts.same + 1
    return
  end
  send_chart(surface, own, cx, cy, n, hit, st)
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

-- [[index, name, planet ("" on a platform), platform name ("" on a planet), platform index (0)]].
-- Surfaces that are neither (a mod's, an editor's) come last with both "": Factorio's "Other".
local function surface_list(force)
  local out, others = {}, {}
  for _, surface in pairs(game.surfaces) do
    local okp, platform = pcall(function() return surface.platform end)
    local okq, planet = pcall(function() return surface.planet end)
    platform = okp and platform or nil
    planet = okq and planet or nil
    if platform and platform.valid and platform.force == force then
      out[#out + 1] = { surface.index, surface.name, "", platform.name, platform.index }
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

function M.register()
  script.on_event({
    defines.events.on_chart_tag_added,
    defines.events.on_chart_tag_modified,
    defines.events.on_chart_tag_removed,
  }, M.on_tags_changed)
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
  local queue = {}
  for cy = y1, y2 do
    for cx = x1, x2 do
      queue[#queue + 1] = { cx, cy, (cx - mx) ^ 2 + (cy - my) ^ 2 }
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
  local m = state()
  m.queue, m.head, m.res, m.job = queue, 1, res, nil
  -- `h`: [[cx, cy, stamp], ...], the pictures the client holds (chart_same), by chunk.
  m.have = nil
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
    m.have = n > 0 and have or nil
  end
  -- `si`: another surface's map (the map view's surface switcher); else the character's.
  local si = tonumber(cmd.si)
  m.si = si and game.get_surface(math.floor(si)) and math.floor(si) or nil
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
      tracker.removed(g)
      g.destroy()
      n = 1
      break
    end
  end
  transport.send_now({ t = "unghost", q = math.floor(tonumber(cmd.q) or 0), n = n })
end

-- Entities a click on the map never picks: ground, plants, ghosts and what has no window.
local PICK_SKIP = { resource = true, character = true, corpse = true, ["entity-ghost"] = true, ["tile-ghost"] = true,
  ["item-entity"] = true, ["item-request-proxy"] = true, tree = true, ["simple-entity"] = true, ["simple-entity-with-owner"] = true,
  cliff = true, fish = true, ["highlight-box"] = true, ["deconstructible-tile-proxy"] = true }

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
  local r = math.max(0.05, math.min(3, (tonumber(cmd.r) or 0) / 256))
  local surface = surface_of(cmd, c)
  local best, best_pri, best_d
  for _, e in pairs(surface.find_entities_filtered({ area = { { px - r, py - r }, { px + r, py + r } } })) do
    if e.valid and e.unit_number and not PICK_SKIP[e.type] and e.force == c.force then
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
  local msg = { t = "pick", q = math.floor(tonumber(cmd.q) or 0) }
  if best then
    msg.u = best.unit_number
    msg.p = registry.entity_id(best.name)
    msg.x = world.fixed(best.position.x)
    msg.y = world.fixed(best.position.y)
  end
  transport.send_now(msg)
end

-- {si?}: the trains on the map, which Factorio draws live where radars see them. The client asks
-- about once a second while its map view or minimap is open, and gets `mtr` {si, part, parts, l:
-- [x, y, orientation (1/1000 turn), length, width (1/256 tile), colour 0xRRGGBB, ...]}: one
-- carriage per six numbers, in parts small enough for a datagram. The first part also carries
-- `cov`: [cx, cy, d, ...], each working radar's chunk and how many chunks round it it keeps
-- revealed, so the map can dim what no radar covers (with the ground round the character).
local TRAIN_PART = 400
local TRAIN_ASK_TICKS = 20     -- more asks than this are ignored (a client can't make it busy)
local LOCO_COLOR = 0xEB1200    -- Factorio's default locomotive colour {0.92, 0.07, 0}
local WAGON_COLOR = 0x9A9A9A
local carriage_size = {}       -- prototype name -> {length, width}: prototypes only
local COVERAGE_TICKS = 60      -- the radars' statuses are read at most this often (only what is sent)
local coverage = { tick = -COVERAGE_TICKS }
local coverage_sets = { key = nil, set = nil }

-- The chunks a radar list ([cx, cy, d, ...]) covers ("cx,cy" -> true), made again only when the
-- list changed: worked out from the list alone, so the same on every peer.
local function coverage_set(si, list)
  local key = si .. ":" .. table.concat(list, ",")
  if coverage_sets.key == key then
    return coverage_sets.set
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
  coverage_sets.key, coverage_sets.set = key, set
  return set
end

-- [cx, cy, d, ...] for the force's working radars on the surface (as far as the scan has found
-- them), and a set of the chunks they cover ("cx,cy" -> true). Kept a second, which only suits what
-- is sent: a peer that loaded since has another second's statuses (or none). With `exact`, read
-- now, for what decides what goes in storage (belt items' rounds).
local function radar_coverage(surface, force, exact)
  if not exact and coverage.surface == surface.index and coverage.force == force.name
    and game.tick - coverage.tick < COVERAGE_TICKS then
    return coverage.list, coverage.set
  end
  local list = {}
  local working, low = defines.entity_status.working, defines.entity_status.low_power
  for _, r in pairs(radars_of(surface, force)) do
    local status = r.status
    if status == working or status == low then
      list[#list + 1] = math.floor(r.position.x / CHUNK)
      list[#list + 1] = math.floor(r.position.y / CHUNK)
      list[#list + 1] = reveal_of(r)
    end
  end
  local set = coverage_set(surface.index, list)
  if not exact then
    coverage = { tick = game.tick, surface = surface.index, force = force.name, list = list, set = set }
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
local VIEW_NEAR = (CHART_RADIUS + CHUNK / 2) ^ 2
local views = { [false] = { tick = -1 }, [true] = { tick = -1 } }

-- nil outside the remote view (everything is sent), else a function (x, y) -> whether that map
-- position is seen. Built once a tick per client, chunks memoised.
function M.view_filter(exact)
  local s = storage.f3d
  if not s.remote_view then
    return nil
  end
  exact = exact and true or false
  local view = views[exact]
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
        seen = dx * dx + dy * dy <= VIEW_NEAR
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

-- The entities of a list the remote view sees (all of them outside it); `exact` as view_filter.
function M.view_only(entities, exact)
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

local function size_of(car)
  local size = carriage_size[car.name]
  if not size then
    local box = car.prototype.collision_box
    size = { world.fixed(box.right_bottom.y - box.left_top.y), world.fixed(box.right_bottom.x - box.left_top.x) }
    carriage_size[car.name] = size
  end
  return size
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
  return car.type == "locomotive" and LOCO_COLOR or WAGON_COLOR
end

-- One carriage into a pass's numbers (`acc` {parts, current}) when it is seen: a working radar's chunk, the
-- character's charting radius, or a roboport's construction area.
local function add_carriage(acc, car, surface, force, covered_set, near)
  local p = car.position
  local cx, cy = math.floor(p.x / CHUNK), math.floor(p.y / CHUNK)
  local seen = covered_set[cx .. "," .. cy]
  if not seen and near then
    local dx, dy = near.x - p.x, near.y - p.y
    seen = dx * dx + dy * dy <= CHART_RADIUS * CHART_RADIUS
  end
  if not seen then
    seen = roboport_seen(surface, force, cx, cy)
  end
  if seen then
    local current = acc.current
    local size = size_of(car)
    local n = #current
    current[n + 1] = world.fixed(p.x)
    current[n + 2] = world.fixed(p.y)
    current[n + 3] = math.floor(car.orientation * 1000 + 0.5) % 1000
    current[n + 4] = size[1]
    current[n + 5] = size[2]
    current[n + 6] = colour_of(car)
    if n + 6 >= TRAIN_PART * 6 then
      acc.parts[#acc.parts + 1] = current
      acc.current = {}
    end
  end
end

-- A pass's `mtr` messages, in order (the first with `cov`, and `all` on a platform).
local function train_messages(surface, radars, acc)
  local parts = acc.parts
  if #acc.current > 0 or #parts == 0 then
    parts[#parts + 1] = acc.current
  end
  local okp, platform = pcall(function() return surface.platform end)
  local msgs = {}
  for i, l in ipairs(parts) do
    local msg = { t = "mtr", si = surface.index, part = i, parts = #parts, l = l }
    if i == 1 then
      msg.cov = radars
      -- A space platform is seen whole (as `cov` says with `all`); it has no radars to list.
      if okp and platform then
        msg.all = 1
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
local TRAIN_SHARE = 0.3
local TRAIN_LEAST = 24
local CAR_PRICE = 1
local LOOKUP_PRICE = 20
local TRAIN_STALE_TICKS = 600
-- A client's state -> its pass {id, si, asked, trains?, i, cars?, k, parts, current} (weak: a client gone takes it).
local mtr_jobs = setmetatable({}, { __mode = "k" })
local mtr_seq = 0

local function trains_step(c)
  local job = mtr_jobs[storage.f3d]
  if not job then
    return
  end
  local surface = game.get_surface(job.si)
  if not (surface and surface.valid) then
    mtr_jobs[storage.f3d] = nil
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
      mtr_jobs[storage.f3d] = nil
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
  local allowance = math.max(TRAIN_LEAST, math.min(budget.left(), math.floor(limit * TRAIN_SHARE)))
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
      units = units + CAR_PRICE
    end
    local car = cars[job.k]
    if car then
      job.k = job.k + 1
      if car.valid then
        local before = rp_lookups
        add_carriage(job, car, surface, force, covered_set, near)
        units = units + CAR_PRICE + (rp_lookups - before) * LOOKUP_PRICE
      end
    else
      job.cars = nil
    end
  end
  profile.stop("map.trains_cars", tp)
  if job.cars == nil and not trains[job.i] then
    -- Done: its first part now, the rest one a tick.
    job.sending, job.sent = train_messages(surface, radars, job), 1
    transport.send_now(job.sending[1])
    if #job.sending <= 1 then
      mtr_jobs[storage.f3d] = nil
    end
  end
end

-- The trains' pass under way (tests, /c): nil, or {id, si, i, n}.
function M.trains_job()
  local job = mtr_jobs[storage.f3d]
  return job and { id = job.id, si = job.si, i = job.i, n = job.trains and #job.trains or nil } or nil
end

-- When the last ask was answered is kept in storage, the same on every peer.
function M.trains(cmd)
  local c = puppet.get()
  local surface = surface_of(cmd, c)
  M.watch_radars(surface)  -- from the command itself, not behind the limit below
  local s = storage.f3d
  if game.tick - (s.mtr_ask or -TRAIN_ASK_TICKS) < TRAIN_ASK_TICKS then
    return
  end
  s.mtr_ask = game.tick
  if perf.on("map_trains_slice") then
    local job = mtr_jobs[s]
    -- (One that hasn't moved for TRAIN_STALE_TICKS, the map's step not running without a character, starts again.)
    if job and job.si == surface.index and game.tick - job.asked < TRAIN_STALE_TICKS then
      return
    end
    mtr_seq = mtr_seq + 1
    mtr_jobs[s] = { id = mtr_seq, si = surface.index, asked = game.tick, parts = {}, current = {} }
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

local ROBOPORT_PART = 500
local ROBOPORT_ASK_TICKS = 60
local ROBOPORT_SHARE = 0.3
local CELLS_PER_UNIT = 4            -- a cell's owner, position and two radii: a few API reads

local function start_roboports(si, q)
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
  if job and job.si == surface.index and game.tick - job.started < ROBOPORT_ASK_TICKS then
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
    return
  end
  local nets = (force.logistic_networks or {})[surface.name] or {}
  while true do
    local net = nets[job.net]
    if not net then
      send_roboports(job, true)
      job.done = true
      return
    end
    -- net.cells makes a table of every cell each time it is read: priced in.
    local cells = net.valid and net.cells or {}
    local count = math.max(0, math.min(#cells - job.cell + 1, budget.slice(25) * CELLS_PER_UNIT))
    local price = 1 + math.ceil(count / CELLS_PER_UNIT) + math.floor(#cells / (8 * CELLS_PER_UNIT))
    if not budget.can(price, "roboports", ROBOPORT_SHARE) then
      return
    end
    budget.spend(price, "roboports")
    for i = job.cell, job.cell + count - 1 do
      local cell = cells[i]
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
        if n + 4 >= ROBOPORT_PART * 4 then
          send_roboports(job, false)
        end
      end
    end
    job.cell = job.cell + count
    if job.cell > #cells then
      job.net, job.cell = job.net + 1, 1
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

function M.tick()
  local m = storage.f3d.map
  local c = puppet.get()
  if not c then
    return
  end
  if game.tick % CHART_INTERVAL == 0 and not c.player then
    local p = c.position
    pcall(c.force.chart, c.surface, { { p.x - CHART_RADIUS, p.y - CHART_RADIUS }, { p.x + CHART_RADIUS, p.y + CHART_RADIUS } })
    explore(c)
  end
  if game.tick % SURFACES_INTERVAL == 0 then
    send_surfaces(c.force, false)
  end
  send_view_coverage(c)
  do
    local ok, err = pcall(trains_step, c)
    if not ok then
      mtr_jobs[storage.f3d] = nil
      log("[factorio-3d-bridge] map trains: " .. tostring(err))
    end
  end
  for _, step in ipairs({ roboports_step, answer_landing_pad }) do
    local ok, err = pcall(step, c.force)
    if not ok then
      storage.f3d.map_rp, storage.f3d.map_rp_next, storage.f3d.lpad_wait = nil, nil, nil
      transport.send_now({ t = "msg", text = "Map error: " .. tostring(err) })
    end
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
  local prune = game.tick % RADAR_PRUNE_TICKS == 0
  for si, reg in pairs(storage.f3d_radars) do
    if prune then
      prune_radars(reg)
    end
    if not reg.done or game.tick - (reg.done_tick or 0) >= RADAR_RESCAN_TICKS then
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
  local surface = (m.si and game.get_surface(m.si)) or world.surface()
  if m.tags_dirty then
    m.tags_dirty = nil
    local ok, err = pcall(send_tags, surface)
    if not ok then
      transport.send_now({ t = "msg", text = "Map error: " .. tostring(err) })
    end
  end
  local force = c.force
  while true do
    if not m.job then
      local entry = m.queue[m.head]
      if not entry then
        m.queue, m.head = {}, 1
        return
      end
      m.queue[m.head] = nil
      m.head = m.head + 1
      m.job = { cx = entry[1], cy = entry[2], step = -1, started = game.tick }
    end
    local price = job_price(m.job, m.res)
    if not budget.can(price, "map", MAP_SHARE) then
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
