-- Why something can't be put down, in Factorio's own words: its `cant-build-reason` texts, sent as a LocalisedString
-- the client fills in from the player's own install and language (`msg` `ls`), with the English beside it (`text`) for
-- a client without an install or from before. The game tells a script only yes or no, so the reason is looked for with
-- the game's own queries: the tiles and entities the prototype's collision mask meets, what a drill, rail part or
-- landing pad needs. Asked only once something was refused; it changes nothing in the game.
--
-- Ghosts are refused far from the character too, so nothing is named that the client must not be told of: another
-- team's building or a nest out of sight (map_teams.lua hides), what moves (enemies, characters, vehicles) where its
-- force sees nothing now, or anything on ground its force has not charted.

local map = require("scripts.map")
local teams = require("scripts.map_teams")
local registry = require("scripts.registry")

local M = {}

local function try(f)
  local ok, v = pcall(f)
  if ok then
    return v
  end
  return nil
end

-- "Wooden chest" for wooden-chest: the English beside the game's own name.
local function tidy(name)
  local s = tostring(name):gsub("-", " ")
  return s:sub(1, 1):upper() .. s:sub(2)
end

local function named(proto)
  return try(function() return proto.localised_name end) or tidy(proto.name), tidy(proto.name)
end

-- One of the game's reasons and its English: `key`, the English with %s where the name goes, the prototype named.
local function say(key, english, proto)
  if not proto then
    return english, { "cant-build-reason." .. key }
  end
  local name, plain = named(proto)
  return (english:gsub("%%s", function() return plain end)), { "cant-build-reason." .. key, name }
end

function M.nowhere()
  return say("cant-build-here", "Cannot build here")
end

local function uncharted()
  return say("uncharted-area", "Cannot build in an uncharted area")
end

-- Whether the force knows the ground at `p` (charted, or in sight: a server charts nothing by itself).
local function known(surface, force, p)
  return map.is_charted(surface, force, p) or map.covered(surface, force, p)
end

local function in_the_way(e)
  if e.type == "character" then
    return say("player-in-the-way", "Character is in the way")
  end
  return say("entity-in-the-way", "%s is in the way", e.prototype)
end
M.in_the_way = in_the_way

local function on_tile(tile)
  if tile.name == "out-of-map" then
    return say("out-of-world", "Cannot build outside of the map")
  end
  return say("cant-build-on-tile", "Cannot build on %s", tile)
end

-- The prototype's collision box at `position`, turned to the cardinal direction nearest below `direction`, as
-- {{left, top}, {right, bottom}}.
function M.box_at(proto, position, direction)
  local b = proto.collision_box
  local x1, y1, x2, y2 = b.left_top.x, b.left_top.y, b.right_bottom.x, b.right_bottom.y
  local turn = math.floor((direction or 0) / 4) % 4
  if turn == 1 then
    x1, y1, x2, y2 = -y2, x1, -y1, x2
  elseif turn == 2 then
    x1, y1, x2, y2 = -x2, -y2, -x1, -y1
  elseif turn == 3 then
    x1, y1, x2, y2 = y1, -x2, y2, -x1
  end
  return { { position.x + x1, position.y + y1 }, { position.x + x2, position.y + y2 } }
end

local function layers_of(proto)
  local mask = try(function() return proto.collision_mask end)
  return mask, mask and mask.layers or {}
end

local function share(a, b)
  for layer in pairs(a) do
    if b[layer] then
      return true
    end
  end
  return false
end

-- The first tile under the box the layers collide with, or nil.
local function bad_tile(surface, box, layers)
  if next(layers) == nil then
    return nil
  end
  local found = try(function()
    return surface.find_tiles_filtered({ area = box, collision_mask = layers, limit = 1 })
  end)
  return found and found[1] or nil
end

-- What stands in the box and collides with the layers (nothing, for a box with none), or nil. Ghosts and things lying
-- on the ground are never in the way of a build; of several the one nearest the middle is named. Second: whether there
-- is something the client must not be told of.
local function in_box(surface, box, mask, layers, force)
  if next(layers) == nil or (mask and mask.colliding_with_tiles_only) then
    return nil
  end
  local mx, my = (box[1][1] + box[2][1]) / 2, (box[1][2] + box[2][2]) / 2
  local best, best_d
  local secret = false
  for _, e in pairs(surface.find_entities_filtered({ area = box })) do
    local t = e.type
    if t ~= "entity-ghost" and t ~= "tile-ghost" and t ~= "item-entity" and t ~= "resource" then
      local other, theirs = layers_of(e.prototype)
      local apart = other and (other.colliding_with_tiles_only
        or (mask and mask.not_colliding_with_itself and other.not_colliding_with_itself))
      if not apart and share(layers, theirs) then
        local dx, dy = e.position.x - mx, e.position.y - my
        local d = dx * dx + dy * dy
        -- (What moves is sent only while seen; buildings stay known on charted ground.)
        if teams.hides(e) or (registry.is_mover(t) and not map.covered(surface, force, e.position)) then
          secret = true
        elseif not best_d or d < best_d then
          best, best_d = e, d
        end
      end
    end
  end
  return best, secret
end

-- What `in_box` found, in words: what may be named, else no more than that it can't go there; nil for nothing.
local function blocked_by(surface, force, best, secret)
  if best then
    if not known(surface, force, best.position) then
      return uncharted()
    end
    return in_the_way(best)
  elseif secret then
    return M.nowhere()
  end
  return nil
end

local RAIL_TYPES = {
  "straight-rail", "half-diagonal-rail", "curved-rail-a", "curved-rail-b", "legacy-straight-rail", "legacy-curved-rail",
  "elevated-straight-rail", "elevated-half-diagonal-rail", "elevated-curved-rail-a", "elevated-curved-rail-b", "rail-ramp",
}
local SIGNAL_TYPES = { "rail-signal", "rail-chain-signal" }

-- Those of `types` this game has: find_entities_filtered raises on the others (a game without Elevated Rails). From
-- prototypes alone, like registry.lua's.
local present
local function existing(types)
  if not present then
    present = {}
    for _, p in pairs(prototypes.entity) do
      present[p.type] = true
    end
  end
  local out = {}
  for _, t in ipairs(types) do
    if present[t] then
      out[#out + 1] = t
    end
  end
  return out
end

-- Whether one the client may know of stands near.
local function near(surface, position, r, types)
  types = existing(types)
  if #types == 0 then
    return false
  end
  for _, e in pairs(surface.find_entities_filtered({
    area = { { position.x - r, position.y - r }, { position.x + r, position.y + r } }, type = types,
  })) do
    if not teams.hides(e) then
      return true
    end
  end
  return false
end

-- What a signal, a train stop or a part of an elevated rail is refused for.
local function rail_reason(surface, proto, position)
  local t = proto.type
  if t == "rail-signal" or t == "rail-chain-signal" then
    if not near(surface, position, 2, RAIL_TYPES) then
      return say("rail-signals-must-be-built-next-to-rail", "Rail signals must be built next to rails")
    elseif near(surface, position, 1, SIGNAL_TYPES) then
      return say("too-close-to-existing-rail-signal", "Too close to existing rail signal")
    end
    return say("invalid-rail-signal-position", "Invalid rail signal position")
  elseif t == "train-stop" then
    if not near(surface, position, 3, RAIL_TYPES) then
      return say("entity-must-be-built-next-to-rail", "%s must be built next to rails", proto)
    end
    return say("invalid-train-stop-position", "Invalid train stop position")
  elseif t == "rail-support" then
    return say("not-place-for-rail-support", "%s must be built on a designated position under bridge", proto)
  elseif t:sub(1, 9) == "elevated-" then
    return say("too-far-from-ramp-or-support", "Too far from ramp or rail support")
  end
  return nil
end

-- What a drill is refused for: nothing to mine under it, nothing it can mine, or ore that needs fluid before that is
-- researched (refused even with other ore beside it, 2.1.24).
local function drill_reason(surface, proto, position, force)
  local r = proto.type == "mining-drill" and try(function() return proto.mining_drill_radius end)
  local cats = r and try(function() return proto.resource_categories end)
  if type(cats) ~= "table" then
    return nil
  end
  local takes_fluid = false
  for _, box in ipairs(try(function() return proto.fluidbox_prototypes end) or {}) do
    takes_fluid = takes_fluid or try(function() return box.production_type end) ~= "output"
  end
  local any, minable = false, false
  local area = { { position.x - r, position.y - r }, { position.x + r, position.y + r } }
  for _, res in pairs(surface.find_entities_filtered({ area = area, type = "resource" })) do
    local seen = known(surface, force, res.position)
    any = any or seen
    if seen and cats[res.prototype.resource_category] then
      minable = true
      local fluid = try(function() return res.prototype.mineable_properties.required_fluid end)
      if fluid and takes_fluid and not force.mining_with_fluid then
        return say("mining-with-fluid-not-available", "Uranium mining not researched.")
      end
    end
  end
  if minable or not try(function() return proto.require_resources_to_place end) then
    return nil
  elseif any then
    return say("no-valid-resource-for-drill", "%s cannot mine this resource", proto)
  end
  return say("no-resource-for-drill", "%s can only be built on resources", proto)
end

-- One fluid named in storage `i` of `e` or in the pipeline it is part of, else the one it is set to take; nil for none.
local function fluid_of(e, i)
  local f = try(function() return e.get_fluid_segment_fluid(i) end) or try(function() return e.get_fluid(i) end)
    or try(function() return e.get_fluid_segment_filter(i) end) or try(function() return e.get_fluid_filter(i) end)
  return f and f.name or nil
end

local AHEAD = { [0] = { 0, -1 }, { 1, 0 }, { 0, 1 }, { -1, 0 } }

-- The tile a pipe connection of the prototype lies in, once built at `position`, and the way it faces (quarter turns).
-- (alt_mode.lua's reckoning: mirrored first, then turned.)
local function connection_at(conn, position, turn, mirror)
  local p = conn.positions[1]
  local x, y, way = p.x or p[1], p.y or p[2], conn.direction / 4
  if mirror then
    x, way = -x, (4 - way) % 4
  end
  for _ = 1, turn do
    x, y = -y, x
  end
  return math.floor(position.x + x), math.floor(position.y + y), (way + turn) % 4
end

-- The storage of something at the tile (x, y) that has an ordinary connection out to the tile (to_x, to_y): entity, index.
local function joins(surface, x, y, to_x, to_y)
  for _, e in pairs(surface.find_entities_filtered({ position = { x + 0.5, y + 0.5 } })) do
    if not teams.hides(e) then
      for i = 1, try(function() return e.fluids_count end) or 0 do
        for _, c in pairs(try(function() return e.get_fluid_box_pipe_connections(i) end) or {}) do
          local at, to = c.position, c.target_position
          -- (`position` is within the entity: a big one that is met here may have the connection on another side.)
          if c.connection_type == "normal" and math.floor(to.x) == to_x and math.floor(to.y) == to_y
              and math.abs(at.x - x - 0.5) <= 1 and math.abs(at.y - y - 0.5) <= 1 then
            return e, i
          end
        end
      end
    end
  end
  return nil
end

-- The first of its own kind an underground connection comes to, when that one faces back.
local function joins_below(surface, proto, x, y, way, direction, reach)
  for k = 1, reach do
    local at = { x + 0.5 + AHEAD[way][1] * k, y + 0.5 + AHEAD[way][2] * k }
    for _, e in pairs(surface.find_entities_filtered({ position = at, name = proto.name })) do
      return e.direction == (direction + 8) % 16 and not teams.hides(e) and e or nil
    end
  end
  return nil
end

-- A pipe, tank or machine that would join two pipelines holding different fluids: one of its own storages, with all it
-- would be connected to.
local function fluid_reason(surface, proto, position, direction, mirror)
  local turn = math.floor((direction or 0) / 4) % 4
  for _, box in pairs(try(function() return proto.fluidbox_prototypes end) or {}) do
    local has = try(function() return box.filter.name end)
    for _, conn in pairs(try(function() return box.pipe_connections end) or {}) do
      if conn.positions and conn.positions[1] then
        local x, y, way = connection_at(conn, position, turn, mirror)
        local e, i
        if conn.connection_type == "normal" then
          e, i = joins(surface, x + AHEAD[way][1], y + AHEAD[way][2], x, y)
        elseif conn.connection_type == "underground" then
          e, i = joins_below(surface, proto, x, y, way, direction or 0, math.min(conn.max_underground_distance or 0, 100)), 1
        end
        local fluid = e and fluid_of(e, i)
        if fluid and has and fluid ~= has then
          return say("mixing-fluids", "Cannot connect pipelines with different fluids")
        end
        has = has or fluid
      end
    end
  end
  return nil
end

-- The second landing pad (2.x: `cargo_landing_pad_limit` a surface).
local function pad_reason(surface, proto, force)
  local limit = proto.type == "cargo-landing-pad" and try(function() return force.cargo_landing_pad_limit end)
  if not limit or limit <= 0
      or surface.count_entities_filtered({ type = "cargo-landing-pad", force = force, limit = limit }) < limit then
    return nil
  end
  return string.format("You can only build %d cargo landing pad%s per surface.", limit, limit == 1 and "" or "s"),
    { "cant-build-reason.too-many-cargo-landing-pads", tostring(limit) }
end

-- Why `proto` can't stand at `position` (`mirror`: flipped): the English and the LocalisedString.
-- Of several reasons one is said, as in Factorio; which it takes first isn't written anywhere (can_place_entity's docs:
-- "Check for collisions with terrain or other entities", and a yes or no), so this order is ours: what forbids it
-- wherever it stands, then the ground, then what is on it, then what it needs or joins.
function M.entity(surface, proto, position, direction, force, mirror)
  local text, ls = pad_reason(surface, proto, force)
  if text then
    return text, ls
  end
  local box = M.box_at(proto, position, direction)
  local mask, layers = layers_of(proto)
  local tile = bad_tile(surface, box, layers)
  if tile then
    if not known(surface, force, { x = tile.position.x + 0.5, y = tile.position.y + 0.5 }) then
      return uncharted()
    end
    return on_tile(tile.prototype)
  end
  text, ls = blocked_by(surface, force, in_box(surface, box, mask, layers, force))
  if text then
    return text, ls
  end
  text, ls = drill_reason(surface, proto, position, force)
  if not text then
    text, ls = fluid_reason(surface, proto, position, direction, mirror)
  end
  if not text then
    text, ls = rail_reason(surface, proto, position)
  end
  if text then
    return text, ls
  end
  return M.nowhere()
end

-- Why the tile `tile_proto` can't go on the tile at `p` ({x, y}): something standing there it collides with.
function M.tile_blocked(surface, tile_proto, p, force)
  local _, layers = layers_of(tile_proto)
  local text, ls = blocked_by(surface, force,
    in_box(surface, { { p.x + 0.05, p.y + 0.05 }, { p.x + 0.95, p.y + 0.95 } }, nil, layers, force))
  if text then
    return text, ls
  end
  return M.nowhere()
end

-- Why no tile goes on the tile `tile_proto` at `p`, as far as the force knows the ground.
function M.tile_on(surface, tile_proto, p, force)
  if not known(surface, force, { x = p.x + 0.5, y = p.y + 0.5 }) then
    return uncharted()
  end
  return on_tile(tile_proto)
end

function M.off_rails(proto)
  return say("no-rail-for-train", "%s must be built on rails", proto)
end

return M
