-- Tiles from the character's inventory, as a player paints them: stone brick, concrete, landfill,
-- foundation and the rest, in a square brush (Factorio's "larger/smaller tile area"); tile ghosts
-- for the robots; and mining placed tiles back. Also `iuse`, what the client needs to know about
-- items that aren't built as entities (tiles, capsules, rail planners) and the parts drag
-- building puts in by itself (a belt's underground, a pipe's pipe-to-ground).
--
-- QOL U1: tiles laid and removed are undo entries (history.lua, `tiles` / `tile removal`), one per
-- drag of the brush (the client's `st`), as Factorio 2.0's built-tile and removed-tile undo
-- actions. As Factorio undoes a player's building with deconstruction orders and a removal with
-- ghosts: undoing a placement marks the tile for deconstruction (or, where it went over another
-- placed tile, which deconstructing wouldn't bring back, puts a ghost of that one over it) and takes
-- the placement's own ghosts away; undoing a removal puts a ghost of the tile (or of the removed
-- ghost) back. Redo the other way round. `/f3d-perf undo_wires_tiles off`: not remembered, as before.

local registry = require("scripts.registry")
local transport = require("scripts.transport")
local puppet = require("scripts.puppet")
local world = require("scripts.world")
local map = require("scripts.map")
local teams = require("scripts.map_teams")
local tracker = require("scripts.tracker")
local history = require("scripts.history")
local perf = require("scripts.perf")
local build_refusal = require("scripts.build_refusal")

local M = {}

M.MAX_BRUSH = 32 -- the client clamps too; a bigger brush only costs more script time

local function placement(item_name)
  local item = prototypes.item[item_name]
  if not item then
    return nil
  end
  local ok, r = pcall(function() return item.place_as_tile_result end)
  return ok and r or nil
end

local function intersects(a, b)
  for layer in pairs(a or {}) do
    if b and b[layer] then
      return true
    end
  end
  return false
end

-- Whether an item's tile may go on a tile, by its place_as_tile condition: the tile it goes on
-- must not collide with the condition's layers (inverted: must), and when a tile_condition list is
-- given, must be one of those.
local function allowed_on(result, tile_proto)
  local mask = tile_proto.collision_mask
  local hit = intersects(result.condition and result.condition.layers, mask and mask.layers)
  if hit ~= (result.invert == true) then
    return false
  end
  local list = result.tile_condition
  if list and #list > 0 then
    for _, t in pairs(list) do
      if t.name == tile_proto.name then
        return true
      end
    end
    return false
  end
  return true
end

-- The tile an item paints: hazard concrete's other direction when `alt` (R turns the stripes).
local function tile_for(result, alt)
  local tile = result.result
  if alt then
    local ok, other = pcall(function() return tile.next_direction end)
    if ok and other then
      return other
    end
  end
  return tile
end

-- The tile positions of an n-tile square brush at (x, y): odd sizes centre on the tile under the
-- cursor, even sizes on the nearest tile corner, as in Factorio.
function M.brush(x, y, n)
  local x0, y0
  if n % 2 == 1 then
    x0, y0 = math.floor(x) - (n - 1) / 2, math.floor(y) - (n - 1) / 2
  else
    x0, y0 = math.floor(x + 0.5) - n / 2, math.floor(y + 0.5) - n / 2
  end
  local out = {}
  for dy = 0, n - 1 do
    for dx = 0, n - 1 do
      out[#out + 1] = { x = x0 + dx, y = y0 + dy }
    end
  end
  return out
end

local function in_reach(c, p)
  if storage.f3d.act_si then
    return false -- from the remote view on another surface only ghosts go down
  end
  return puppet.in_build_reach(c, { x = p.x + 0.5, y = p.y + 0.5 }, 1, 1)
end

-- An entity in the way of the new tile (an entity that collides with it), so the tile isn't laid.
local function blocked(surface, tile_proto, p)
  local mask = tile_proto.collision_mask
  local layers = {}
  for layer in pairs(mask and mask.layers or {}) do
    layers[#layers + 1] = layer
  end
  if #layers == 0 then
    return false
  end
  local ok, n = pcall(function()
    return surface.count_entities_filtered({
      area = { { p.x + 0.05, p.y + 0.05 }, { p.x + 0.95, p.y + 0.95 } },
      collision_mask = layers, limit = 1,
    })
  end)
  return ok and n > 0
end

-- Items go to the character; what doesn't fit is spilled at its feet.
local function give(c, stack)
  local inserted = c.insert(stack)
  if inserted < stack.count then
    stack.count = stack.count - inserted
    pcall(function() c.surface.spill_item_stack({ position = c.position, stack = stack }) end)
  end
end

local function ghost_tile(surface, force, name, p)
  local ok = pcall(function()
    surface.create_entity({ name = "tile-ghost", inner_name = name, position = { p.x + 0.5, p.y + 0.5 }, force = force,
      raise_built = true })
  end)
  return ok
end

-- Takes the force's tile ghosts (of `name` only, when given) off a tile, telling every client.
local function remove_ghosts(surface, force, p, name)
  for _, g in pairs(surface.get_tile(p.x, p.y).get_tile_ghosts(force)) do
    if g.valid and (name == nil or g.ghost_name == name) then
      local gone = tracker.leaving({ g })
      g.destroy()
      gone()
    end
  end
end

local function has_ghost(surface, force, p, name)
  for _, g in pairs(surface.get_tile(p.x, p.y).get_tile_ghosts(force)) do
    if g.valid and g.ghost_name == name then
      return true
    end
  end
  return false
end

---------------------------------------------------------------------------------------------
-- Undo (history.lua): an entry's list holds {x, y, s (surface index), nm (the tile's name for
-- `hist`)} and, for a placement, new (the tile laid), old (the one it went over), ghost (true: a
-- ghost was placed); for a removal, old (the tile mined) and under (what it left), or ghost (the
-- name of the ghost taken away).

local function remember(what, c, list, stroke)
  if #list > 0 and perf.on("undo_wires_tiles") then
    history.record_stroke({ what = what, force = c.force.name, list = list }, tonumber(stroke))
  end
end

-- Whether a tile is one an item places (robots can build its ghost).
local function placeable(name)
  local proto = prototypes.tile[name]
  local ok, items = pcall(function() return proto.items_to_place_this end)
  return ok and items ~= nil and #items > 0
end

local function order_deconstruction(tile, force)
  pcall(function() tile.order_deconstruction(force) end)
end

local function hidden_under(tile)
  local ok, hidden = pcall(function() return tile.hidden_tile end)
  return ok and hidden or nil
end

local function reverse_placed(surface, force, rec, back)
  if back then
    if rec.ghost then
      remove_ghosts(surface, force, rec, rec.new)
    end
    local tile = surface.get_tile(rec.x, rec.y)
    if tile.name ~= rec.new then
      return -- not built (yet), or changed since
    end
    if rec.old ~= hidden_under(tile) and placeable(rec.old) then
      ghost_tile(surface, force, rec.old, rec)
    else
      order_deconstruction(tile, force)
    end
    return
  end
  remove_ghosts(surface, force, rec, rec.old) -- the undo's ghost of the tile it went over
  local tile = surface.get_tile(rec.x, rec.y)
  if tile.name == rec.new then
    local ok, marked = pcall(function() return tile.to_be_deconstructed(force) end)
    if ok and marked then
      tile.cancel_deconstruction(force)
    end
  elseif not has_ghost(surface, force, rec, rec.new) then
    ghost_tile(surface, force, rec.new, rec)
  end
end

local function reverse_removed(surface, force, rec, back)
  local name = rec.ghost or rec.old
  if back then
    if surface.get_tile(rec.x, rec.y).name ~= name and not has_ghost(surface, force, rec, name) then
      ghost_tile(surface, force, name, rec)
    end
    return
  end
  remove_ghosts(surface, force, rec, name)
  local tile = surface.get_tile(rec.x, rec.y)
  if not rec.ghost and tile.name == rec.old then
    order_deconstruction(tile, force)
  end
end

local function reverse(entry, back)
  local placed = entry.what == "tiles"
  for _, rec in ipairs(entry.list) do
    local surface = game.get_surface(rec.s)
    if surface then
      if placed then
        reverse_placed(surface, entry.force, rec, back)
      else
        reverse_removed(surface, entry.force, rec, back)
      end
    end
  end
end
history.kinds["tiles"] = reverse
history.kinds["tile removal"] = reverse

-- {item, x, y (fixed: the brush's centre), n (brush size), ghost? (1: tile ghosts), r? (1: hazard
-- concrete's other direction)}: lays the item's tile under the brush where it may go, one item
-- each, handing back what the old tile is mined into. Ghosts need no items or reach.
-- hs?: the main inventory slot the client's hand holds the item from: that stack pays first (L7).
-- st?: the client's number for the drag: one undo entry for all of it (U1).
function M.place(cmd)
  local c = puppet.get()
  if not c then
    return
  end
  local item_name = tostring(cmd.item or "")
  local result = placement(item_name)
  if not result then
    return puppet.refuse("Can't place " .. item_name .. " as tiles")
  end
  local x, y = tonumber(cmd.x), tonumber(cmd.y)
  if not x or not y then
    return
  end
  local n = math.max(1, math.min(M.MAX_BRUSH, math.floor(tonumber(cmd.n) or 1)))
  local tile = tile_for(result, cmd.r == 1)
  local surface = puppet.surface(c)
  local ghost = cmd.ghost == 1
  if ghost and not map.check_charted(c, { x = x / 256, y = y / 256 }) then
    return
  end
  local inventory = c.get_main_inventory()
  -- Laid from the held stack's quality (`tile` carries none: the hand's stack, L7), normal without one;
  -- the count is of that quality, as take_held spends only it.
  local quality = inventory and puppet.held_quality(inventory, cmd.hs, item_name) or "normal"
  local have = (not ghost and inventory) and inventory.get_item_count({ name = item_name, quality = quality }) or 0
  local tiles, ghosts, refunds = {}, {}, {}
  local olds = {} -- the tile each of `ghosts` and `tiles` goes over, for undo
  local skipped_reach = false
  local laid, why = false, nil -- some of the brush has the tile (or its ghost) already; the first place refused
  for _, p in pairs(M.brush(x / 256, y / 256, n)) do
    local old = surface.get_tile(p.x, p.y)
    local old_proto = old.valid and not teams.unknown_at(surface, p) and old.prototype
    if old_proto and old_proto.name ~= tile.name and allowed_on(result, old_proto)
        and not blocked(surface, tile, p) then
      if ghost then
        if not old.has_tile_ghost(c.force) then
          ghosts[#ghosts + 1] = p
          olds[p] = old_proto.name
        else
          laid = true
        end
      elseif not in_reach(c, p) then
        skipped_reach = true
      elseif #tiles < have then
        tiles[#tiles + 1] = { name = tile.name, position = p }
        olds[p] = old_proto.name
        -- A mineable tile under it comes back as its item, as when a player paints over it.
        local mp = old_proto.mineable_properties
        if mp and mp.minable and not old_proto.is_foundation then
          for _, product in pairs(mp.products or {}) do
            if product.type == "item" then
              refunds[product.name] = (refunds[product.name] or 0) + (product.amount or product.amount_min or 1)
            end
          end
        end
      end
    elseif old_proto and old_proto.name == tile.name then
      laid = true
    elseif old_proto and not why then
      why = { p = p, tile = old_proto, blocked = allowed_on(result, old_proto) }
    end
  end
  local undo = {}
  for _, p in pairs(ghosts) do
    if ghost_tile(surface, c.force, tile.name, p) then
      undo[#undo + 1] = { x = p.x, y = p.y, s = surface.index, new = tile.name, old = olds[p], ghost = true, nm = tile.name }
    end
  end
  if #tiles > 0 then
    surface.set_tiles(tiles, true, false, true, true)
    puppet.take_held(inventory, cmd.hs, item_name, #tiles, quality)  -- the held stack first (L7)
    for name, count in pairs(refunds) do
      give(c, { name = name, count = count })
    end
    for _, t in pairs(tiles) do
      local p = t.position
      undo[#undo + 1] = { x = p.x, y = p.y, s = surface.index, new = t.name, old = olds[p], nm = t.name }
    end
  end
  remember("tiles", c, undo, cmd.st)
  if #tiles > 0 or #ghosts > 0 then
    return
  elseif not ghost and have == 0 then
    puppet.refuse_any("You have no " .. item_name)
  elseif skipped_reach then
    puppet.refuse("Out of reach")
  elseif why and not laid then
    -- Nothing of the brush could go down: Factorio's reason, once a drag (the brush asks again while it is held).
    local s = storage.f3d
    if cmd.st == nil or s.tile_refused ~= cmd.st then
      s.tile_refused = cmd.st
      if why.blocked then
        puppet.refuse(build_refusal.tile_blocked(surface, tile, why.p, c.force))
      else
        puppet.refuse(build_refusal.tile_on(surface, why.tile, why.p, c.force))
      end
    end
  end
end

-- {x, y (fixed), n, st?}: mines the placed tiles under the brush back into the inventory, as a
-- player's right click does with a tile in hand (LuaControl.mine_tile gives the item and puts
-- back the tile underneath), and removes tile ghosts there. st: as `tile`'s.
function M.mine(cmd)
  local c = puppet.get()
  if not c then
    return
  end
  local x, y = tonumber(cmd.x), tonumber(cmd.y)
  if not x or not y then
    return
  end
  local n = math.max(1, math.min(M.MAX_BRUSH, math.floor(tonumber(cmd.n) or 1)))
  local surface = puppet.surface(c)
  local changed, undo = {}, {}
  for _, p in pairs(M.brush(x / 256, y / 256, n)) do
    local tile = surface.get_tile(p.x, p.y)
    for _, g in pairs(tile.get_tile_ghosts(c.force)) do
      local gone = tracker.leaving({ g })
      local ok_name, ghost_name = pcall(function() return g.ghost_name end)
      g.destroy()
      gone()
      if ok_name and ghost_name then
        undo[#undo + 1] = { x = p.x, y = p.y, s = surface.index, ghost = ghost_name, nm = ghost_name }
      end
    end
    local mp = tile.valid and tile.prototype.mineable_properties
    if mp and mp.minable and in_reach(c, p) then
      local was = tile.name
      local calls = world.tile_calls
      local ok, mined = pcall(c.mine_tile, tile)
      if ok and mined then
        if world.tile_calls == calls then -- (else on_player_mined_tile told every client)
          changed[#changed + 1] = { x = p.x, y = p.y, old = was }
        end
        undo[#undo + 1] = { x = p.x, y = p.y, s = surface.index, old = was, under = surface.get_tile(p.x, p.y).name, nm = was }
      end
    end
  end
  if #changed > 0 then
    world.everyone(world.tiles_changed, surface, changed)
  end
  remember("tile removal", c, undo, cmd.st)
end

---------------------------------------------------------------------------------------------

-- What a capsule does when used, for the client's cursor: [type, range, radius, cooldown in ticks].
local function capsule_info(item)
  local ok, action = pcall(function() return item.capsule_action end)
  if not ok or not action then
    return nil
  end
  local range = action.attack_parameters and action.attack_parameters.range or 0
  local radius = action.radius or 0
  if radius == 0 then
    -- A grenade's blast: the area of the projectile's explosion isn't exposed; use the
    -- attack's own area when it has one.
    pcall(function()
      for _, a in pairs(action.attack_parameters.ammo_type.action or {}) do
        for _, d in pairs(a.action_delivery or {}) do
          if d.target_effects then
            for _, e in pairs(d.target_effects) do
              if e.radius then
                radius = e.radius
              end
            end
          end
        end
      end
    end)
  end
  local cooldown = action.attack_parameters and action.attack_parameters.cooldown or 0
  return { action.type, math.floor(range * 10 + 0.5) / 10, math.floor(radius * 10 + 0.5) / 10, cooldown }
end

-- `iuse`: [[item, kind, ...], ...] for the items the client uses other than by building their
-- entity: "t" tiles [item, "t", tile, other direction's tile or "", [tile ids it may go on]];
-- "c" capsules [item, "c", action type, range, radius, cooldown ticks]; "r" rail planners [item, "r", support
-- entity or "", elevated rails allowed 0/1]; "b" belts [item, "b", their underground belt's item];
-- "p" pipes [item, "p", their pipe-to-ground's item]; "m" modules [item, "m", module category];
-- "h" repair tools [item, "h", health a unit of durability mends, durability at normal quality].
-- Prototypes only but for the force's elevated rails, so kept per that (12 ms on Space Age, every
-- handshake).
local iuse_cache = {}

local function build_item_uses(allow_elevated)
  local tile_protos = {}
  for _, t in pairs(prototypes.tile) do
    tile_protos[#tile_protos + 1] = t
  end
  local l = {}
  for name, item in pairs(prototypes.item) do
    local result = placement(name)
    if result then
      local on = {}
      for _, t in pairs(tile_protos) do
        if t.name ~= result.result.name and allowed_on(result, t) then
          on[#on + 1] = registry.tile_id(t.name)
        end
      end
      table.sort(on)
      local other = tile_for(result, true)
      l[#l + 1] = { name, "t", result.result.name, other.name ~= result.result.name and other.name or "", on }
    end
    local cap = capsule_info(item)
    if cap then
      l[#l + 1] = { name, "c", cap[1], cap[2], cap[3], cap[4] }
    end
    local okr, rails = pcall(function() return item.rails end)
    if okr and rails and #rails > 0 and registry.place_result(item) and registry.place_result(item).type == "straight-rail" then
      local oks, support = pcall(function() return item.support end)
      local elevated = allow_elevated and 1 or 0
      l[#l + 1] = { name, "r", oks and support and support.name or "", elevated }
    end
    if item.type == "module" then
      local okm, cat = pcall(function() return item.category end)
      l[#l + 1] = { name, "m", okm and cat or "" }
    end
    if item.type == "repair-tool" then
      -- (Health a unit of durability mends, and the units a normal-quality one has: repair.lua.)
      local oks, speed = pcall(function() return item.speed end)
      local okd, dur = pcall(function() return item.get_durability() end)
      l[#l + 1] = { name, "h", oks and tonumber(speed) or 0, okd and tonumber(dur) or 0 }
    end
    local place = registry.place_result(item)
    if place and place.type == "transport-belt" then
      local ok, ub = pcall(function() return place.related_underground_belt end)
      local ub_item = ok and ub and ub.items_to_place_this and ub.items_to_place_this[1]
      if ub_item then
        l[#l + 1] = { name, "b", ub_item.name }
      end
    elseif place and place.type == "pipe" and prototypes.item[name .. "-to-ground"] then
      l[#l + 1] = { name, "p", name .. "-to-ground" }
    end
  end
  table.sort(l, function(a, b) return a[1] < b[1] or (a[1] == b[1] and a[2] < b[2]) end)
  return l
end

-- control.lua's warm-up: both lists made before a client asks.
function M.warm_item_uses(elevated)
  iuse_cache[elevated] = iuse_cache[elevated] or build_item_uses(elevated)
end

function M.item_uses()
  local c = puppet.get()
  local elevated = (c and c.force.rail_planner_allow_elevated_rails) and true or false
  local l = iuse_cache[elevated]
  if not l then
    l = build_item_uses(elevated)
    iuse_cache[elevated] = l
  end
  local per = 20
  local parts = math.max(1, math.ceil(#l / per))
  for i = 1, parts do
    local chunk = {}
    for k = (i - 1) * per + 1, math.min(#l, i * per) do
      chunk[#chunk + 1] = l[k]
    end
    transport.send_reliable({ t = "iuse", part = i, parts = parts, l = chunk })
  end
end

return M
