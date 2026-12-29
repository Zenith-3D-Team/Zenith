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
local smoke_data = require("scripts.smoke_data")
local pollution = require("scripts.pollution")
local puppet = require("scripts.puppet")
local driving = require("scripts.driving")
local screens = require("scripts.screens")
local combat = require("scripts.combat")
local repair = require("scripts.repair")
local turrets = require("scripts.turrets")
local shots = require("scripts.shots")
local tree_watch = require("scripts.tree_watch")
local corpses = require("scripts.corpses")
local inventory = require("scripts.inventory")
local crafting = require("scripts.crafting")
local research = require("scripts.research")
local map = require("scripts.map")
local lod = require("scripts.lod")
local trains = require("scripts.trains")
local schedule_edit = require("scripts.schedule_edit")
local logistics = require("scripts.logistics")
local platforms = require("scripts.platforms")
local planets = require("scripts.planets")
local space = require("scripts.space")
local collectors = require("scripts.collectors")
local hull = require("scripts.hull")
local ui_actions = require("scripts.ui_actions")
local equipment = require("scripts.equipment")
local players = require("scripts.players")
local alerts = require("scripts.alerts")
local enemies = require("scripts.enemies")
local enemy_sight = require("scripts.enemy_sight")
local area_jobs = require("scripts.area_jobs")
local session = require("scripts.session")
local mp = require("scripts.mp")
local gov = require("scripts.gov")
local barrier = require("scripts.barrier")
local console = require("scripts.console")
local save_back = require("scripts.save_back")
local profile = require("scripts.profile")
local budget = require("scripts.budget")
local requests = require("scripts.requests")
local world_facts = require("scripts.world_facts")
local alt_mode = require("scripts.alt_mode")
local belt_switch = require("scripts.belt_switch")
local gfx = require("scripts.gfx")
local mod_gui = require("scripts.mod_gui")
local mod_shortcuts = require("scripts.mod_shortcuts")
local goal = require("scripts.goal")
local drawings = require("scripts.drawings")
local perf = require("scripts.perf")
local bs_opts = require("scripts.belt_sim_options")
local obs_cache = require("scripts.obs_cache")
local gc_pace = require("scripts.gc_pace")
-- (Its event ids are made as it loads: unconditionally, the same on every peer. link.lua)
local link = require("scripts.link")
local recipe_events = require("scripts.recipe_events")
local ending = require("scripts.ending")
local chat_lines = require("scripts.chat_lines")
local loaded = require("scripts.loaded")

local zenith_button = require("scripts.zenith_button")
script.on_init(function()
  session.init_storage()
  zenith_button.update_all()
end)
-- A peer that loads a save (multiplayer join, save/load) starts with empty /f3d-perf and /f3d-bs switch caches
-- until its first on_tick; an event handled before then (another mod's on_tick, a build in the join tick) took
-- the 0.3.3 paths off on that peer only and wrote different storage (desync). Read both caches on load.
-- Both only read storage and fill module-local tables, which on_load allows.
script.on_load(function()
  session.on_load()
  inserters.on_load()
  perf.sync()
  bs_opts.read_options()
end)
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
  chat_lines.flush()  -- (each in a barrier of its own)
  barrier.call("link", link.raise)
  if not perf.exp("obs_cache_034") then
    obs_cache.invalidate()
  end
end)

-- In this order: queued world data goes first, so a fresh client gets its welcome before any
-- live state.
local STEPS = {
  { "transport", transport.flush }, { "tracker", tracker.tick }, { "puppet", puppet.tick },
  { "repair", repair.tick }, { "combat", combat.tick }, { "turrets", turrets.tick }, { "shots", shots.tick },
  { "driving", driving.tick }, { "screens", screens.tick },
  { "inventory", inventory.tick }, { "crafting", crafting.tick }, { "research", research.tick },
  { "map", map.tick }, { "lod", lod.tick }, { "trains", trains.tick }, { "logistics", logistics.tick }, { "platforms", platforms.tick },
  { "planets", planets.tick }, { "space", space.tick }, { "collectors", collectors.tick }, { "hull", hull.tick },
  { "world", world.tick }, { "movers", movers.tick }, { "robots", robots.tick }, { "belt_items", belt_items.tick }, { "belt_lanes", belt_items.far_tick },
  { "ground_items", ground_items.tick }, { "fluids_power", fluids_power.tick },
  { "movers_states", movers.states_tick },
  { "inserters", inserters.tick }, { "sky", sky.tick }, { "smoke", smoke_data.tick }, { "pollution", pollution.tick }, { "trees", tree_watch.tick }, { "ui_actions", ui_actions.tick }, { "area_jobs", area_jobs.tick }, { "alt_mode", alt_mode.tick }, { "belt_switch", belt_switch.tick },
  { "alerts", alerts.tick }, { "equipment", equipment.tick }, { "players", players.tick },
  { "enemies", enemies.tick }, { "enemy_sight", enemy_sight.tick }, { "requests", requests.tick }, { "world_facts", world_facts.tick }, { "gfx", gfx.tick }, { "mod_gui", mod_gui.tick },
  { "mod_shortcuts", mod_shortcuts.tick }, { "goal", goal.tick }, { "drawings", drawings.tick },
}

-- Near-world simulation steps run ahead of background map/lod/trains/space scans, bulk outbox
-- flushes at index 1, and priority outbox flushes again at the end of serve() so interactive
-- replies and unblocked deltas leave on the same tick. Share step entries with STEPS so runtime
-- step wrappers (tests) affect both tables.
local FAST_ORDER = {
  "transport", "tracker", "puppet", "repair", "combat", "turrets", "shots", "driving", "screens",
  "inventory", "crafting", "research",
  "world", "movers", "robots", "belt_items", "belt_lanes", "ground_items", "fluids_power", "movers_states", "inserters",
  "map", "lod", "trains", "logistics", "platforms", "planets", "space", "collectors", "hull",
  "sky", "smoke", "pollution", "trees", "ui_actions", "area_jobs", "alt_mode", "belt_switch", "alerts", "equipment", "players",
  "enemies", "enemy_sight", "requests", "world_facts", "gfx", "mod_gui", "mod_shortcuts", "goal", "drawings",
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
  obs_cache.begin_serve()
  -- The tick's work budget (budget.lua): jobs that can be big take their slices from it.
  budget.begin()
  -- Belt items' share of this tick first, so the periodic jobs that may wait keep off it.
  budget.commit(belt_items.planned_units(), "bi")
  -- Hand-crafts are counted before anything here moves items, and the bag looked at after it all (crafting.lua).
  barrier.call("crafts", crafting.settle)
  if session.handshaking() then
    local tname = profile.prof034_on() and "transport.flush" or "transport"
    profile.run(tname, barrier.call, "transport", transport.flush)
    profile.run("handshake", barrier.call, "handshake", session.handshake_tick)
  else
    local flush_end = perf.on("flush_end")
    local prof034 = profile.prof034_on()
    for _, step in ipairs(flush_end and STEPS_FAST or STEPS) do
      -- Each step once, inside its own barrier (barrier.lua), so one failing leaves the others.
      local sname = (prof034 and step[1] == "transport") and "transport.flush" or step[1]
      profile.run(sname, barrier.call, step[1], step[2])
    end
    if flush_end then
      local pname = prof034 and "transport.flush_priority" or "transport"
      profile.run(pname, barrier.call, "transport", transport.flush_priority)
    end
  end
  barrier.call("crafts", crafting.end_tick)
  budget.finish()
end

-- Lists made from prototypes alone (the handshake's dictionaries, Factoriopedia's index, the signals) cost 8-38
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
  registry.name_parts,
  function() smoke_data.warm(registry) end,
  pedia.warm_signals,
  mod_shortcuts.warm,
  world_facts.warm,
}
local warmed = 0

script.on_event(defines.events.on_tick, function()
  perf.sync()
  obs_cache.begin_tick()
  if warmed < #WARM then
    warmed = warmed + 1
    profile.run("warm", barrier.call, "warm", WARM[warmed])
  end
  profile.run("poll", barrier.call, "poll", transport.poll)
  barrier.call("mp", mp.tick)  -- clients counted, each its slot, rate floor and budget share (mp.lua)
  barrier.call("gov", gov.tick)  -- the bridge governor: pressure from the clients' UPS reports, what each is served (gov.lua)
  if recipe_events.enabled() then
    profile.run("recipe_events", recipe_events.flush_tick)
  end
  barrier.call("alone", puppet.alone_tick)  -- who plays the save in single-player, noted once (puppet.lua played_alone)
  profile.run("bridge", session.each_client, barrier.call, "serve", serve)
  barrier.call("link", link.raise)  -- clients that timed out
  barrier.call("chat", chat_lines.tick)
  local etname = profile.prof034_on() and "transport.end_tick" or "transport"
  profile.run(etname, barrier.call, "transport", transport.end_tick)
  barrier.call("launch", session.launch_tick)
  barrier.call("corpses", corpses.tick)  -- the map's corpses marked once after loading (corpses.lua)
  barrier.call("renames", schedule_edit.tick)  -- schedules that follow a renamed station (schedule_edit.lua)
  barrier.call("shot_hold", console.hold_tick)
  barrier.call("save_back", save_back.tick)  -- the debug menu's speed again after a save (save_back.lua)
  -- The garbage collector's work, once a tick after the rest (gc_pace.lua; `/f3d-perf gc_pace`).
  gc_pace.short = perf.on("gc_short")
  profile.run("gc", barrier.call, "gc", gc_pace.tick, perf.on("gc_pace"))
  if profile.tracing() then
    -- (Tracing only: the collector's steps this tick beside f3dtrace's times: steps, KB freed, cycle ended,
    -- sweeping, heap KB.)
    log("f3dgc " .. game.tick .. " " .. (gc_pace.last_n or 0) .. " " .. math.floor(gc_pace.last_freed or 0) .. " "
      .. (gc_pace.last_done and 1 or 0) .. " " .. (gc_pace.last_sweep and 1 or 0) .. " " .. math.floor(collectgarbage("count")) .. " " .. gc_pace.counts.rescues)
    gc_pace.last_n, gc_pace.last_freed, gc_pace.last_done = 0, 0, false
  end
  profile.late = perf.on("trace_late")
  barrier.call("profile", profile.end_tick)
end)

tracker.register()
-- The fullscreen flash of blasts and lightning, however far off: after tracker.register (blasts.lua has the same event),
-- and before the loop below that serves each client (after it, only the first would hear of them).
require("scripts.flashes").register({ world = require("scripts.world"), transport = require("scripts.transport"),
  teams = require("scripts.map_teams"), guard = barrier.call })
puppet.register()
combat.register()
-- on_object_destroyed takes one handler: shots' projectiles, tracker's rolling stock ghosts, characters' corpses.
script.on_event(defines.events.on_object_destroyed, function(event)
  shots.on_object_destroyed(event)
  tracker.on_object_destroyed(event)
  barrier.call("corpses", corpses.on_object_destroyed, event)
  -- A mod's drawing that a client holds (drawings.lua): told to each client.
  if defines.target_type and event.type == defines.target_type.render_object then
    session.each_client(barrier.call, "drawings", drawings.gone, event.useful_id)
  end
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
commands.add_command("f3d-first", { "command-help.f3d-first" }, admins_only(session.first_command))
commands.add_command("f3d-profile", { "command-help.f3d-profile" }, admins_only(session.profile_command))
commands.add_command("f3d-rate", { "command-help.f3d-rate" }, admins_only(session.rate_command))
commands.add_command("f3d-bs", { "command-help.f3d-bs" }, admins_only(session.bs_command))
commands.add_command("f3d-perf", { "command-help.f3d-perf" }, admins_only(session.perf_command))
commands.add_command("f3d-ih", { "command-help.f3d-ih" }, admins_only(session.ih_command))
-- Zenith's own over RCON (save_back.lua): each answers with one line.
local function answered(fn)
  return admins_only(function(cmd)
    local text = fn(cmd)
    local p = cmd.player_index and game.get_player(cmd.player_index)
    if p then
      p.print("[Zenith] " .. text)
    else
      rcon.print(text)
    end
  end)
end
commands.add_command("f3d-save", { "command-help.f3d-save" }, answered(function(cmd)
  return helpers.table_to_json(save_back.save(cmd.parameter or "", console.release_hold, session.each_client))
end))
commands.add_command("f3d-pause", { "command-help.f3d-pause" }, answered(save_back.pause_command))
commands.add_command("f3d-setting", { "command-help.f3d-setting" }, answered(save_back.setting_command))
-- game.player for the client's Lua commands over RCON (console.lua).
console.register_remote()

-- The modules others look up while the game runs (loaded.lua): before any event.
loaded.set({
  belt_sim = require("scripts.belt_sim"), inserters = inserters, obs_cache = obs_cache,
  recipe_events = recipe_events, session = session,
})

-- Several clients (session.lua): every game event reaches each client's state in turn.
-- Factorio's own Z onto a belt (hybrid, ui_actions.lua drop_put): registered before the
-- per-client wrapper loop so multi-client peers share belt_lanes_changed / wake_unit parity.
script.on_event(defines.events.on_player_dropped_item_into_entity, function(event) barrier.call("dropped_into", ui_actions.on_dropped_into, event) end)
for name, id in pairs(defines.events) do
  if id ~= defines.events.on_tick and id ~= defines.events.on_udp_packet_received then
    local handler = script.get_event_handler(id)
    if handler then
      script.on_event(id, function(event)
        return profile.run_callback(name, session.each_client, barrier.call, name, handler, event)
      end)
    end
  end
end
recipe_events.register()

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
script.on_event(defines.events.on_pre_scenario_finished, function(event) barrier.call("ending", ending.on_finished, event) end)
-- The Zenith button for each player, on top of what these events already do (puppet.lua).
local function also(id, fn, name)
  local before = script.get_event_handler(id)
  script.on_event(id, function(event)
    if before then
      before(event)
    end
    barrier.call(name or "zenith_button", fn, event)
  end)
end
also(defines.events.on_player_created, zenith_button.on_player)
also(defines.events.on_player_joined_game, zenith_button.on_player)
also(defines.events.on_runtime_mod_setting_changed, zenith_button.on_player)
also(defines.events.on_runtime_mod_setting_changed, function(event) ui_actions.on_setting(event, session.each_client) end, "eprops")
also(defines.events.on_player_used_capsule, shots.on_capsule, "shots")  -- on top of tracker.lua's cliff explosives
chat_lines.register(also)

local function also_bs(id, fn)
  if not id then
    return
  end
  local before = script.get_event_handler(id)
  script.on_event(id, function(event)
    if before then
      before(event)
    end
    barrier.call("belt_sim", fn, event)
  end)
end
local function mut_bs(ent, reason, meta)
  loaded.tell("belt_sim", "on_world_mutated", ent, reason, meta)
end
also_bs(defines.events.on_player_fast_transferred, function(event)
  mut_bs(event and event.entity, "fast_transfer", {
    from_player = event and event.from_player,
    is_split = event and event.is_split,
    tick = event and event.tick,
  })
end)
also_bs(defines.events.on_player_dropped_item_into_entity, function(event)
  mut_bs(event and event.entity, "drop_into", {
    from_player = event and event.from_player,
    is_split = event and event.is_split,
    tick = event and event.tick,
  })
end)
also_bs(defines.events.on_research_finished, function()
  if not perf.exp("circuit_ev_034") then
    mut_bs(nil, "research")
  end
end)
local ok_rs, id_rs = pcall(function() return defines.events.on_research_started end)
if ok_rs and id_rs then
  also_bs(id_rs, function()
    if not perf.exp("circuit_ev_034") then
      mut_bs(nil, "research")
    end
  end)
end
