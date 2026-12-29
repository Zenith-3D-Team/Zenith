-- Sounds of what only the game knows happened, for the client to play from the prototypes' own (the client's
-- event_sounds.gd): `esnd` for something in the world (an agricultural tower planting or harvesting, a
-- demolisher's roar as it is hurt, a vehicle running into something, a vehicle just placed), and `ui_sfx`, a utility sound's name, for what the game says to its player
-- (an achievement, an enemy base found by the expansion alert, a space platform made or gone, another player
-- back from the dead).
--
-- Every handler runs once for each client (control.lua). Kept, and changed in events and ticks alone: when to look
-- for the expansion alert (storage.f3d.base_alert_at), which surfaces are platforms (platform_surfaces) and the last
-- crash's tick (crash_at).

local registry = require("scripts.registry")
local transport = require("scripts.transport")
local world = require("scripts.world")
local puppet = require("scripts.puppet")
local teams = require("scripts.map_teams")
local alerts = require("scripts.alerts")

local M = {}

local BASE_ALERT_DELAY = 30 -- ticks after a base's first building goes up, when the game has raised its alert

local PLATFORM_INTERVAL = 600

local CRASH_GAP = 4 -- ticks between two crash sounds: a tank goes through a wood tree by tree

local function client()
  return storage.f3d and storage.f3d.client
end

local function say(name)
  if client() then
    transport.send_now({ t = "ui_sfx", s = name })
  end
end

-- Prototype `name` at `p` on `surface` did what `code` names (docs/PROTOCOL.md `steps`, `xl`), if that is near and,
-- with other teams about, in sight (else on explored ground) or `of` (an entity) the client's own force's.
local function happened(of, name, code, surface, p, sound, volume, orientation)
  if not client() or not p or surface ~= world.surface() or (teams.dark(surface, p, true) and not (of and teams.mine(of))) then
    return
  end
  local f = storage.f3d.focus
  if math.abs(p.x - f.x) <= f.r and math.abs(p.y - f.y) <= f.r then
    transport.send_now({ t = "esnd", p = registry.entity_id(name), c = code, x = world.fixed(p.x), y = world.fixed(p.y),
      s = sound, v = volume, o = orientation })
  end
end

-- An agricultural tower planted (`pl`) or harvested (`hv`) `plant` (planets.lua's handlers).
function M.tower(event, code)
  local tower, plant = event.tower, event.plant
  if tower and tower.valid then
    happened(tower, tower.name, code, tower.surface, plant and plant.valid and plant.position or tower.position)
  end
end

-- The data stage's crash sounds (step_sounds.lua crashes), or false.
local crash
local function crash_sounds()
  if crash == nil then
    local ok, t = pcall(function() return prototypes.mod_data["zenith-step-sounds"].get("crash") end)
    crash = ok and type(t) == "table" and t.by and t.of and t.s and t or false
  end
  return crash
end

-- A vehicle ran into something (combat.lua's on_entity_damaged): the sound of what was hit, as loud as it was fast.
-- The game tells of the vehicle's own damage too, which is the same crash.
function M.crashed(event)
  local kind = event.damage_type
  if not kind or kind.name ~= "impact" or not client() or not crash_sounds() then
    return
  end
  local e, v = event.entity, event.source
  local by = v and v.valid and v ~= e and crash.by[v.name]
  if not (by and e and e.valid) or game.tick - (storage.f3d.crash_at or -CRASH_GAP) < CRASH_GAP then
    return
  end
  local sound = crash.s[by[1] .. "/" .. (crash.of[e.name] or "default")]
  local volume = math.floor(math.min(math.abs(v.speed or 0) * by[2], 1) * 100 + 0.5)
  if sound and volume > 0 then
    storage.f3d.crash_at = game.tick
    happened(e, e.name, "im", e.surface, e.position, sound, volume)
  end
end

-- What came to be just now by someone's hand, a robot or a script. A building's `add` says as much; vehicles and
-- rolling stock are movers, which look the same to a client whether placed, driven into view or come by train.
local vehicles
local function placed(event)
  local e = event.entity
  if not (client() and e and e.valid) then
    return
  end
  if not vehicles then
    vehicles = {}
    for _, t in pairs(registry.vehicle_types()) do
      vehicles[t] = true
    end
  end
  if vehicles[e.type] then
    happened(e, e.name, "bt", e.surface, e.position, nil, nil, math.floor(e.orientation * 1000 + 0.5) % 1000)
  end
end

-- The parts of its health a segmented unit roars at as it falls below them (hurt_thresholds x 1000: the data
-- stage's, which the game doesn't give at run time), or nil.
local hurt_at
local function thresholds(name)
  if hurt_at == nil then
    local ok, t = pcall(function() return prototypes.mod_data["zenith-step-sounds"].get("hurt") end)
    hurt_at = ok and type(t) == "table" and t or {}
  end
  return hurt_at[name]
end

local function on_segmented_unit_damaged(event)
  local u = event.segmented_unit
  if not (client() and u and u.valid) then
    return
  end
  local name = u.prototype.name
  local steps = thresholds(name)
  local most = u.max_health or 0
  if not steps or most <= 0 then
    return
  end
  local now = event.final_health / most * 1000
  local before = (event.final_health + event.final_damage_amount) / most * 1000
  for _, at in pairs(steps) do
    if before >= at and now < at then
      local head = u.segments[1]
      happened(nil, name, "hr", u.surface, head and head.position)
      return
    end
  end
end

-- A base being built: the game's own expansion alert is looked for a moment later, once for the whole base.
local function on_biter_base_built()
  if client() and not storage.f3d.base_alert_at then
    storage.f3d.base_alert_at = game.tick + BASE_ALERT_DELAY
  end
end

local note_platforms

function M.tick()
  if client() and game.tick % PLATFORM_INTERVAL == 0 then
    note_platforms()
  end
  local at = storage.f3d.base_alert_at
  if not at or game.tick < at then
    return
  end
  storage.f3d.base_alert_at = nil
  local owner = puppet.alert_player()
  local kind = defines.alert_type.expansion_base_built
  if not owner or not kind or not owner.is_alert_enabled(kind) or owner.is_alert_muted(kind) then
    return
  end
  for _, by_type in pairs(owner.get_alerts({ type = kind })) do
    for _, list in pairs(by_type) do
      for _, alert in pairs(list) do
        if alert.tick >= at - BASE_ALERT_DELAY then
          say("alert_expansion_base_built")
          return
        end
      end
    end
  end
end

-- Another player is back from the dead, which the game says in the console. (Coming and going the client sees for
-- itself in the player list: ui_sounds.gd.)
local function on_player_respawned(event)
  if not (client() and game.is_multiplayer()) then
    return
  end
  local owner = puppet.owner()
  if not (owner and event.player_index == owner.index) then
    say("console_player_respawned")
  end
end

local function on_achievement_gained(event)
  local owner = puppet.owner()
  if owner and event.player_index == owner.index then
    say("achievement_unlocked")
  end
end

-- The surfaces of the force's platforms (storage.f3d.platform_surfaces: surface index -> true). A surface about to
-- be deleted no longer says it was a platform's, so they are noted as they are made and every PLATFORM_INTERVAL.
function note_platforms()
  local c = puppet.get()
  if not (c and c.valid) then
    return
  end
  local known = {}
  for _, platform in pairs(c.force.platforms) do
    local surface = platform.valid and platform.surface
    if surface then
      known[surface.index] = true
    end
  end
  storage.f3d.platform_surfaces = known
end

local function on_surface_created(event)
  local surface = client() and game.get_surface(event.surface_index)
  local platform = surface and surface.platform
  local c = platform and puppet.get()
  if c and c.valid and platform.force == c.force then
    storage.f3d.platform_surfaces = storage.f3d.platform_surfaces or {}
    storage.f3d.platform_surfaces[event.surface_index] = true
    say("console_platform_created")
  end
end

local function on_pre_surface_deleted(event)
  local known = client() and storage.f3d.platform_surfaces
  if known and known[event.surface_index] then
    known[event.surface_index] = nil
    say("console_platform_destroyed")
  end
end

function M.register()
  -- Factorio keeps one handler an event for the whole mod: what another script registered first
  -- (puppet.lua's respawn, tracker.lua's biter base) still runs, before the sound's.
  local function on(name, fn)
    local id = defines.events[name]
    if not id then
      return
    end
    local before = script.get_event_handler(id)
    script.on_event(id, before and function(event)
      before(event)
      fn(event)
    end or fn)
  end
  on("on_player_respawned", on_player_respawned)
  on("on_achievement_gained", on_achievement_gained)
  -- (tracker.lua's handler first here too: `on` runs it. Calling it again here ran it twice an event.)
  on("on_biter_base_built", function(event)
    on_biter_base_built()
    alerts.on_base_built(event)
  end)
  -- (And for what is built. Not on_entity_cloned: a script's way to move things.)
  for _, name in ipairs({ "on_built_entity", "on_robot_built_entity", "on_space_platform_built_entity",
    "script_raised_built", "script_raised_revive" }) do
    on(name, placed)
  end
  on("on_segmented_unit_damaged", on_segmented_unit_damaged)
  on("on_surface_created", on_surface_created)
  on("on_pre_surface_deleted", on_pre_surface_deleted)
end

return M
