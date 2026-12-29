-- The rail planner (Factorio 2.x): the client works out the path of straight, half-diagonal and
-- curved pieces from a rail end to the cursor with the game's own extension table (the pieces
-- LuaRailEnd.get_rail_extensions offers from each end direction), and sends the pieces; this
-- builds them in order from the character's rails, as ghosts where there are too few rails or
-- they are out of reach, as the planner does. Elevated rails come with their supports, which the
-- client lists first: an elevated rail needs a support in range along the track already built.

local puppet = require("scripts.puppet")
local map = require("scripts.map")
local build_refusal = require("scripts.build_refusal")
local history = require("scripts.history")
local perf = require("scripts.perf")
local tracker = require("scripts.tracker")

local M = {}

M.MAX_PIECES = 200

-- The rail and support prototypes a planner item may build.
local function allowed(item)
  local out = {}
  local ok, rails = pcall(function() return item.rails end)
  for _, r in pairs(ok and rails or {}) do
    out[r.name] = true
  end
  local oks, support = pcall(function() return item.support end)
  if oks and support then
    out[support.name] = true
  end
  return out
end

local function cost(proto)
  local need = proto.items_to_place_this and proto.items_to_place_this[1]
  if need then
    return need.name, need.count or 1
  end
  return nil, 0
end

local function exists(surface, name, position, direction)
  for _, e in pairs(surface.find_entities_filtered({ name = name, position = position })) do
    if e.direction == direction then
      return true
    end
  end
  for _, g in pairs(surface.find_entities_filtered({ ghost_name = name, position = position })) do
    if g.direction == direction then
      return true
    end
  end
  return false
end

-- Carriages' ghosts (a pasted train) stay when rails are laid under them, as with a build by hand (building.lua): what
-- the blueprint gave them would go without a word. True when one lies near enough to touch the piece: it is then made with
-- preserve_ghosts_and_corpses, and the other ghosts in its middle, which the game would have removed, go here.
local STOCK = { locomotive = true, ["cargo-wagon"] = true, ["fluid-wagon"] = true, ["artillery-wagon"] = true }
local STOCK_NEAR = 8 -- half a carriage and half the longest piece

local function keeps_stock(surface, name, at, force)
  local near
  local ghosts = surface.find_entities_filtered({ type = "entity-ghost", force = force,
    area = { { at.x - STOCK_NEAR, at.y - STOCK_NEAR }, { at.x + STOCK_NEAR, at.y + STOCK_NEAR } } })
  for _, g in pairs(ghosts) do
    near = near or STOCK[g.ghost_type]
  end
  if not near then
    return nil
  end
  for _, g in pairs(string.sub(name, 1, 9) ~= "elevated-" and ghosts or {}) do
    local p = g.position
    if math.abs(p.x - at.x) < 1 and math.abs(p.y - at.y) < 1 and not STOCK[g.ghost_type]
        and not string.find(g.ghost_type, "rail", 1, true) then -- (rails cross; their signals stand beside them)
      local gone = tracker.leaving({ g })
      g.destroy()
      gone()
    end
  end
  return true
end

-- {item, l: [[entity name, x, y (fixed), direction], ...], ghost? (1: all ghosts), q? (the cursor's quality, normal
-- without it)}: builds the planner's path in that quality. Pieces already there are skipped; the rest are built from the
-- character's items of it while they last and in reach, ghosts after that. Nothing is built if a piece can't go
-- where it should (the client draws that path red).
function M.build(cmd)
  local c = puppet.get()
  if not c then
    return
  end
  local item_name = tostring(cmd.item or "")
  local item = prototypes.item[item_name]
  if not item then
    return
  end
  local ok_names = allowed(item)
  local pieces = {}
  local surface = puppet.surface(c)
  for i, rec in pairs(type(cmd.l) == "table" and cmd.l or {}) do
    if i > M.MAX_PIECES then
      break
    end
    local name = tostring(rec[1] or "")
    local proto = prototypes.entity[name]
    local x, y = tonumber(rec[2]), tonumber(rec[3])
    if not proto or not ok_names[name] or not x or not y then
      return puppet.refuse("Can't build that with " .. item_name)
    end
    local position = { x = x / 256, y = y / 256 }
    local direction = math.floor(tonumber(rec[4]) or 0) % 16
    if not map.check_known(c, position) then
      return
    end
    if not exists(surface, name, position, direction) then
      pieces[#pieces + 1] = { proto = proto, position = position, direction = direction }
    end
  end
  if #pieces == 0 then
    return
  end
  local all_ghosts = cmd.ghost == 1
  if all_ghosts and not map.check_charted(c, pieces[1].position) then
    return
  end
  for _, p in pairs(pieces) do
    -- An elevated rail can only be placed next to the track a support already holds up, which
    -- the pieces before it make: check those as ghosts here; one that still can't be built when
    -- its turn comes becomes a ghost.
    local elevated = string.sub(p.proto.name, 1, 9) == "elevated-"
    local check = (all_ghosts or elevated) and defines.build_check_type.manual_ghost or defines.build_check_type.manual
    if not surface.can_place_entity({ name = p.proto.name, position = p.position, direction = p.direction,
        force = c.force, build_check_type = check }) then
      return puppet.refuse(build_refusal.nowhere())
    end
  end
  local inventory = c.get_main_inventory()
  local quality = type(cmd.q) == "string" and prototypes.quality[cmd.q] and cmd.q or "normal"
  local ghosts, made = 0, {}
  for _, p in pairs(pieces) do
    local need_name, need = cost(p.proto)
    local reach = puppet.in_build_reach(c, p.position, 2, 2) -- (rails lie on a two-tile grid)
    local real = not all_ghosts and reach and need_name and inventory and inventory.get_item_count({ name = need_name, quality = quality }) >= need
      and surface.can_place_entity({ name = p.proto.name, position = p.position, direction = p.direction, force = c.force,
        build_check_type = defines.build_check_type.manual })
    local spec = { position = p.position, direction = p.direction, force = c.force, raise_built = true, quality = quality,
      preserve_ghosts_and_corpses = keeps_stock(surface, p.proto.name, p.position, c.force) }
    if real then
      spec.name = p.proto.name
    else
      spec.name = "entity-ghost"
      spec.inner_name = p.proto.name
    end
    local ok, e = pcall(surface.create_entity, spec)
    if ok and e then
      if real then
        inventory.remove({ name = need_name, count = need, quality = quality })
      else
        ghosts = ghosts + 1
        made[#made + 1] = { e, { name = "entity-ghost", inner_name = p.proto.name, position = p.position, direction = p.direction,
          quality = quality } }
      end
    end
  end
  if perf.on("ghost_undo") then
    history.ghosts(c, made, surface.index)
  end
  if ghosts > 0 and not all_ghosts then
    puppet.message(ghosts .. " rail pieces placed as ghosts")
  end
end

return M
