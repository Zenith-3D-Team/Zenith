-- Zenith bridge: streams the game to the 3D client over localhost UDP and applies its input.
-- Factorio must be launched with --enable-lua-udp <port>; the client sends to that port.

local transport = require("scripts.transport")
local world = require("scripts.world")
local tracker = require("scripts.tracker")
local movers = require("scripts.movers")
local belt_items = require("scripts.belt_items")
local ground_items = require("scripts.ground_items")
local fluids_power = require("scripts.fluids_power")
local inserters = require("scripts.inserters")
local robots = require("scripts.robots")
local sky = require("scripts.sky")
local pollution = require("scripts.pollution")
local puppet = require("scripts.puppet")
local driving = require("scripts.driving")
local screens = require("scripts.screens")
local combat = require("scripts.combat")
local repair = require("scripts.repair")
local turrets = require("scripts.turrets")
local shots = require("scripts.shots")
local corpses = require("scripts.corpses")
local inventory = require("scripts.inventory")
local crafting = require("scripts.crafting")
local research = require("scripts.research")
local map = require("scripts.map")
local lod = require("scripts.lod")
local trains = require("scripts.trains")
local logistics = require("scripts.logistics")
local platforms = require("scripts.platforms")
local planets = require("scripts.planets")
local space = require("scripts.space")
local collectors = require("scripts.collectors")
local ui_actions = require("scripts.ui_actions")
local equipment = require("scripts.equipment")
local players = require("scripts.players")
local alerts = require("scripts.alerts")
local enemies = require("scripts.enemies")
local enemy_sight = require("scripts.enemy_sight")
local session = require("scripts.session")
local mp = require("scripts.mp")
local gov = require("scripts.gov")
local barrier = require("scripts.barrier")
local console = require("scripts.console")
local profile = require("scripts.profile")
local budget = require("scripts.budget")
local requests = require("scripts.requests")
local alt_mode = require("scripts.alt_mode")
local belt_switch = require("scripts.belt_switch")
local gfx = require("scripts.gfx")
local mod_gui = require("scripts.mod_gui")
local perf = require("scripts.perf")
local gc_pace = require("scripts.gc_pace")
-- (Its event ids are made as it loads: unconditionally, the same on every peer. link.lua)
local link = require("scripts.link")

local zenith_button = require("scripts.zenith_button")
script.on_init(function()
  session.init_storage()
  zenith_button.update_all()
end)
script.on_load(session.on_load)
script.on_configuration_changed(function(data)
  session.on_configuration_changed(data)
  zenith_button.update_all()
  -- Clients a new bridge version dropped: raised on the first tick, after the companion mods'
  -- own on_configuration_changed (link.later).
  barrier.call("link", link.later)
end)

-- An add-on's message for its mod is raised after the packet's handler returns (link.lua). A
-- companion mod's error is caught there, per event, and reported to the add-on; the barrier is
-- for the bridge's own.
script.on_event(defines.events.on_udp_packet_received, function(event)
  barrier.call("packet", session.on_packet, event)
  gc_pace.guard()  -- the heap's ceiling between ticks (gc_pace.lua)
  barrier.call("link", link.raise)
end)

-- In this order: queued world data goes first, so a fresh client gets its welcome before any
-- live state.
local STEPS = {
  { "transport", transport.flush }, { "tracker", tracker.tick }, { "puppet", puppet.tick },
  { "repair", repair.tick }, { "combat", combat.tick }, { "turrets", turrets.tick }, { "shots", shots.tick },
  { "driving", driving.tick }, { "screens", screens.tick },
  { "inventory", inventory.tick }, { "crafting", crafting.tick }, { "research", research.tick },
  { "map", map.tick }, { "lod", lod.tick }, { "trains", trains.tick }, { "logistics", logistics.tick }, { "platforms", platforms.tick },
  { "planets", planets.tick }, { "space", space.tick }, { "collectors", collectors.tick },
  { "world", world.tick }, { "movers", movers.tick }, { "robots", robots.tick }, { "belt_items", belt_items.tick }, { "belt_lanes", belt_items.far_tick },
  { "ground_items", ground_items.tick }, { "fluids_power", fluids_power.tick },
  { "inserters", inserters.tick }, { "sky", sky.tick }, { "pollution", pollution.tick }, { "ui_actions", ui_actions.tick }, { "alt_mode", alt_mode.tick }, { "belt_switch", belt_switch.tick },
  { "alerts", alerts.tick }, { "equipment", equipment.tick }, { "players", players.tick },
  { "enemies", enemies.tick }, { "enemy_sight", enemy_sight.tick }, { "requests", requests.tick }, { "gfx", gfx.tick }, { "mod_gui", mod_gui.tick },
}

-- Near-world simulation steps run ahead of background map/lod/trains/space scans, bulk outbox
-- flushes at index 1, and priority outbox flushes again at the end of serve() so interactive
-- replies and unblocked deltas leave on the same tick. Share step entries with STEPS so runtime
-- step wrappers (tests) affect both tables.
local FAST_ORDER = {
  "transport", "tracker", "puppet", "repair", "combat", "turrets", "shots", "driving", "screens",
  "inventory", "crafting", "research",
  "world", "movers", "robots", "belt_items", "belt_lanes", "ground_items", "fluids_power", "inserters",
  "map", "lod", "trains", "logistics", "platforms", "planets", "space", "collectors",
  "sky", "pollution", "ui_actions", "alt_mode", "belt_switch", "alerts", "equipment", "players",
  "enemies", "enemy_sight", "requests", "gfx", "mod_gui",
}
local STEPS_FAST = {}
do
  local by_name = {}
  for _, step in ipairs(STEPS) do
    by_name[step[1]] = step
  end
  for _, name in ipairs(FAST_ORDER) do
    STEPS_FAST[#STEPS_FAST + 1] = by_name[name]
  end
end

local function serve()
  if not storage.f3d.client or not session.tick() then
    return
  end
  -- The tick's work budget (budget.lua): jobs that can be big take their slices from it.
  budget.begin()
  -- Belt items' share of this tick first, so the periodic jobs that may wait keep off it.
  budget.commit(belt_items.planned_units(), "bi")
  if session.handshaking() then
    profile.run("transport", barrier.call, "transport", transport.flush)
    profile.run("handshake", barrier.call, "handshake", session.handshake_tick)
  else
    local flush_end = perf.on("flush_end")
    for _, step in ipairs(flush_end and STEPS_FAST or STEPS) do
      -- Each step once, inside its own barrier (barrier.lua), so one failing leaves the others.
      profile.run(step[1], barrier.call, step[1], step[2])
    end
    if flush_end then
      profile.run("transport", barrier.call, "transport", transport.flush_priority)
    end
  end
  budget.finish()
end

-- Lists made from prototypes alone (the handshake's dictionaries, Factoriopedia's index) cost 8-38
-- ms each the first time. They are made one a tick from the first ticks after loading, before a
-- client asks, so no request pays for them (budget.lua). Module-local, nothing in `storage`.
local registry = require("scripts.registry")
local tiles = require("scripts.tiles")
local pedia = require("scripts.pedia")
local WARM = {
  registry.entity_records,
  function() ui_actions.send_eprops(true) end,
  function() tiles.warm_item_uses(false) end,
  function() tiles.warm_item_uses(true) end,
  pedia.warm_lookups,
  pedia.warm_index,
  require("scripts.mod_owners").warm,
}
local warmed = 0

script.on_event(defines.events.on_tick, function()
  if warmed < #WARM then
    warmed = warmed + 1
    profile.run("warm", barrier.call, "warm", WARM[warmed])
  end
  profile.run("poll", barrier.call, "poll", transport.poll)
  barrier.call("mp", mp.tick)  -- clients counted, each its slot, rate floor and budget share (mp.lua)
  barrier.call("gov", gov.tick)  -- the bridge governor: pressure from the clients' UPS reports, what each is served (gov.lua)
  profile.run("bridge", session.each_client, barrier.call, "serve", serve)
  barrier.call("link", link.raise)  -- clients that timed out
  profile.run("transport", barrier.call, "transport", transport.end_tick)
  barrier.call("launch", session.launch_tick)
  barrier.call("corpses", corpses.tick)  -- the map's corpses marked once after loading (corpses.lua)
  barrier.call("shot_hold", console.hold_tick)
  -- The garbage collector's work, once a tick after the rest (gc_pace.lua; `/f3d-perf gc_pace`).
  profile.run("gc", barrier.call, "gc", gc_pace.tick, perf.on("gc_pace"))
  barrier.call("profile", profile.end_tick)
end)

tracker.register()
puppet.register()
combat.register()
-- on_object_destroyed takes one handler: shots' projectiles, tracker's rolling stock ghosts, characters' corpses.
script.on_event(defines.events.on_object_destroyed, function(event)
  shots.on_object_destroyed(event)
  tracker.on_object_destroyed(event)
  barrier.call("corpses", corpses.on_object_destroyed, event)
end)
research.register()
map.register()
lod.register()
planets.register()
trains.register()
inventory.register()
logistics.register()
script.on_event({
  defines.events.on_player_dropped_item,
  defines.events.on_picked_up_item,
}, function()
  inventory.mark_dirty()
  ground_items.mark_dirty()
end)
script.on_event(defines.events.on_console_chat, ui_actions.on_console_chat)

-- Factorio lets any player run a mod's command: in a multiplayer game these are for admins
-- (console.allowed). The server's own console and RCON have no player and always may.
local function admins_only(fn)
  return function(cmd)
    if cmd.player_index and not console.allowed(cmd.player_index) then
      local p = game.get_player(cmd.player_index)
      if p then
        p.print("[Zenith] /" .. tostring(cmd.name) .. " is for admins in a multiplayer game")
      end
      return
    end
    local r = barrier.call("/" .. tostring(cmd.name), fn, cmd)
    gc_pace.guard()  -- the heap's ceiling between ticks (gc_pace.lua)
    return r
  end
end
commands.add_command("f3d-status", { "command-help.f3d-status" }, admins_only(session.status_command))
commands.add_command("f3d-selftest", { "command-help.f3d-selftest" }, admins_only(session.selftest_command))
commands.add_command("f3d-platform", { "command-help.f3d-platform" }, admins_only(session.platform_command))
commands.add_command("f3d-player", { "command-help.f3d-player" }, admins_only(session.player_command))
commands.add_command("f3d-profile", { "command-help.f3d-profile" }, admins_only(session.profile_command))
commands.add_command("f3d-rate", { "command-help.f3d-rate" }, admins_only(session.rate_command))
commands.add_command("f3d-bs", { "command-help.f3d-bs" }, admins_only(session.bs_command))
commands.add_command("f3d-perf", { "command-help.f3d-perf" }, admins_only(session.perf_command))
commands.add_command("f3d-ih", { "command-help.f3d-ih" }, admins_only(session.ih_command))
-- game.player for the client's Lua commands over RCON (console.lua).
console.register_remote()

-- Several clients (session.lua): every game event reaches each client's state in turn.
for name, id in pairs(defines.events) do
  if id ~= defines.events.on_tick and id ~= defines.events.on_udp_packet_received then
    local handler = script.get_event_handler(id)
    if handler then
      script.on_event(id, function(event) session.each_client(barrier.call, name, handler, event) end)
    end
  end
end

-- The real game's "Show in Zenith" key (data.lua): the client playing that player's character
-- comes to the front (C7).
local function show_in_zenith(event)
  log("[Zenith] Show in Zenith pressed by player " .. tostring(event.player_index) .. " at tick " .. game.tick)
  local raised = false
  session.each_client(function(e) raised = session.show_3d(e) or raised end, event)
  if not raised then
    session.ask_launch(event)  -- no Zenith to raise: the launcher beside Factorio starts one
  end
end
script.on_event("f3d-show-3d", function(event) barrier.call("f3d-show-3d", show_in_zenith, event) end)
-- The bridge's own windows and buttons (the launcher help, the Zenith button): not per client, so
-- registered after the loop above.
local function on_gui_click(event)
  if zenith_button.is_button(event.element) then
    return show_in_zenith(event)
  end
  session.on_gui_click(event)
end
script.on_event(defines.events.on_gui_click, function(event) barrier.call("on_gui_click", on_gui_click, event) end)
-- Factorio's own Z onto a belt (hybrid, ui_actions.lua drop_put): the belt woken and read.
script.on_event(defines.events.on_player_dropped_item_into_entity, function(event) barrier.call("dropped_into", ui_actions.on_dropped_into, event) end)
-- The Zenith button for each player, on top of what these events already do (puppet.lua).
local function also(id, fn)
  local before = script.get_event_handler(id)
  script.on_event(id, function(event)
    if before then
      before(event)
    end
    barrier.call("zenith_button", fn, event)
  end)
end
also(defines.events.on_player_created, zenith_button.on_player)
also(defines.events.on_player_joined_game, zenith_button.on_player)
also(defines.events.on_runtime_mod_setting_changed, zenith_button.on_player)
