-- Capsules used from the cursor, as a player throws them: grenades, cliff explosives, poison and
-- slowdown capsules, defender/distractor/destroyer capsules at the cursor, fish and health items on
-- the character. LuaItemStack.use_capsule does what the game does (the projectile, not the
-- cooldown, which is kept here), and takes the item when the capsule says so.

local puppet = require("scripts.puppet")
local shots = require("scripts.shots")
local tracker = require("scripts.tracker")
local perf = require("scripts.perf")
local teams = require("scripts.map_teams")
local map = require("scripts.map")

local M = {}

local RANGE_SLACK = 0.5
-- The client keeps the cooldown too, by its own clock: a throw may come this many ticks early, the next one waits longer.
local EARLY = 10

local function capsule_action(item_name)
  local item = prototypes.item[item_name]
  local ok, action = pcall(function() return item and item.capsule_action end)
  return ok and action or nil
end

-- Whether a `throw` names the surface it aims at and may: the artillery remote alone, which needs no hands there
-- (`/f3d-perf remote_artillery`). session.lua's dispatch lets it through the remote view and a platform's hub.
function M.afar(cmd)
  if not (tonumber(cmd.si) and perf.on("remote_artillery")) then
    return false
  end
  local action = capsule_action(tostring(cmd.item or ""))
  return action ~= nil and action.type == "artillery-remote"
end

-- {item, x, y (fixed target), si? (the surface aimed at, for M.afar; else the character's), hs? (the main inventory slot the client's hand holds it from, L7), q? (the cursor's quality, normal without it)}: throws one
-- of the item at the target if it is in range.
function M.throw(cmd)
  local c = puppet.get()
  if not c then
    return
  end
  local item_name = tostring(cmd.item or "")
  local action = capsule_action(item_name)
  if not action then
    return puppet.refuse_any("Can't use " .. item_name)
  end
  local x, y = tonumber(cmd.x), tonumber(cmd.y)
  if not x or not y then
    return
  end
  local target = { x = x / 256, y = y / 256 }
  local surface = c.surface
  local si = tonumber(cmd.si) and math.floor(tonumber(cmd.si))
  if si and si ~= surface.index then
    if not M.afar(cmd) then
      return puppet.refuse_any("That works only on the surface you are on")
    end
    surface = si > 0 and game.get_surface(si) or nil
    if not (surface and map.is_charted(surface, c.force, target)) then
      return puppet.refuse_any("Nothing is charted there")
    end
  end
  if action.type == "use-on-self" then
    target = c.position
  elseif surface == c.surface then
    local range = action.attack_parameters and action.attack_parameters.range or 0
    local dx, dy = target.x - c.position.x, target.y - c.position.y
    if range > 0 and math.sqrt(dx * dx + dy * dy) > range + RANGE_SLACK then
      return puppet.refuse_any("Out of range")
    end
  end
  if action.type == "artillery-remote" then
    -- The artillery targeting remote ("only-in-cursor", the shortcut spawns it): a flare at the target,
    -- which every artillery turret of the force in range then shells (what the game does for its player).
    local made, flare = pcall(surface.create_entity, { name = action.flare or "artillery-flare", position = target,
      force = c.force, movement = { 0, 0 }, height = 0, vertical_speed = 0, frame_speed = 0 })
    if not made or not flare then
      log("[factorio-3d-bridge] artillery flare: " .. tostring(flare))
      if not teams.unknown_at(surface, target) then -- (the map shows nothing there yet, nor a flare)
        puppet.refuse_any("Can't use " .. item_name)
      end
    else
      shots.know_flare(flare)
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
  -- The stack the client's hand holds, in its own quality, as Factorio throws from the cursor (L7); else the first of
  -- the item in the cursor's quality (a bare name finds normal only, 2.1.28).
  local quality = puppet.held_quality(inventory, cmd.hs, item_name)
    or type(cmd.q) == "string" and prototypes.quality[cmd.q] and cmd.q or nil
  local stack = puppet.held_stack(inventory, cmd.hs, item_name, quality)
  stack = stack or (inventory and inventory.find_item_stack(quality and { name = item_name, quality = quality } or item_name))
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
      tracker.everyone(tracker.watch_cliffs_around, c.surface, target, r + 5)
    end
  end
  -- One capsule after another, as fast as the last one's cooldown lets (30 ticks a grenade's), said to nobody, as in the
  -- game: a player has one cooldown for every kind (2.1.28: after a grenade neither poison nor a fish). Each client has
  -- its own state (session.lua), which goes with it; a new character starts afresh.
  local s = storage.f3d
  local last = s.capsule_last
  local ready = math.max(last and last.unit == c.unit_number and last.ready or 0, game.tick - EARLY)
  if game.tick < ready then
    return
  end
  local used, err = pcall(stack.use_capsule, c, target)
  if not used then
    log("[factorio-3d-bridge] use_capsule: " .. tostring(err))
    return puppet.refuse_any("Can't use " .. item_name)
  end
  s.capsule_last = { unit = c.unit_number, ready = ready + (action.attack_parameters and action.attack_parameters.cooldown or 0) }
end

return M
