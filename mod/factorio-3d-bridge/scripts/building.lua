-- Building from the character's inventory, as a player does: snapped to the grid (rails to their
-- two-tile grid), fast-replace (a faster belt over a belt, the same belt turned), rolling stock
-- put on the nearest rail, and the quality of the stack it is built from.

local registry = require("scripts.registry")
local tracker = require("scripts.tracker")
local under_buildings = require("scripts.under_buildings")
local as_player = require("scripts.as_player")
local puppet = require("scripts.puppet")
local map = require("scripts.map")
local space = require("scripts.space")
local perf = require("scripts.perf")
local stacks = require("scripts.stacks")
local history = require("scripts.history")
local planners = require("scripts.planners")
local world_chunk = require("scripts.world_chunk")
local build_refusal = require("scripts.build_refusal")

local M = {}

local RAIL_SEARCH = 3   -- how far from the cursor rolling stock looks for a rail
local ROLLING_STOCK = {
  locomotive = true, ["cargo-wagon"] = true, ["fluid-wagon"] = true, ["artillery-wagon"] = true,
}
local UNDERGROUND = { ["underground-belt"] = true, ["pipe-to-ground"] = true }

local function distance(a, b)
  local dx, dy = a.x - b.x, a.y - b.y
  return math.sqrt(dx * dx + dy * dy)
end

-- Odd sizes centre on a tile, even sizes on a tile corner, like the game. Rails sit on a two-tile
-- grid with their centres on odd coordinates.
local function snap(v, size, grid)
  if grid == 2 then
    return math.floor(v / 2) * 2 + 1
  end
  if size % 2 == 1 then
    return math.floor(v) + 0.5
  end
  return math.floor(v + 0.5)
end

local function grid_size(proto)
  local ok, g = pcall(function() return proto.build_grid_size end)
  return ok and g or 1
end

-- An underground belt becomes the exit of the nearest underground of its kind behind it facing the
-- same way (or its ghost), when that one is an entrance; otherwise an entrance, as when a player
-- builds one.
-- create_entity makes every underground an entrance unless told (checked in 2.1.23).
local BEHIND = { [0] = { 0, 1 }, [4] = { -1, 0 }, [8] = { 0, -1 }, [12] = { 1, 0 } }
local function underground_type(surface, proto, position, direction)
  local back = BEHIND[direction]
  local ok, reach = pcall(function() return proto.max_underground_distance end)
  if not back or not ok or not reach then
    return "input"
  end
  for i = 1, reach do
    local at = { x = position.x + back[1] * i, y = position.y + back[2] * i }
    local other = surface.find_entities_filtered({ name = proto.name, position = at })[1]
      or surface.find_entities_filtered({ ghost_name = proto.name, position = at })[1]
    if other and other.direction == direction then
      return other.belt_to_ground_type == "input" and "output" or "input"
    end
  end
  return "input"
end

-- The quality to build with: the one asked for if the character has it, else normal, else the
-- first the character has (by name, so every peer picks the same).
local function pick_quality(inventory, item_name, wanted)
  local have = {}
  for _, it in pairs(inventory.get_contents()) do
    if it.name == item_name and it.count > 0 then
      have[it.quality or "normal"] = true
    end
  end
  if wanted and have[wanted] then
    return wanted
  end
  if have.normal then
    return "normal"
  end
  local names = {}
  for q in pairs(have) do
    names[#names + 1] = q
  end
  table.sort(names)
  return names[1]
end

local function quality_name(e)
  local ok, q = pcall(function() return e.quality.name end)
  return ok and q or "normal"
end

-- What a fast replace takes exactly there that can_fast_replace says no to: it is told neither a quality nor an
-- underground's kind (name, position, direction and force are all it takes), so it answers for a normal entrance. The
-- same entity in another quality, and an underground's exit facing the same way, are replaced all the same (measured
-- in 2.1.28; create_entity takes them). Nil when there is none, and for one not square turned across the old one: that
-- covers other tiles, which only can_fast_replace looks at (create_entity builds over what stands there, measured).
local function replaced_in_place(olds, proto, position, direction, force)
  if ROLLING_STOCK[proto.type] then
    return nil -- (M.build's own path, above)
  end
  for _, old in ipairs(olds) do
    if old.force == force and old.position.x == position.x and old.position.y == position.y then
      if proto.tile_width ~= proto.tile_height and old.direction % 8 ~= direction % 8 then
        return nil
      end
      local exit = old.type == "underground-belt" and proto.type == old.type and old.direction == direction
        and old.belt_to_ground_type == "output"
      return (exit or old.name == proto.name) and old or nil
    end
  end
  return nil
end

-- L7: Factorio builds out of the cursor's stack, so the stack the client's hand holds the item from (`hs`,
-- a main inventory slot) is the one that empties (and its quality the one built), and the client's hand
-- moves on to the next stack when it has; without it any stack of the item pays (puppet.take_held).

-- Rolling stock goes on the nearest straight rail, facing along it (the client's direction picks
-- which way along).
local function on_rail(surface, position, direction)
  local types = registry.rail_types()
  if #types == 0 then
    return nil
  end
  local best, best_d = nil, RAIL_SEARCH
  for _, rail in pairs(surface.find_entities_filtered({
    area = { { position.x - RAIL_SEARCH, position.y - RAIL_SEARCH }, { position.x + RAIL_SEARCH, position.y + RAIL_SEARCH } },
    type = types,
  })) do
    local d = distance(position, rail.position)
    if d <= best_d then
      best, best_d = rail, d
    end
  end
  if not best then
    return nil
  end
  local axis = best.direction % 8
  local facing = direction
  if axis ~= direction % 8 then
    facing = axis
  end
  return { x = best.position.x, y = best.position.y }, facing
end

-- B7 (2.1.7: "Rolling stock can now be manually fast-replaced"): a locomotive or wagon built over
-- one of its fast-replace group (another quality of it, or another of the group) replaces that one
-- where it stands. Measured in 2.1.24: create_entity with fast_replace at the old one's position and
-- orientation keeps its train, manual mode, schedule, colour, fuel and cargo, and with `character`
-- puts the old one's item in that character's inventory (the new one's isn't taken); a spot off its
-- position builds nothing, and can_fast_replace answers false for rolling stock. An automatic train
-- comes out of it in manual mode. A carriage that is a train by itself loses its train's schedule, group and interrupts
-- (measured in 2.1.28; coupled, all stays), so they are put back (lone_train).
-- /f3d-perf stock_replace off: it goes on the nearest rail as before.
local STOCK_TYPES = { "locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon" }

-- Whether the point is on a carriage or a ghost of one (inside the selection box `box`, along its orientation).
local function on_carriage(e, box, at)
  local o = e.orientation * 2 * math.pi
  local ax, ay = math.sin(o), -math.cos(o)
  local dx, dy = at.x - e.position.x, at.y - e.position.y
  return math.abs(dx * ax + dy * ay) <= box.right_bottom.y and math.abs(dx * ay - dy * ax) <= box.right_bottom.x
end

-- The character's force's rolling stock under the point that `proto` in `quality` would fast-replace, or nil.
local function stock_under(surface, proto, quality, at, force)
  local ok, group = pcall(function() return proto.fast_replaceable_group end)
  if not ok or not group or group == "" then
    return nil
  end
  for _, e in pairs(surface.find_entities_filtered({
    area = { { at.x - 4, at.y - 4 }, { at.x + 4, at.y + 4 } }, type = STOCK_TYPES, force = force,
  })) do
    local p = e.prototype
    if p.fast_replaceable_group == group and (e.name ~= proto.name or quality_name(e) ~= quality)
        and on_carriage(e, p.selection_box, at) then
      return e
    end
  end
  return nil
end

-- The ghost of `proto`, a carriage, under the point, the nearest one, or nil. Building the carriage there fills that
-- ghost in where it stands, with its schedule, group, filters, colour and requests, as in Factorio. A pasted train's
-- carriages seldom stand on a rail's own centre, which is all on_rail knows.
local function stock_ghost_under(surface, proto, at, force)
  local best, best_d
  for _, g in pairs(surface.find_entities_filtered({
    area = { { at.x - 4, at.y - 4 }, { at.x + 4, at.y + 4 } }, type = "entity-ghost", force = force,
  })) do
    if g.ghost_name == proto.name and on_carriage(g, proto.selection_box, at) then
      local d = distance(at, g.position)
      if not best or d < best_d then
        best, best_d = g, d
      end
    end
  end
  return best
end

-- The ghost of `proto`, a car or a spidertron, that holds the point in its collision or selection box, the nearest one,
-- or nil. These stand on no grid: a pasted one is where its vehicle was, not where M.build snaps to. (Factorio's own
-- cursor snaps to such a ghost too: "ghost-building spidertron snapped to existing spidertron ghost", its changelog.)
local function vehicle_ghost_under(surface, proto, at, force)
  local c, s = proto.collision_box.right_bottom, proto.selection_box.right_bottom
  local box = { right_bottom = { x = math.max(c.x, s.x, 0.5), y = math.max(c.y, s.y, 0.5) } } -- (all that snaps to it)
  local reach = distance(box.right_bottom, { x = 0, y = 0 })
  local best, best_d
  for _, g in pairs(surface.find_entities_filtered({
    area = { { at.x - reach, at.y - reach }, { at.x + reach, at.y + reach } }, type = "entity-ghost", force = force,
  })) do
    if g.ghost_name == proto.name and on_carriage(g, box, at) then
      local d = distance(at, g.position)
      if not best or d < best_d then
        best, best_d = g, d
      end
    end
  end
  return best
end

-- Rail signals and train stops snap to the track as a player's cursor does: Factorio puts a signal
-- on the side of the rail the cursor is on, facing along it, and turns a stop to the rail, whatever
-- direction the client holds (create_entity takes the position and direction as given and refuses
-- all but one side and way). The spots round the cursor are tried nearest first with the game's
-- own placement check; a stop must also join a rail when one is near (it stands free otherwise).
local RAIL_SNAP = { ["rail-signal"] = true, ["rail-chain-signal"] = true, ["train-stop"] = true }
local ALL_RAIL_TYPE_LIST = {
  "straight-rail", "half-diagonal-rail", "curved-rail-a", "curved-rail-b",
  "legacy-straight-rail", "legacy-curved-rail",
  "elevated-straight-rail", "elevated-half-diagonal-rail", "elevated-curved-rail-a", "elevated-curved-rail-b",
  "rail-ramp",
}
local cached_all_rail_types
local function all_rail_types()
  if cached_all_rail_types then
    return cached_all_rail_types
  end
  local present = {}
  for _, p in pairs(prototypes.entity) do
    present[p.type] = true
  end
  local list = {}
  for _, t in ipairs(ALL_RAIL_TYPE_LIST) do
    if present[t] then
      list[#list + 1] = t
    end
  end
  cached_all_rail_types = list
  return list
end

local function can_snap_spot(surface, proto, x, y, d, force, check_type, stop, ghost)
  if not surface.can_place_entity({ name = proto.name, position = { x = x, y = y },
      direction = d, force = force, build_check_type = check_type }) then
    return false
  end
  if not stop then
    return true
  end
  if ghost then
    local g = surface.create_entity({ name = "entity-ghost", inner_name = proto.name,
      position = { x = x, y = y }, direction = d, force = force })
    if not g then
      return false
    end
    local ok, rail = pcall(function() return g.connected_rail end)
    g.destroy()
    return ok and rail ~= nil
  end
  local e = surface.create_entity({ name = proto.name, position = { x = x, y = y }, direction = d, force = force })
  if not e then
    return false
  end
  local ok, rail = pcall(function() return e.connected_rail end)
  e.destroy()
  return ok and rail ~= nil
end

local STOP_DIRS = { 0, 4, 8, 12 }
local SIGNAL_DIRS = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 }

local function snap_to_rail(surface, proto, at, wanted, force, ghost)
  local stop = proto.type == "train-stop"
  local types = stop and registry.rail_types() or all_rail_types()
  if #types == 0 then
    return nil
  end
  local near = surface.find_entities_filtered({
    area = { { at.x - 4, at.y - 4 }, { at.x + 4, at.y + 4 } }, type = types, limit = 1,
  })
  if #near == 0 then
    if not ghost then
      return nil
    end
    local near_ghost = surface.find_entities_filtered({
      area = { { at.x - 4, at.y - 4 }, { at.x + 4, at.y + 4 } }, type = "entity-ghost", limit = 1,
    })
    if #near_ghost == 0 then
      return nil
    end
  end
  local check_type = ghost and defines.build_check_type.manual_ghost or defines.build_check_type.manual
  local ex, ey = snap(at.x, proto.tile_width, 1), snap(at.y, proto.tile_height, 1)
  if can_snap_spot(surface, proto, ex, ey, wanted, force, check_type, stop, ghost) then
    return { x = ex, y = ey }, wanted
  end
  local spots = {}
  local r = stop and 3 or 2
  local dirs = stop and STOP_DIRS or SIGNAL_DIRS
  for dx = -r, r do
    for dy = -r, r do
      local x, y = snap(at.x + dx, proto.tile_width, 1), snap(at.y + dy, proto.tile_height, 1)
      for _, d in ipairs(dirs) do
        local dist = distance(at, { x = x, y = y }) + (d == wanted and 0 or 0.01)
        spots[#spots + 1] = { x = x, y = y, d = d, dist = dist }
      end
    end
  end
  table.sort(spots, function(a, b)
    if a.dist ~= b.dist then return a.dist < b.dist end
    if a.x ~= b.x then return a.x < b.x end
    if a.y ~= b.y then return a.y < b.y end
    return a.d < b.d
  end)
  local seen = {}
  for _, sp in ipairs(spots) do
    local key = sp.x .. "," .. sp.y .. "," .. sp.d
    if not seen[key] then
      seen[key] = true
      if can_snap_spot(surface, proto, sp.x, sp.y, sp.d, force, check_type, stop, ghost) then
        return { x = sp.x, y = sp.y }, sp.d
      end
    end
  end
  return nil
end

-- The entity of the same prototype standing exactly there, if any.
local function same_entity(surface, proto, position)
  for _, e in pairs(surface.find_entities_filtered({
    area = { { position.x - 0.1, position.y - 0.1 }, { position.x + 0.1, position.y + 0.1 } },
    name = proto.name,
  })) do
    if e.position.x == position.x and e.position.y == position.y then
      return e
    end
  end
  return nil
end

-- A ghost of this entity of `force`'s standing exactly there, if any. Another force's is not the character's to fill
-- in or to count.
local function ghost_at(surface, proto, position, force)
  for _, g in pairs(surface.find_entities_filtered({
    area = { { position.x - 0.1, position.y - 0.1 }, { position.x + 0.1, position.y + 0.1 } },
    type = "entity-ghost", force = force,
  })) do
    if g.ghost_name == proto.name and g.position.x == position.x and g.position.y == position.y then
      return g
    end
  end
  return nil
end

-- What a fast-replace would remove: the entities under the new one's footprint (w x h tiles) of the
-- same fast-replaceable group. Under the whole footprint, not its middle (J9): a splitter stands on a
-- tile edge between the two belts it replaces, and a search round that point found neither (or one,
-- whose neighbour then went without its removal sent or its items given back).
local function replaced_entities(surface, proto, position, w, h)
  local group = proto.fast_replaceable_group
  local out = {}
  if not group or group == "" then
    return out
  end
  local hx, hy = math.max(w / 2 - 0.1, 0.1), math.max(h / 2 - 0.1, 0.1)
  for _, e in pairs(surface.find_entities_filtered({
    area = { { position.x - hx, position.y - hy }, { position.x + hx, position.y + hy } },
  })) do
    if e.prototype.fast_replaceable_group == group then
      out[#out + 1] = e
    end
  end
  return out
end

-- The stack a build is paid from. The game reads the entity's stored values off it: a damaged building's health, a
-- tank's or spidertron's equipment grid (create_entity's `item`, measured in 2.1.28; without it both were lost). And
-- its slot, for puppet.take_held: the stack read is the one that goes, not another of the item.
local function paying_stack(inventory, held, hs, item_name, quality)
  if held and held.valid_for_read then
    return held, hs
  end
  local ok, stack, slot = pcall(inventory.find_item_stack, { name = item_name, quality = quality })
  if ok and stack then
    return stack, slot
  end
  return nil, hs
end

-- Whether a stack (a tank, a spidertron) has equipment in its grid.
local function holds_equipment(stack)
  local ok, n = pcall(function() return stack.grid and #stack.grid.equipment or 0 end)
  return ok and n > 0
end

local function health_of(object, key)
  local ok, h = pcall(function() return key and object[key] or object.get_health_ratio() end)
  return ok and type(h) == "number" and h or 1
end

-- A field an entity may not have, or nil.
local function field(e, key)
  local ok, v = pcall(function() return e[key] end)
  return ok and v or nil
end

-- Vehicles whose item keeps more than its equipment (an item with entity data): a name, a colour, logistic requests.
-- Not rolling stock: its ghost holds the schedule.
local OWN_DATA = { car = true, ["spider-vehicle"] = true }

-- Whether logistic sections (an item's or an entity's) ask for anything.
local function asks(sections)
  for _, sec in pairs(sections or {}) do
    if (sec.group or "") ~= "" or next(sec.filters or {}) ~= nil then
      return true
    end
  end
  return false
end

local function item_asks(stack)
  local stored = field(stack, "entity_logistic_sections")
  return asks(stored and stored.sections)
end

local function has_name(object)
  return (field(object, "entity_label") or "") ~= ""
end

-- Whether a stack for an entity of this type holds what `revive`, which knows nothing of the stack, would lose.
local function holds_own(type, stack)
  return holds_equipment(stack) or OWN_DATA[type] == true
    and (has_name(stack) or field(stack, "entity_color") ~= nil or item_asks(stack))
end

-- What a ghost or an item-request-proxy asks robots to bring (BlueprintInsertPlan): into the building's slots, and
-- with `grid` into a vehicle's grid, which only counts with the ghost equipment in it.
local function requests_of(e, grid)
  local plans = {}
  for _, plan in pairs(field(e, "insert_plan") or {}) do
    local slots, count = plan.items and plan.items.in_inventory, grid and plan.items and plan.items.grid_count or 0
    if slots and #slots > 0 or count > 0 then
      plans[#plans + 1] = { id = plan.id, items = { in_inventory = slots, grid_count = count > 0 and count or nil } }
    end
  end
  return plans
end

-- A building made of an item with another mod's data on it (`tags`, or a ghost's): the mod is handed them with it.
-- script_raised_built carries no tags, script_raised_revive does, so such a building is made silently and told of
-- here, once its item is spent: Factorissimo changes the packed item it finds in the inventory while it hears of the
-- building, and that one would not be found to pay with.
-- `silent`: nobody was told in any other way, so it is told of without tags too.
local function tell_tags(entity, tags, silent)
  if (tags or silent) and entity.valid then
    script.raise_script_revive({ entity = entity, tags = tags })
  end
end

-- The wires on a building or ghost: {id = its connector, to = the other end's, or own = that one's id where it is the
-- building's own (a combinator's output on its input), origin}. (The game wires radars itself.)
local function wires_of(e)
  local list = {}
  pcall(function()
    local origins = defines.wire_origin
    for _, connector in pairs(e.get_wire_connectors(false)) do
      for _, conn in pairs(connector.connections) do
        local own = conn.target.owner == e
        if conn.origin ~= origins.radars then
          list[#list + 1] = { id = connector.wire_connector_id, to = not own and conn.target or nil,
            own = own and conn.target.wire_connector_id or nil, origin = conn.origin or origins.player }
        end
      end
    end
  end)
  return list
end

-- What goes with a building or ghost when another is made in its place and copying its settings doesn't bring: its
-- wires, what it asks robots for, its recipe, and with `grid` the equipment wished for in a vehicle's grid.
local function kept_of(e, grid)
  local kept = { wires = wires_of(e), requests = requests_of(field(e, "item_request_proxy") or e, grid), wished = {} }
  pcall(function()
    local recipe, quality = e.get_recipe()
    kept.recipe = recipe and { recipe.name, quality and quality.name or "normal" }
  end)
  if grid then
    pcall(function()
      for _, eq in pairs(e.grid.equipment) do
        if eq.type == "equipment-ghost" then
          kept.wished[#kept.wished + 1] = { name = eq.ghost_name, quality = eq.quality.name, position = eq.position, ghost = true }
        end
      end
    end)
  end
  return kept
end

local function give_kept(surface, made, kept)
  if not made.valid then -- (another mod took it away or put its own there as it heard of it)
    return
  end
  if kept.recipe then
    pcall(function()
      if not made.get_recipe() then
        made.set_recipe(kept.recipe[1], kept.recipe[2])
      end
    end)
  end
  for _, w in ipairs(kept.wires) do
    local ok, err = pcall(function()
      local to = w.own and made.get_wire_connector(w.own, true) or w.to
      made.get_wire_connector(w.id, true).connect_to(to, false, w.origin)
    end)
    if not ok then
      log("[factorio-3d-bridge] build: a ghost's wire is lost: " .. tostring(err))
    end
  end
  for _, eq in ipairs(kept.wished) do
    pcall(function() made.grid.put(eq) end) -- (nil where something is already)
  end
  local proxy = #kept.requests > 0 and #kept.wished > 0 and field(made, "item_request_proxy")
  if proxy then -- (wished equipment brings one of its own, measured in 2.1.28: one proxy asks for everything)
    pcall(function() proxy.insert_plan = kept.requests end)
  elseif #kept.requests > 0 then
    pcall(surface.create_entity, { name = "item-request-proxy", position = made.position, force = made.force, target = made,
      modules = kept.requests })
  end
end

-- The slots of a vehicle that take filters, by defines.inventory's names.
local FILTERED = { car = { "car_trunk", "car_ammo" }, ["spider-vehicle"] = { "spider_trunk", "spider_ammo" } }
-- What a vehicle is set to that no item holds.
local SWITCHES = { "driver_is_gunner", "enable_logistics_while_moving", "vehicle_automatic_targeting_parameters" }

-- The ghost's settings for the building made of `stack`. One that brought values of its own keeps those and takes only
-- what its item doesn't hold: copying all of them would write over its name, colour, requests and equipment. A vehicle's
-- `ghost` is what the game revived it to (build_over_ghost).
local function set_as_ghost(made, ghost, stack)
  if not holds_own(made.type, stack) then
    local ok, err = pcall(function() made.copy_settings(ghost) end)
    if not ok then
      log("[factorio-3d-bridge] build: a ghost's settings are lost: " .. tostring(err))
    end
    return
  end
  for _, key in ipairs(FILTERED[made.type] or {}) do
    pcall(function()
      local from, to = ghost.get_inventory(defines.inventory[key]), made.get_inventory(defines.inventory[key])
      for i = 1, math.min(#from, #to) do
        local filter = from.get_filter(i)
        if filter and not to.get_filter(i) then
          to.set_filter(i, filter)
        end
      end
    end)
  end
  for _, key in ipairs(OWN_DATA[made.type] and SWITCHES or {}) do
    pcall(function() made[key] = ghost[key] end) -- (only a spidertron aims by itself)
  end
  if not item_asks(stack) then
    pcall(function()
      local from, to = ghost.get_logistic_sections().sections, made.get_logistic_sections()
      if not asks(from) then
        return
      end
      for i = to.sections_count, 1, -1 do
        to.remove_section(i)
      end
      for _, sec in ipairs(from) do
        local new
        if sec.is_manual and sec.group ~= "" then
          new = to.add_section(sec.group)
        elseif sec.is_manual then
          new = to.add_section()
          new.filters = sec.filters
        end
        if new then
          new.active, new.multiplier = sec.active, sec.multiplier
        end
      end
    end)
  end
  if has_name(ghost) and not has_name(stack) then
    pcall(function() made.entity_label = ghost.entity_label end)
  end
  if field(ghost, "color") and not field(stack, "entity_color") then
    pcall(function() made.color = ghost.color end)
  end
end

-- What the train of a carriage that stands alone is set to, for give_train after a fast replace; nil for a coupled one.
local function lone_train(e)
  local kept
  local ok, err = pcall(function()
    local train = e.train
    if #train.carriages == 1 then
      local schedule = train.get_schedule()
      kept = { group = schedule.group or "", records = schedule.get_records() or {}, interrupts = schedule.get_interrupts() or {},
        current = schedule.current, manual = train.manual_mode }
    end
  end)
  if not ok then
    log("[factorio-3d-bridge] build: a train's schedule can't be read: " .. tostring(err))
  end
  return kept
end

-- Puts it back where the game dropped it. The group first: one that other trains are in brings its schedule along, and
-- that one is not written over.
local function give_train(made, kept)
  if not (kept and made.valid) then
    return
  end
  local ok, err = pcall(function()
    local train = made.train
    local function bare()
      local schedule = train.get_schedule()
      return #(schedule.get_records() or {}) == 0 and #(schedule.get_interrupts() or {}) == 0
    end
    if (train.group or "") ~= "" or not bare() then
      return -- (the game kept it, or it coupled to a train that has its own)
    end
    if kept.group ~= "" then
      train.group = kept.group
    end
    local schedule = train.get_schedule()
    local own = bare()
    if own then
      schedule.set_records(kept.records)
    end
    local was, now = kept.records[kept.current], (schedule.get_records() or {})[kept.current]
    if was and now and was.station == now.station and schedule.current ~= kept.current then
      schedule.go_to_station(kept.current)
      train.manual_mode = true -- (that switched it to automatic)
    end
    if own then -- (last: a train that is automatic for a moment has them add a stop, measured in 2.1.28)
      schedule.set_interrupts(kept.interrupts)
    end
    train.manual_mode = kept.manual
  end)
  if not ok then
    log("[factorio-3d-bridge] build: a replaced train's schedule is lost: " .. tostring(err))
  end
end

-- A building just revived in the ghost's quality, made again in the one that pays: Factorio builds the item in the
-- hand and keeps the ghost's settings and requests ("overbuilding ghost with module requests with physical entity of
-- different quality", its changelog), and `revive` knows only the ghost's. A fast replace keeps settings, wires and
-- requests (not the schedule of a train of one carriage, as a pasted train's first is: give_train); nothing was paid for the first,
-- so nothing comes back for it (`spill = false`). Nil when nothing can be built: then the revived one is gone too, nobody has heard of it and nothing is to be paid. A carriage is made silently
-- (M.build tells of it); one the game won't replace stays as it was revived, for its train's schedule, group and filters
-- can't be had back.
local function in_quality(surface, e, stack, quality, tags)
  local stock = ROLLING_STOCK[e.type]
  local spec = { name = e.name, position = e.position, direction = e.direction, force = e.force, quality = quality,
    type = field(e, "loader_type"), mirror = field(e, "mirroring") or nil, item = stack, raise_built = not (tags or stock),
    fast_replace = true, spill = false, preserve_ghosts_and_corpses = true } -- (a carriage's ghost over a rail stays)
  local automatic
  local train = stock and lone_train(e)
  if stock then
    spec.direction, spec.orientation = nil, e.orientation
    pcall(function() automatic = not e.train.manual_mode end)
  end
  local kept = kept_of(e, true)
  local ok, made = pcall(surface.create_entity, spec)
  if ok and made then
    if automatic then -- (an automatic train comes out of a fast replace in manual mode)
      pcall(function() made.train.manual_mode = false end)
    end
    give_train(made, train)
    return made
  end
  if stock and e.valid then
    log("[factorio-3d-bridge] build: " .. spec.name .. " not replaced by a " .. quality .. " one: " .. tostring(made))
    puppet.message("Built in the ghost's quality: Factorio wouldn't replace it by a " .. quality .. " one")
    return e
  end
  -- The game won't replace this one: the right building counts for more than the ghost's other settings.
  log("[factorio-3d-bridge] build: " .. spec.name .. " not replaced by a " .. quality .. " one, built anew with the ghost's "
    .. "recipe, wires and requests only: " .. tostring(made))
  if e.valid then
    e.destroy()
  end
  spec.fast_replace, spec.spill = nil, nil
  ok, made = pcall(surface.create_entity, spec)
  if not (ok and made) then
    log("[factorio-3d-bridge] build: " .. spec.name .. " not built: " .. tostring(made))
    return nil
  end
  give_kept(surface, made, kept)
  return made
end

-- Puts the equipment in a carriage's item (some mods give them a grid) into the carriage its ghost became, unless the
-- game brought it along: each piece where it was, with its charge, shield and fuel; what finds no room goes to the
-- character. As with a tank, the item's grid counts then, not the equipment the ghost wished for.
local function equip(c, made, stack)
  if not holds_equipment(stack) then
    return
  end
  local grid, brought = field(made, "grid"), false
  for _, eq in pairs(grid and grid.equipment or {}) do
    if eq.type == "equipment-ghost" then
      pcall(function() grid.take({ equipment = eq }) end)
    else
      brought = true
    end
  end
  if grid then
    pcall(function()
      local proxy = made.item_request_proxy
      local plans = proxy and requests_of(proxy, false)
      if plans and #plans > 0 then
        proxy.insert_plan = plans
      elseif plans then
        proxy.destroy()
      end
    end)
    if not brought then
      pcall(function() grid.clear() end) -- (should `take` leave a wished piece, it would be in the way)
    end
  end
  for _, eq in pairs(brought and {} or stack.grid.equipment) do
    if eq.type ~= "equipment-ghost" then
      local ok, put = pcall(function()
        return grid.put({ name = eq.name, quality = eq.quality.name, position = eq.position })
      end)
      put = ok and put or nil
      if put then
        for _, key in ipairs({ "energy", "shield" }) do
          pcall(function() put[key] = eq[key] end) -- (only a shield takes a shield)
        end
      else
        pcall(function() stacks.give_back(c, {}, eq.prototype.take_result.name, 1, eq.quality.name) end)
      end
      local from, to = field(eq, "burner"), put and field(put, "burner")
      for _, key in ipairs(from and { "inventory", "burnt_result_inventory" } or {}) do
        local inv, new = field(from, key), to and field(to, key)
        for i = 1, inv and #inv or 0 do
          if inv[i].valid_for_read and not (new and i <= #new and new[i].set_stack(inv[i])) then
            stacks.give_back(c, inv, inv[i].name, inv[i].count, inv[i].quality.name)
          end
        end
      end
      if from and to then
        pcall(function()
          to.currently_burning = from.currently_burning
          to.remaining_burning_fuel = from.remaining_burning_fuel
        end)
      end
    end
  end
end

-- Whether the game can put another quality of it in its place (a fast replace).
local function has_group(proto)
  return (field(proto, "fast_replaceable_group") or "") ~= ""
end

-- Whether a ghost can't be revived for this stack: what a vehicle's item holds would be gone, or it is of another quality
-- and the game couldn't replace the one revived (or would replace an underground's other end with it, or drop what a
-- vehicle is set to: measured in 2.1.28, a tank's and a spidertron's). Never a carriage's: only `revive` keeps its train's
-- schedule, group and interrupts.
local function not_by_revive(ghost, proto, stack, quality)
  if ROLLING_STOCK[proto.type] then
    return false
  end
  return holds_own(proto.type, stack)
    or quality_name(ghost) ~= quality and (not has_group(proto) or UNDERGROUND[proto.type] == true or OWN_DATA[proto.type] == true)
end

-- Fills a ghost with the building made out of the stack itself (create_entity's `item`): `revive` makes a new one and
-- knows nothing of the stack, so a vehicle's equipment was gone with it. The building gets the ghost's wires and
-- requests, and its settings where the item has none of its own (set_as_ghost; a grid the item brought stays as it is,
-- without the ghost's wishes for it). Run in under_buildings.keep, for what lies on the ground there. Nil, and nothing
-- changed, when the building can't stand there. A vehicle's ghost shows neither its filters, requests, name
-- nor grid (2.1.28), so the game revives it, untold of, for the settings to be read off what comes out; that one goes
-- again, or stays with the item's equipment in it when the item's own can't be made.
local function build_over_ghost(c, surface, ghost, proto, stack, quality, tags)
  local spec = { name = proto.name, position = ghost.position, direction = ghost.direction, force = c.force }
  local orientation = field(ghost, "orientation")
  if not surface.can_place_entity({ name = spec.name, position = spec.position, direction = spec.direction, force = c.force,
      build_check_type = defines.build_check_type.manual }) then
    return nil
  end
  spec.mirror = field(ghost, "mirroring") or nil
  spec.type = field(ghost, "belt_to_ground_type")
  spec.quality, spec.item, spec.raise_built = quality, stack, not tags
  spec.preserve_ghosts_and_corpses = true
  local say_gone = tracker.leaving({ ghost })
  local vehicle = OWN_DATA[proto.type]
  if vehicle then
    local okr, _, revived = pcall(function() return ghost.revive({ raise_revive = false }) end)
    if not (okr and revived) then
      return nil
    end
    ghost = revived
    spec.raise_built = false -- (told of once it stands alone, M.build)
  end
  local kept = kept_of(ghost, not holds_equipment(stack))
  local ok, made = pcall(surface.create_entity, spec)
  if not (ok and made) and vehicle then
    log("[factorio-3d-bridge] build: " .. spec.name .. " not made of its item: " .. tostring(made))
    puppet.message("Built as its ghost was: Factorio wouldn't build this one there")
    equip(c, ghost, stack)
    made = ghost
  elseif not (ok and made) then
    return nil
  end
  if proto.type == "car" and orientation then
    pcall(function() made.orientation = orientation end)
  end
  if ghost.valid and made ~= ghost then
    if made.valid then
      set_as_ghost(made, ghost, stack)
    end
    ghost.destroy()
  end
  say_gone()
  if made ~= ghost then
    give_kept(surface, made, kept)
  end
  if made.valid and not vehicle and not perf.on("events_enqueue") then
    tracker.everyone(tracker.changed, made) -- (its `add` went out as it was made, before it was set)
  end
  return made
end

---------------------------------------------------------------------------------------------

-- M2 (the owner: placing undergrounds over belts should remove the belts between them). Factorio's own rule, its
-- tips and tricks ("Fast replace belt & underground belt", base.cfg): "Any belts in between the entrance and exit of
-- the underground belt will be mined automatically. This fast replace feature also applies to pipe and
-- pipe-to-ground." What its developers have said of when (forum answers): only "simple" belts, the underground's
-- way and straight, with "no incoming side connections"; every tile between holding a pipe and none of them with a
-- perpendicular connection. So all or none: a gap, a curve, a belt the other way, a splitter, a ghost or a side-load
-- anywhere between and nothing goes. A player's build does it; a script's create_entity doesn't, with or without
-- `character` (measured in 2.1.24: the run stayed both ways), so for its player-less character the bridge mines them
-- into the character itself, items and all, as LuaControl.mine_entity does (measured: a belt's items come too; full,
-- forced, they spill), and says each at once.
local function on(e)
  return e and e.valid and e or nil
end

-- The other end of an underground belt or pipe-to-ground as the game connected it, or nil. (2.1's
-- underground_belt_neighbour, 2.0's neighbours; a pipe-to-ground's underground pipe connection's target.)
local function partner_of(e)
  if e.type == "underground-belt" then
    local ok, other = pcall(function() return e.underground_belt_neighbour end)
    if not ok then
      ok, other = pcall(function() return e.neighbours end)
    end
    return ok and on(other) or nil
  end
  local ok, conns = pcall(function() return e.get_fluid_box_pipe_connections(1) end)
  for _, conn in pairs(ok and conns or {}) do
    if conn.connection_type == "underground" and on(conn.target) then
      return conn.target
    end
  end
  return nil
end

-- What stands on the tile at `at` of `type` (one, or nil when none or several).
local function only_one(surface, at, type)
  local found = surface.find_entities_filtered({ position = at, type = type })
  if #found ~= 1 then
    return nil
  end
  return found[1]
end

-- A plain belt of the run: the run's way, straight, fed by nothing but `behind` (the belt before it in the run, or
-- the entrance, which feeds nothing on the surface).
local function plain_belt(b, way, behind)
  if b.direction ~= way or b.belt_shape ~= "straight" then
    return false
  end
  for _, input in pairs(b.belt_neighbours.inputs) do
    if not (input.valid and input.unit_number == behind.unit_number) then
      return false
    end
  end
  return true
end

-- A plain pipe of the run: whatever it connects to lies on the run's line (`horizontal`: its row).
local function plain_pipe(p, at, horizontal)
  local ok, conns = pcall(function() return p.get_fluid_box_pipe_connections(1) end)
  if not ok then
    return false
  end
  for _, conn in pairs(conns or {}) do
    if conn.target then
      local t = conn.target_position
      if (horizontal and t.y ~= at.y) or (not horizontal and t.x ~= at.x) then
        return false
      end
    end
  end
  return true
end

-- The belts (pipes) between `e`, just built, and its other end when every tile between holds a plain one of the
-- character's force; nil when there is none between or anything breaks the run.
local function run_between(c, e)
  local other = partner_of(e)
  if not other then
    return nil
  end
  local belt = e.type == "underground-belt"
  -- Walked from the entrance (a belt's input end) to the exit; a pipe's either way.
  local from, to = e, other
  if belt and e.belt_to_ground_type ~= "input" then
    from, to = other, e
  end
  local a, b = from.position, to.position
  local dx, dy = b.x - a.x, b.y - a.y
  if (dx ~= 0) == (dy ~= 0) then
    return nil
  end
  local n = math.floor(math.abs(dx + dy) + 0.5)
  local sx, sy = dx > 0 and 1 or dx < 0 and -1 or 0, dy > 0 and 1 or dy < 0 and -1 or 0
  local list, behind = {}, from
  for i = 1, n - 1 do
    local at = { x = a.x + sx * i, y = a.y + sy * i }
    local x = only_one(e.surface, at, belt and "transport-belt" or "pipe")
    if not (x and x.force == c.force) then
      return nil
    end
    if belt then
      if not plain_belt(x, from.direction, behind) then
        return nil
      end
    elseif not plain_pipe(x, at, sy == 0) then
      return nil
    end
    list[i] = x
    behind = x
  end
  return #list > 0 and list or nil
end

-- What a fast-replace takes away, noted while it stands. With an underground over an underground its other end too:
-- the game upgrades both when it can ("Fast replacing input piece of underground belt will also fast replace output
-- piece if possible", its changelog).
local function going(olds, proto)
  local gone = {}
  local function note(e, far)
    local product = far and (e.prototype.mineable_properties.products or {})[1]
    gone[#gone + 1] = { old = e, quality = quality_name(e),
      far = far and { x = e.position.x, y = e.position.y } or nil, item = product and product.name }
  end
  for _, old in ipairs(olds) do
    note(old, false)
    local other = UNDERGROUND[proto.type] and UNDERGROUND[old.type] and partner_of(old)
    if other then
      note(other, true)
    end
  end
  return gone
end

local function count_in(inventory, item_name, quality)
  return inventory.get_item_count({ name = item_name, quality = quality })
end

-- The other end the game replaced as well (`g`, of going): the clients hear of the new one, and it is paid for as the
-- first is. With none left in the inventory the old one the character got for it goes back instead, so that neither is
-- had for nothing.
local function pay_other_end(surface, proto, inventory, hs, item_name, quality, g)
  local new = same_entity(surface, proto, g.far)
  if not new then
    return
  end
  tracker.everyone(tracker.added, new)
  if count_in(inventory, item_name, quality) > 0 then
    puppet.take_held(inventory, hs, item_name, 1, quality)
  elseif g.item then
    puppet.take_held(inventory, nil, g.item, 1, g.quality)
  end
end

-- After the character built `e` (not over another underground, `upgrade`: that completes no new pair): the plain run
-- between its ends mined into the character, as Factorio's player build does.
local function clear_between(c, e, upgrade)
  if upgrade or not (perf.on("under_clear") and e and e.valid and UNDERGROUND[e.type]) then
    return
  end
  local ok, list = pcall(run_between, c, e)
  if not ok then
    log("[factorio-3d-bridge] under_clear: " .. tostring(list))
    return
  end
  if list then
    puppet.mine_for_build(c, list)
  end
end

---------------------------------------------------------------------------------------------

-- Whether a tile under the footprint is one the entity can't stand on (empty space round a
-- platform, water): the script check below doesn't look at tiles (2.1.23 answers true over space).
local function on_bad_tiles(surface, proto, position, direction)
  local ok, mask = pcall(function() return proto.collision_mask end)
  local layers = ok and mask and mask.layers
  if not layers or next(layers) == nil then
    return false
  end
  local w, h = proto.tile_width, proto.tile_height
  if direction == defines.direction.east or direction == defines.direction.west then
    w, h = h, w
  end
  local okc, n = pcall(function()
    return surface.count_tiles_filtered({
      area = { { position.x - w / 2 + 0.1, position.y - h / 2 + 0.1 }, { position.x + w / 2 - 0.1, position.y + h / 2 - 0.1 } },
      collision_mask = layers, limit = 1,
    })
  end)
  return okc and n > 0
end

-- Factorio's manual check, and where the force hasn't charted the chunk (a headless server charts
-- nothing by itself) the script check, which leaves out what manual checks for: the tiles and the
-- surface's conditions (a chest needs gravity, so not on a platform) are checked here instead.
-- Without them ghosts went onto empty space or broke a platform's rules and never got built (F6).
local function can_place(surface, proto, position, direction, force, check)
  local spec = { name = proto.name, position = position, direction = direction, force = force, build_check_type = check }
  if surface.can_place_entity(spec) then
    return true
  end
  if force.is_chunk_charted(surface, { math.floor(position.x / 32), math.floor(position.y / 32) }) then
    return false
  end
  if space.cant_build(surface, proto) or on_bad_tiles(surface, proto, position, direction) then
    return false
  end
  spec.build_check_type = defines.build_check_type.script
  return surface.can_place_entity(spec)
end

-- Why Factorio refused to build `proto` at `position`, in its words where the bridge can tell: the planet's conditions
-- (Space Age), or what build_refusal.lua finds: the ground, what is in the way, what a drill, signal or landing pad
-- lacks. Returns the English and Factorio's own text (nil for the planet's conditions, which say more than the game).
local function refusal(surface, proto, position, force, direction, mirror)
  local planet = space.cant_build(surface, proto)
  if planet then
    return planet
  end
  return build_refusal.entity(surface, proto, position, direction, force, mirror)
end

local function footprint_box(proto, position, direction)
  local w, h = proto.tile_width, proto.tile_height
  if direction == defines.direction.east or direction == defines.direction.west then
    w, h = h, w
  end
  local hx, hy = math.max(w / 2 - 0.05, 0.05), math.max(h / 2 - 0.05, 0.05)
  return { { position.x - hx, position.y - hy }, { position.x + hx, position.y + hy } }
end

-- Why a carriage's ghost can't be filled in: none of its rails is built yet, or something is in the way.
local function stock_ghost_refusal(surface, ghost, proto, force)
  if #surface.find_entities_filtered({ area = ghost.bounding_box, type = all_rail_types(), limit = 1 }) == 0 then
    return build_refusal.off_rails(proto)
  end
  return refusal(surface, proto, ghost.position, force, ghost.direction)
end

-- The ghosts a build stands on go. A carriage's ghost stays, whatever is built (rails under a pasted train, another
-- carriage beside it): what the blueprint gave it would go without a word. Only another carriage's ghost (`as_ghost`)
-- takes its place. True when one stayed: the build is then made with preserve_ghosts_and_corpses, or the game itself
-- could remove it. True for every carriage: on a diagonal rail it reaches out of the box looked through here.
local function destroy_colliding_ghosts(surface, proto, position, direction, force, as_ghost)
  local replaces_stock = as_ghost and ROLLING_STOCK[proto.type]
  local kept = ROLLING_STOCK[proto.type] and not as_ghost or nil
  if (proto.tile_width or 0) <= 0 or (proto.tile_height or 0) <= 0 then
    return kept
  end
  local elevated = string.sub(proto.type or "", 1, 9) == "elevated-"
  local box = footprint_box(proto, position, direction)
  for _, g in pairs(surface.find_entities_filtered({ area = box, type = "entity-ghost", force = force })) do
    if g.valid and ROLLING_STOCK[g.ghost_type] and not replaces_stock then
      kept = true
    elseif g.valid and not elevated and string.sub(g.ghost_type or "", 1, 9) ~= "elevated-" then
      local gone = tracker.leaving({ g })
      g.destroy()
      gone()
    end
  end
  return kept
end

local CHEST_TYPES = { container = true, ["logistic-container"] = true }
local function upgrade_compatible(t1, t2)
  return t1 == t2 or (CHEST_TYPES[t1] and CHEST_TYPES[t2])
end

-- Snapshots force-owned entities in `olds` that differ in prototype or quality from `(proto, quality)`
-- so Q10 can record a fast-replace upgrade/downgrade undo entry if they are replaced.
local function fast_replace_snaps_from(olds, proto, quality, force)
  if not perf.on("undo_planners_rich") then
    return nil
  end
  local snaps = {}
  for _, old in ipairs(olds or {}) do
    if old.valid and old.force == force and old.type ~= "entity-ghost" then
      local oq = quality_name(old)
      if old.name ~= proto.name or oq ~= quality then
        snaps[#snaps + 1] = {
          e = old,
          name = old.name,
          type = old.type,
          quality = oq,
          position = { x = old.position.x, y = old.position.y },
        }
      end
    end
  end
  return #snaps > 0 and snaps or nil
end

local function record_fast_replace(c, surface, snaps, new_e, stroke)
  if not (snaps and new_e and new_e.valid and perf.on("undo_planners_rich")) then
    return
  end
  local nq = quality_name(new_e)
  local np = new_e.position
  local recs = {}
  for _, s in ipairs(snaps) do
    if not s.e.valid and upgrade_compatible(s.type, new_e.type)
        and math.abs(s.position.x - np.x) < 0.1 and math.abs(s.position.y - np.y) < 0.1
        and (s.name ~= new_e.name or s.quality ~= nq) then
      recs[#recs + 1] = {
        e = new_e,
        from = { name = s.name, quality = s.quality },
        to = { name = new_e.name, quality = nq },
        position = { x = np.x, y = np.y },
        surface = surface.index,
        nm = new_e.name,
      }
    end
  end
  if #recs > 0 then
    history.fast_replace(c, recs, stroke)
  end
end

-- A faster (or slower) underground belt over one end of a pair: the game's own fast replace changes the other end too
-- when the player has the item and the new kind reaches that far; a script's create_entity changes only the one, which
-- leaves two ends that don't join. So the other one (`old`) is replaced here, as it was (entrance or exit), and paid for.
local function replace_other_end(c, surface, proto, inventory, hs, item_name, quality, old, first, stroke)
  local reach = select(2, pcall(function() return proto.max_underground_distance end))
  local apart = math.abs(old.position.x - first.position.x) + math.abs(old.position.y - first.position.y)
  if type(reach) ~= "number" or apart > reach or count_in(inventory, item_name, quality) == 0 or stacks.taken_bare(old) then
    return
  end
  local snaps = fast_replace_snaps_from({ old }, proto, quality, c.force)
  local say_gone = tracker.leaving({ old })
  local had = count_in(inventory, item_name, quality)
  local new = surface.create_entity({ name = proto.name, position = old.position, direction = old.direction,
    type = old.belt_to_ground_type, force = c.force, quality = quality ~= "normal" and quality or nil,
    fast_replace = true, character = c, raise_built = true, preserve_ghosts_and_corpses = true })
  if not new then
    return
  end
  say_gone()
  tracker.everyone(tracker.added, new)
  -- (The docs don't say whether the game takes the item itself: paid for only if it didn't, as the first end.)
  if count_in(inventory, item_name, quality) >= had then
    puppet.take_held(inventory, hs, item_name, 1, quality)
  end
  record_fast_replace(c, surface, snaps, new, stroke)
end

-- A ghost of the entity for robots to build (Shift+click, or a pipette with none in the
-- inventory), like a player's; no reach limit and no item needed. Forced (`bm = 1`, Q5) marks
-- colliding trees, rocks, plants and — when cliff_deconstruction_enabled — cliffs for
-- deconstruction; super-forced (`bm = 2` / `sf = 1`) marks buildings too.
local NATURAL_OBSTACLES = { tree = true, ["simple-entity"] = true, plant = true }
local NON_BLOCKING_TYPES = { resource = true, ["entity-ghost"] = true, ["tile-ghost"] = true, character = true, ["item-entity"] = true, corpse = true }
-- `stroke` (`st`): the client's number for a drag, all of it one undo entry; without it (an older client, or its own undo
-- putting back what it mined) a plain ghost is not remembered.
local function build_ghost(c, proto, position, direction, mirror, super, ghost_quality, bm, stroke)
  local surface = puppet.surface(c)
  ghost_quality = ghost_quality or "normal"
  if not map.check_charted(c, position) then
    return
  end
  local existing_ghost = ghost_at(surface, proto, position, c.force)
  if existing_ghost and quality_name(existing_ghost) == ghost_quality then
    return
  end
  local existing_same = same_entity(surface, proto, position)
  if not (bm == 2 or super) and existing_same and quality_name(existing_same) == ghost_quality
      and (existing_same.direction == direction or not proto.supports_direction) then
    return
  end
  local utype = proto.type == "underground-belt" and underground_type(surface, proto, position, direction) or nil
  local forced_on = perf.on("forced_ghost")
  if forced_on then
    local mode = nil
    if bm == 2 or super then
      mode = defines.build_mode.superforced
    elseif bm == 1 then
      mode = defines.build_mode.forced
    end
    if mode ~= nil then
      local ghosts, err = planners.place_ghost_mode(c, proto, position, direction, mode, {
        quality = ghost_quality,
        mirror = mirror,
        underground_type = utype,
        stroke = stroke,
      })
      if ghosts ~= nil then
        if #ghosts == 0 then
          puppet.refuse(refusal(surface, proto, position, c.force, direction, mirror))
        end
        return
      end
      if err == "uncharted" then
        return
      end
      -- Prototype couldn't be placed via a blueprint: fall through to the direct fallback below.
    end
  end
  local spec = { name = "entity-ghost", inner_name = proto.name, position = position, direction = direction,
    force = c.force, raise_built = true }
  if mirror then
    spec.mirror = true
  end
  if utype then
    spec.type = utype
  end
  if ghost_quality ~= "normal" then
    spec.quality = ghost_quality
  end
  if (super or (forced_on and bm == 2))
      and not can_place(surface, proto, position, direction, c.force, defines.build_check_type.manual_ghost) then
    local w, h = proto.tile_width or 0, proto.tile_height or 0
    if direction == defines.direction.east or direction == defines.direction.west then
      w, h = h, w
    end
    if w > 0 and h > 0 then
      local area = { { position.x - w / 2 + 0.1, position.y - h / 2 + 0.1 },
        { position.x + w / 2 - 0.1, position.y + h / 2 - 0.1 } }
      tracker.deconstructing(surface, area, c.force, function()
        surface.deconstruct_area({ area = area, force = c.force })
      end)
    end
    if surface.create_entity(spec) then
      return
    end
  elseif forced_on and bm == 1
      and not can_place(surface, proto, position, direction, c.force, defines.build_check_type.manual_ghost) then
    local ok_cde, cde = pcall(function() return c.force.cliff_deconstruction_enabled end)
    local cliff_ok = ok_cde and cde == true
    local w, h = proto.tile_width or 0, proto.tile_height or 0
    if direction == defines.direction.east or direction == defines.direction.west then
      w, h = h, w
    end
    if w > 0 and h > 0 then
      local area = { { position.x - w / 2 + 0.1, position.y - h / 2 + 0.1 },
        { position.x + w / 2 - 0.1, position.y + h / 2 - 0.1 } }
      local to_mark = {}
      local blocked_by_other = false
      for _, e in pairs(surface.find_entities_filtered({ area = area })) do
        if e.valid then
          if NATURAL_OBSTACLES[e.type] then
            to_mark[#to_mark + 1] = e
          elseif e.type == "cliff" then
            if cliff_ok then
              to_mark[#to_mark + 1] = e
            else
              return puppet.refuse(refusal(surface, proto, position, c.force, direction, mirror))
            end
          elseif not NON_BLOCKING_TYPES[e.type] then
            blocked_by_other = true
            break
          end
        end
      end
      if not blocked_by_other and #to_mark > 0 then
        local tile_blocked = false
        local ok_cm, cm = pcall(function() return proto.collision_mask and proto.collision_mask.layers end)
        if ok_cm and type(cm) == "table" and cm.water_tile then
          local tx1, ty1 = math.floor(area[1][1]), math.floor(area[1][2])
          local tx2, ty2 = math.floor(area[2][1]), math.floor(area[2][2])
          for ty = ty1, ty2 do
            for tx = tx1, tx2 do
              local ok_gt, tile = pcall(function() return surface.get_tile(tx, ty) end)
              if ok_gt and tile and tile.valid then
                local ok_tc, tcm = pcall(function() return tile.prototype.collision_mask and tile.prototype.collision_mask.layers end)
                if ok_tc and type(tcm) == "table" and tcm.water_tile then
                  tile_blocked = true
                  break
                end
              end
            end
            if tile_blocked then
              break
            end
          end
        end
        if not tile_blocked then
          for _, e in ipairs(to_mark) do
            pcall(function() e.order_deconstruction(c.force) end)
          end
          if surface.create_entity(spec) then
            return
          end
        end
      end
    end
  end
  -- (2.1.28, measured: the manual check refuses what is marked for deconstruction, the ghost one other ghosts, which
  -- go below. Either will do.)
  if not (can_place(surface, proto, position, direction, c.force, defines.build_check_type.manual)
      or can_place(surface, proto, position, direction, c.force, defines.build_check_type.manual_ghost)) then
    return puppet.refuse(refusal(surface, proto, position, c.force, direction, mirror))
  end
  spec.preserve_ghosts_and_corpses = destroy_colliding_ghosts(surface, proto, position, direction, c.force, true)
  local made = surface.create_entity(spec)
  if not made then
    puppet.refuse(refusal(surface, proto, position, c.force, direction, mirror))
  elseif stroke ~= nil and perf.on("ghost_undo") then
    spec.force, spec.raise_built = nil, nil
    history.ghost(c, made, spec, stroke, surface.index)
  end
end

local function stamp_turret_color(entity, c)
  if not (entity and entity.valid and world_chunk.TURRET_TYPES[entity.type]) or not perf.on("turret_color") then
    return
  end
  local ok_u, u = pcall(function() return entity.last_user end)
  if ok_u and u then
    return
  end
  local ok_un, unit = pcall(function() return entity.unit_number end)
  local ok_col, col = pcall(function() return c.color end)
  if not (ok_un and unit and ok_col and col) then
    return
  end
  local s = storage.f3d
  s.turret_colors = s.turret_colors or {}
  s.turret_colors[unit] = { r = col.r or 0, g = col.g or 0, b = col.b or 0, a = col.a or 1 }
  -- If events_enqueue was off, script_raised_built / script_raised_revive already serialized
  -- before create_entity / revive returned; emit an update now with the stamped colour.
  if not perf.on("events_enqueue") then
    tracker.changed(entity)
  end
end

-- Building one of these over the very same one says nothing: lines of them start on, end on and cross what stands.
-- Anything else that already stands there is in the way, but for what the same drag just built or was told of
-- (storage.f3d.built_stroke).
local DRAGGED_OVER = { pipe = true, ["pipe-to-ground"] = true, ["heat-pipe"] = true, wall = true }
for t in pairs(registry.BELT_SET) do
  DRAGGED_OVER[t] = true
end
for _, t in ipairs(ALL_RAIL_TYPE_LIST) do
  DRAGGED_OVER[t] = true
end

-- {item, x, y (fixed cursor position), d, q? (quality), ghost? (1: a ghost), sf? (1: super-forced
-- ghost), bm? (0 normal, 1 forced, 2 super-forced), st? (drag stroke id), m? (1: flipped),
-- hs? (the main inventory slot the client's hand holds it from: that stack pays, L7)}: places one
-- of the item's entity.
function M.build(cmd)
  local c = puppet.get()
  if not c then
    return
  end
  local item_name = tostring(cmd.item or "")
  local item = prototypes.item[item_name]
  local proto = item and registry.place_result(item)
  if not proto then
    return puppet.refuse("Can't build " .. item_name)
  end
  local inventory = c.get_main_inventory()
  local quality = inventory and pick_quality(inventory, item_name,
    (cmd.q and tostring(cmd.q)) or puppet.held_quality(inventory, cmd.hs, item_name) or nil)
  local held = quality and puppet.held_stack(inventory, cmd.hs, item_name, quality) or nil
  if not quality and cmd.ghost ~= 1 then
    return puppet.refuse_any("You have no " .. item_name)
  end
  local fx, fy = tonumber(cmd.x), tonumber(cmd.y)
  if not fx or not fy then
    return
  end
  local direction = math.floor(tonumber(cmd.d) or 0) % 16
  local w, h = proto.tile_width, proto.tile_height
  if direction == defines.direction.east or direction == defines.direction.west then
    w, h = h, w
  end
  local grid = grid_size(proto)
  local position = { x = snap(fx / 256, w, grid), y = snap(fy / 256, h, grid) }
  local surface = puppet.surface(c)
  local ghost_quality = (cmd.q and tostring(cmd.q))
    or (inventory and puppet.held_quality and puppet.held_quality(inventory, cmd.hs, item_name))
    or "normal"
  local stock_ghost
  if ROLLING_STOCK[proto.type] then
    local old = cmd.ghost ~= 1 and quality and perf.on("stock_replace")
      and stock_under(surface, proto, quality, { x = fx / 256, y = fy / 256 }, c.force) or nil
    if old then
      w, h = proto.tile_width, proto.tile_height
      if math.abs(math.sin(old.orientation * 2 * math.pi)) > 0.7 then
        w, h = h, w
      end
      if not puppet.in_build_reach(c, old.position, w, h) then
        return puppet.refuse("Out of reach")
      end
      local bare = stacks.taken_bare(old)
      if bare then
        return puppet.refuse(bare)
      end
      local old_snaps = fast_replace_snaps_from({ old }, proto, quality, c.force)
      local spec = { name = proto.name, position = old.position, orientation = old.orientation, force = c.force,
        fast_replace = true, character = c, raise_built = true, preserve_ghosts_and_corpses = true }
      if quality ~= "normal" then
        spec.quality = quality
      end
      local slot
      spec.item, slot = paying_stack(inventory, held, cmd.hs, item_name, quality)
      local tags = stacks.tags_of(spec.item)
      spec.raise_built = not tags
      local train = lone_train(old)
      local ok, made = pcall(surface.create_entity, spec)
      if not (ok and made) then
        return puppet.refuse(build_refusal.nowhere())
      end
      give_train(made, train)
      puppet.take_held(inventory, slot, item_name, 1, quality)
      tell_tags(made, tags)
      record_fast_replace(c, surface, old_snaps, made, cmd.st)
      return
    end
    stock_ghost = stock_ghost_under(surface, proto, { x = fx / 256, y = fy / 256 }, c.force)
    if stock_ghost then
      if cmd.ghost == 1 then -- there already, and it keeps what the blueprint gave it
        local there = quality_name(stock_ghost)
        if there ~= ghost_quality then
          puppet.refuse("There is a ghost of " .. there .. " quality already")
        end
        return
      end
      position, direction = stock_ghost.position, stock_ghost.direction
    else
      position, direction = on_rail(surface, { x = fx / 256, y = fy / 256 }, direction)
      if not position then
        return puppet.refuse(build_refusal.off_rails(proto))
      end
    end
    w, h = proto.tile_width, proto.tile_height -- (as the rail turns it, not as the client held it)
    local turned = stock_ghost and field(stock_ghost, "orientation") or direction / 16
    if math.abs(math.sin(turned * 2 * math.pi)) > 0.7 then
      w, h = h, w
    end
  end
  local vehicle_ghost = OWN_DATA[proto.type] and vehicle_ghost_under(surface, proto, { x = fx / 256, y = fy / 256 }, c.force)
  if vehicle_ghost then
    position, direction = vehicle_ghost.position, vehicle_ghost.direction
  end
  if RAIL_SNAP[proto.type] then
    local at, facing = snap_to_rail(surface, proto, { x = fx / 256, y = fy / 256 }, direction, c.force, cmd.ghost == 1)
    if at then
      position, direction = at, facing
    end
  end
  if cmd.ghost == 1 then
    return build_ghost(c, proto, position, direction, cmd.m == 1, cmd.sf == 1, ghost_quality, tonumber(cmd.bm), tonumber(cmd.st))
  end
  if not puppet.in_build_reach(c, position, w, h) then
    return puppet.refuse("Out of reach")
  end

  -- With a player to act as, build from their cursor, so Factorio raises on_built_entity for other
  -- mods and applies its own rules (fast-replace, ghosts, undergrounds); see as_player.lua.
  local same_first = same_entity(surface, proto, position)
  if not (same_first and quality_name(same_first) == quality) and not ROLLING_STOCK[proto.type] then
    local ap_snaps = fast_replace_snaps_from(replaced_entities(surface, proto, position, w, h), proto, quality, c.force)
    local built = as_player.build(c, item_name, quality, position, direction, cmd.m == 1, surface, held)
    if built ~= nil then
      if built then
        local built_ent = same_entity(surface, proto, position)
        stamp_turret_color(built_ent, c)
        storage.f3d.built_stroke = cmd.st
        if ap_snaps then
          record_fast_replace(c, surface, ap_snaps, built_ent, cmd.st)
        end
      elseif puppet.in_build_reach(c, position, w, h, true) then
        puppet.refuse(refusal(surface, proto, position, c.force, direction, cmd.m == 1))
      else
        puppet.refuse("Out of reach") -- (the game measures from where the character is now, not from where it was drawn)
      end
      return
    end
  end

  -- Building over a ghost of it fills the ghost in (keeping its settings), like a player does.
  local ghost = stock_ghost or vehicle_ghost or not OWN_DATA[proto.type] and ghost_at(surface, proto, position, c.force) or nil
  local paying, slot = paying_stack(inventory, held, cmd.hs, item_name, quality)
  -- The item's own data before the ghost's: the item is what gets spent.
  local own = stacks.tags_of(paying)
  local tags = own or ghost and field(ghost, "tags") or nil
  if stock_ghost and quality_name(stock_ghost) ~= quality and not has_group(proto) then
    return puppet.refuse("This ghost needs one of " .. quality_name(stock_ghost) .. " quality") -- (see in_quality)
  end
  if ghost and not_by_revive(ghost, proto, paying, quality) then
    local made = under_buildings.keep(surface, ghost.bounding_box, c, function()
      return build_over_ghost(c, surface, ghost, proto, paying, quality, tags)
    end)
    if made then
      stamp_turret_color(made, c)
      storage.f3d.built_stroke = cmd.st
      puppet.take_held(inventory, slot, item_name, 1, quality)
      tell_tags(made, tags, OWN_DATA[proto.type])
      clear_between(c, made, false)
      return
    end
  elseif ghost then
    local gone = tracker.leaving({ ghost })
    local health = health_of(paying, "health")
    local as_is = quality_name(ghost) == quality
    local told = as_is and not own and not (stock_ghost and holds_equipment(paying)) -- (the ghost's own tags go with it)
    local filled = false
    local revived = under_buildings.keep(surface, ghost.bounding_box, c, function()
      local ok, _, made = pcall(function() return ghost.revive({ raise_revive = told }) end)
      filled = ok and made ~= nil
      if filled and not as_is then
        return in_quality(surface, made, paying, quality, tags)
      end
      return filled and made or nil
    end)
    if filled then
      if stock_ghost and revived then
        equip(c, revived, paying)
      end
      stamp_turret_color(revived, c)
      storage.f3d.built_stroke = cmd.st
      gone()
    end
    if filled and not revived then
      return puppet.refuse(build_refusal.nowhere())
    end
    if filled then
      if health < 1 then
        pcall(function() revived.health = revived.max_health * health end)
      end
      puppet.take_held(inventory, slot, item_name, 1, quality)
      if not told then
        tell_tags(revived, tags, stock_ghost ~= nil)
      end
      clear_between(c, revived, false)
      return
    end
  end

  if stock_ghost and stock_ghost.valid then
    return puppet.refuse(stock_ghost_refusal(surface, stock_ghost, proto, c.force)) -- (not a bare one in its place)
  end
  if vehicle_ghost and vehicle_ghost.valid then
    return puppet.refuse(refusal(surface, proto, position, c.force, direction)) -- (nor a vehicle)
  end

  -- The same entity already there: turn it (like building a belt over itself), costing nothing.
  local same = same_entity(surface, proto, position)
  if same and quality_name(same) == quality then
    if same.direction ~= direction and same.rotatable and same.force == c.force then
      same.direction = direction
      tracker.everyone(tracker.changed, same)
    elseif not DRAGGED_OVER[same.type] and not (cmd.st ~= nil and storage.f3d.built_stroke == cmd.st) then
      storage.f3d.built_stroke = cmd.st -- (said once a drag: a row of them is one mistake)
      puppet.refuse(build_refusal.in_the_way(same))
    end
    return
  end

  local olds = replaced_entities(surface, proto, position, w, h)
  local build_dir = direction

  local spec = { name = proto.name, position = position, direction = build_dir, force = c.force, raise_built = not tags }
  if cmd.m == 1 then
    spec.mirror = true
  end
  if proto.type == "underground-belt" then
    spec.type = underground_type(surface, proto, position, build_dir)
  end
  if quality ~= "normal" then
    spec.quality = quality
  end
  spec.item = paying
  -- Fast-replace first: can_place_entity also answers true where the entity would replace what
  -- stands there (2.1), but create_entity without fast_replace then builds nothing.
  local entity
  local upgrade = false
  local fr_snaps = nil
  local other_ends, left_behind = {}, {}
  local left -- (how many the build itself left in the bag, before it gets what lay there)
  local function make()
    local made = surface.create_entity(spec)
    left = count_in(inventory, item_name, quality)
    return made
  end
  local in_place = replaced_in_place(olds, proto, position, build_dir, c.force)
  -- (An underground replaced where it stands, facing as it did, stays the entrance or the exit it was.)
  if in_place and in_place.type == "underground-belt" and in_place.direction == build_dir then
    spec.type = in_place.belt_to_ground_type
  end
  if #olds > 0 and (in_place
      or surface.can_fast_replace({ name = proto.name, position = position, direction = build_dir, force = c.force })) then
    -- The character's own fast-replace: the game hands it the old building and all the new one can't hold (a bigger
    -- chest's other stacks, modules, fuel, a belt's items), as it does a player. Without `character` the script's
    -- `spill = false` deleted those. Only the old ones' removal is ours to report: the game raises no event for it.
    for _, old in ipairs(olds) do
      local bare = stacks.taken_bare(old)
      if bare then
        return puppet.refuse(bare)
      end
    end
    fr_snaps = fast_replace_snaps_from(olds, proto, quality, c.force)
    for _, old in ipairs(olds) do
      upgrade = upgrade or UNDERGROUND[old.type] == true
    end
    local gone, leaving = going(olds, proto), {}
    for i, g in ipairs(gone) do
      leaving[i] = g.old
    end
    local say_gone = tracker.leaving(leaving)
    spec.fast_replace = true
    spec.character = c
    spec.preserve_ghosts_and_corpses = destroy_colliding_ghosts(surface, proto, position, build_dir, c.force)
    local had = count_in(inventory, item_name, quality)
    entity = under_buildings.keep(surface, footprint_box(proto, position, build_dir), c, make)
    if entity then
      -- (Should the game itself take the second end out of the inventory, it is paid for.)
      local paid = left < had
      say_gone()
      for _, g in ipairs(gone) do
        if not g.old.valid then
          if g.far and not paid then
            other_ends[#other_ends + 1] = g
          end
        elseif g.far and g.old.type == "underground-belt" and proto.type == g.old.type and g.old.name ~= proto.name
            -- (Only when the new end can join it: built another way, the game leaves the other one.)
            and g.old.direction == entity.direction and g.old.belt_to_ground_type ~= entity.belt_to_ground_type then
          left_behind[#left_behind + 1] = g.old
        end
      end
    end
  elseif surface.can_place_entity({
    name = proto.name, position = position, direction = build_dir, force = c.force,
    build_check_type = defines.build_check_type.manual,
  }) then
    spec.preserve_ghosts_and_corpses = destroy_colliding_ghosts(surface, proto, position, build_dir, c.force)
    entity = under_buildings.keep(surface, footprint_box(proto, position, build_dir), c, make)
  else
    -- Space Age: the planet's pressure, gravity or magnetic field may be what forbids it.
    return puppet.refuse(refusal(surface, proto, position, c.force, direction, cmd.m == 1))
  end
  if not entity then
    return puppet.refuse(build_refusal.nowhere())
  end
  stamp_turret_color(entity, c)
  storage.f3d.built_stroke = cmd.st
  puppet.take_held(inventory, slot, item_name, 1, quality)
  tell_tags(entity, tags) -- (a ghost's too: one that couldn't be filled in went as this was built)
  for _, g in ipairs(other_ends) do
    pay_other_end(surface, proto, inventory, slot, item_name, quality, g)
  end
  record_fast_replace(c, surface, fr_snaps, entity, cmd.st)
  for _, old in ipairs(left_behind) do
    replace_other_end(c, surface, proto, inventory, slot, item_name, quality, old, entity, cmd.st)
  end
  clear_between(c, entity, upgrade)
end

return M
