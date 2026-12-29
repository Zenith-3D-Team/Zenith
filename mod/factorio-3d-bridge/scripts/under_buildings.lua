-- Things lying on the ground where the character builds. Factorio's own player gets what is under a new machine or chest
-- into the bag; a belt takes some onto its lanes and pushes the others off, past a field of belts, however wide. A script's
-- create_entity and a ghost's revive do it otherwise and delete some: all but one of a stack a belt takes, all a revived
-- belt has no room for (measured in 2.1.28). So the things are lifted before the building goes up, the stacks themselves
-- (LuaItemStack.transfer_stack, whatever they hold), and laid down again after it: on a belt's lanes, else in the bag,
-- else at the character's feet; what the building doesn't cover, and everything when nothing was built, in its own place.
--
-- The script inventory they are in lives only within one call, so nothing is kept in `storage`.

local puppet = require("scripts.puppet")
local registry = require("scripts.registry")
local stacks = require("scripts.stacks")

local M = {}

-- Half an item's width on the ground (item-on-ground's collision_box).
local ITEM = 0.137
-- How far a belt's tile goes past its collision box: it takes what has its middle in the tile.
local BELT_EDGE = 0.1
local TUNNEL_LINES = { ["underground-belt"] = 2 } -- (3 and 4 are the way below)

-- Whether what lies at `p` has to go for the building `e`, as it does when a player builds it.
local function covers(e, p)
  local belt = registry.BELT_SET[e.type]
  if not belt then
    local mask = e.prototype.collision_mask
    if mask and not mask.layers.item then
      return false -- (a lamp: things lie under it)
    end
  end
  local b = e.bounding_box
  local x, y = (b.left_top.x + b.right_bottom.x) / 2, (b.left_top.y + b.right_bottom.y) / 2
  local dx, dy = p.x - x, p.y - y
  local a = (b.orientation or 0) * 2 * math.pi
  if a ~= 0 then
    dx, dy = dx * math.cos(a) + dy * math.sin(a), dy * math.cos(a) - dx * math.sin(a)
  end
  local more = belt and BELT_EDGE or ITEM
  return math.abs(dx) < b.right_bottom.x - x + more and math.abs(dy) < b.right_bottom.y - y + more
end

-- Lifts what lies in the area into a script inventory: that, and slot by slot where each lay and who had it marked. Nil
-- when nothing does.
local function lift(surface, area)
  local found = surface.find_entities_filtered({ type = "item-entity", area = area })
  if #found == 0 then
    return nil
  end
  local places = {}
  for i, e in ipairs(found) do
    local at = { position = e.position, looted = e.to_be_looted, marks = {} }
    if e.to_be_deconstructed() then
      for _, force in pairs(game.forces) do
        if e.is_registered_for_deconstruction(force) then
          at.marks[#at.marks + 1] = force
        end
      end
    end
    places[i] = at
  end
  local held = game.create_inventory(#found)
  for i, e in ipairs(found) do
    pcall(held[i].transfer_stack, e.stack) -- (Emptied, it is gone from the ground.)
  end
  return held, places
end

-- Lays a stack down where it lay. create_entity takes no LuaItemStack, so it changes places with a stand-in.
local function lay_back(surface, stack, at)
  local x, y = at.position.x, at.position.y
  for _, belt in pairs(surface.find_entities_filtered({ type = registry.belt_types(),
    area = { { x - BELT_EDGE, y - BELT_EDGE }, { x + BELT_EDGE, y + BELT_EDGE } } })) do
    if covers(belt, at.position) then
      return -- (it would take the stand-in)
    end
  end
  local e = surface.create_entity({ name = "item-on-ground", position = at.position, stack = { name = stack.name, count = 1 } })
  if not (e and e.valid) then
    return
  end
  if not e.stack.swap_stack(stack) then
    e.destroy()
    return
  end
  stack.clear() -- (the stand-in)
  e.to_be_looted = at.looted
  for _, force in ipairs(at.marks) do
    e.order_deconstruction(force)
  end
end

-- Puts the things onto the belt's lanes, one of every stack in turn, as far as they fit.
local function onto_lanes(belt, held, list)
  local lines = {}
  for i = 1, TUNNEL_LINES[belt.type] or belt.get_max_transport_line_index() do
    lines[i] = belt.get_transport_line(i)
  end
  local function put(stack)
    for _, line in ipairs(lines) do
      for at = 0, line.line_length, 0.25 do
        if line.can_insert_at(at) and line.insert_at(at, stack, 1) then
          return 1
        end
      end
    end
    return 0
  end
  local more, any = true, false
  while more do
    more = false
    for _, i in ipairs(list) do
      if held[i].valid_for_read then
        if stacks.move(held[i], 1, put) == 0 then
          more = false
          break -- (full)
        end
        more, any = true, true
      end
    end
  end
  if any then
    for _, heard in ipairs(puppet.belt_listeners) do
      heard({ belt })
    end
  end
end

-- Runs `act`, which builds inside `box` (a BoundingBox) on ground free of things and answers with the building or nil.
-- Answers as `act` does.
function M.keep(surface, box, c, act)
  local a, b = box.left_top or box[1], box.right_bottom or box[2]
  -- (Half a tile more: a belt takes what lies over its edge too.)
  local held, places = lift(surface, { { (a.x or a[1]) - 0.5, (a.y or a[2]) - 0.5 }, { (b.x or b[1]) + 0.5, (b.y or b[2]) + 0.5 } })
  if not held then
    return act()
  end
  local ok, made = pcall(act)
  local built = ok and made and made.valid and made or nil
  -- (One step failing leaves its things in `held`, for the next.)
  local function try(step, ...)
    local done, err = pcall(step, ...)
    if not done then
      log("[factorio-3d-bridge] what lay under a building: " .. tostring(err))
    end
  end
  local taken = {}
  for i, at in ipairs(places) do
    try(function()
      if built and covers(built, at.position) then
        taken[#taken + 1] = i
      elseif held[i].valid_for_read then
        lay_back(surface, held[i], at)
      end
    end)
  end
  if built and registry.BELT_SET[built.type] then
    try(onto_lanes, built, held, taken)
  end
  local function spill(stack)
    local n = stack.count
    surface.spill_item_stack({ position = places[1].position, stack = stack })
    return n
  end
  for i = 1, #held do
    for _, put in ipairs({ stacks.into(c), stacks.at_feet(c), spill }) do
      if held[i].valid_for_read then
        try(stacks.move, held[i], held[i].count, put)
      end
    end
  end
  held.destroy()
  if not ok then
    error(made, 0)
  end
  return made
end

return M
