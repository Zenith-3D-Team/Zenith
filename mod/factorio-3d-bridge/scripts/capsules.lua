-- Capsules used from the cursor, as a player throws them: grenades, cliff explosives, poison and
-- slowdown capsules, defender/distractor/destroyer capsules at the cursor, fish and health items on
-- the character. LuaItemStack.use_capsule does what the game does (the projectile, the cooldown
-- is the client's), and takes the item when the capsule says so.

local puppet = require("scripts.puppet")
local tracker = require("scripts.tracker")
local perf = require("scripts.perf")

local M = {}

local RANGE_SLACK = 0.5

-- {item, x, y (fixed target), hs? (the main inventory slot the client's hand holds it from, L7)}: throws one
-- of the item at the target if it is in range.
function M.throw(cmd)
  local c = puppet.get()
  if not c then
    return
  end
  local item_name = tostring(cmd.item or "")
  local item = prototypes.item[item_name]
  local ok, action = pcall(function() return item and item.capsule_action end)
  if not ok or not action then
    return puppet.refuse_any("Can't use " .. item_name)
  end
  local x, y = tonumber(cmd.x), tonumber(cmd.y)
  if not x or not y then
    return
  end
  local target = { x = x / 256, y = y / 256 }
  if action.type == "use-on-self" then
    target = c.position
  else
    local range = action.attack_parameters and action.attack_parameters.range or 0
    local dx, dy = target.x - c.position.x, target.y - c.position.y
    if range > 0 and math.sqrt(dx * dx + dy * dy) > range + RANGE_SLACK then
      return puppet.refuse_any("Out of range")
    end
  end
  if action.type == "artillery-remote" then
    -- The artillery targeting remote ("only-in-cursor", the shortcut spawns it): a flare at the target,
    -- which every artillery turret of the force in range then shells (what the game does for its player).
    local made, flare = pcall(c.surface.create_entity, { name = action.flare or "artillery-flare", position = target,
      force = c.force, movement = { 0, 0 }, height = 0, vertical_speed = 0, frame_speed = 0 })
    if not made or not flare then
      log("[factorio-3d-bridge] artillery flare: " .. tostring(flare))
      puppet.refuse_any("Can't use " .. item_name)
    end
    return
  end
  if action.type == "equipment-remote" then
    -- The discharge defense remote: no stack in the inventory (it is only ever in the cursor), so the
    -- capsule is used from a script inventory's.
    local scratch = game.create_inventory(1)
    scratch.insert({ name = item_name, count = 1 })
    local used, err = pcall(scratch[1].use_capsule, c, target)
    scratch.destroy()
    if not used then
      log("[factorio-3d-bridge] use_capsule: " .. tostring(err))
      puppet.refuse_any("Can't use " .. item_name)
    end
    return
  end
  local inventory = c.get_main_inventory()
  -- The stack the client's hand holds, in its own quality (`throw` carries none), as Factorio throws
  -- from the cursor (L7); else the first of the item.
  local stack = puppet.held_stack(inventory, cmd.hs, item_name, puppet.held_quality(inventory, cmd.hs, item_name))
  stack = stack or (inventory and inventory.find_item_stack(item_name))
  if not stack then
    return puppet.refuse_any("You have no " .. item_name)
  end
  if action.type == "destroy-cliffs" then
    -- Cliff explosives need a cliff in their radius, like the game's "no cliff there".
    local r = action.radius or 1.5
    if c.surface.count_entities_filtered({ type = "cliff", position = target, radius = r + 1, limit = 1 }) == 0 then
      return puppet.refuse_any("No cliff there")
    end
    if perf.on("cliff_destroy") then
      tracker.watch_cliffs_around(c.surface, target, r + 5)
    end
  end
  local used, err = pcall(stack.use_capsule, c, target)
  if not used then
    log("[factorio-3d-bridge] use_capsule: " .. tostring(err))
    puppet.refuse_any("Can't use " .. item_name)
  end
end

return M
