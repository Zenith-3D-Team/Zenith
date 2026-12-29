-- The connection to the 3D client: handshake, keep-alive, and dispatch of incoming commands.
--
-- All of this runs from on_udp_packet_received and on_tick, which every peer replays in the
-- same order, so the state it keeps in `storage` stays deterministic in multiplayer.

local registry = require("scripts.registry")
local transport = require("scripts.transport")
local machine_state = require("scripts.machine_state")
local world = require("scripts.world")
local puppet = require("scripts.puppet")
local screens = require("scripts.screens")
local profile = require("scripts.profile")
local building = require("scripts.building")
local planners = require("scripts.planners")
local history = require("scripts.history")
local combat = require("scripts.combat")
local repair = require("scripts.repair")
local turrets = require("scripts.turrets")
local collectors = require("scripts.collectors")
local shots = require("scripts.shots")
local driving = require("scripts.driving")
local inventory = require("scripts.inventory")
local crafting = require("scripts.crafting")
local research = require("scripts.research")
local map = require("scripts.map")
local map_search = require("scripts.map_search")
local area_jobs = require("scripts.area_jobs")
local teams = require("scripts.map_teams")
local lod = require("scripts.lod")
local pollution = require("scripts.pollution")
local tree_looks = require("scripts.tree_looks")
local trains = require("scripts.trains")
local logistics = require("scripts.logistics")
local planets = require("scripts.planets")
local platforms = require("scripts.platforms")
local platform_edit = require("scripts.platform_edit")
local hull = require("scripts.hull")
local selftest = require("scripts.selftest")
local ui_actions = require("scripts.ui_actions")
local step_sounds = require("scripts.step_sounds")
local smoke_data = require("scripts.smoke_data")
smoke_data.use(transport, world, require("scripts.rate"), require("scripts.budget"), require("scripts.map_teams"))
local equipment = require("scripts.equipment")
local wiring = require("scripts.wiring")
local players = require("scripts.players")
local tiles = require("scripts.tiles")
local capsules = require("scripts.capsules")
local rail_planner = require("scripts.rail_planner")
local rail_blocks = require("scripts.rail_blocks")
local space = require("scripts.space")
local alerts = require("scripts.alerts")
local pedia = require("scripts.pedia")
local force_info = require("scripts.force_info")
local world_facts = require("scripts.world_facts")
local resource_patch = require("scripts.resource_patch")
local spiders = require("scripts.spiders")
local pins = require("scripts.pins")
local belt_items = require("scripts.belt_items")
local movers = require("scripts.movers")
local robots = require("scripts.robots")
local inserters = require("scripts.inserters")
local console = require("scripts.console")
local modules = require("scripts.modules")
local rate = require("scripts.rate")
local photo = require("scripts.photo")
local budget = require("scripts.budget")
local mp = require("scripts.mp")
local gov = require("scripts.gov")
local requests = require("scripts.requests")
local gfx = require("scripts.gfx")
local name_tag = require("scripts.name_tag")
local intro = require("scripts.intro")
local mod_gui = require("scripts.mod_gui")
local mod_shortcuts = require("scripts.mod_shortcuts")
local belt_sim = require("scripts.belt_sim")
local tracker = require("scripts.tracker")
local perf = require("scripts.perf")
local gc_pace = require("scripts.gc_pace")
local barrier = require("scripts.barrier")
local alt_mode = require("scripts.alt_mode")
local link = require("scripts.link")
local mod_owners = require("scripts.mod_owners")
local permissions = require("scripts.permissions")
local chat_lines = require("scripts.chat_lines")
local depleted = require("scripts.depleted_drills")

local M = {}

M.PROTOCOL = 1
M.counts = {
  surface_retired = 0,
  surface_clear_retires = 0,
  surface_delete_retires = 0,
  surface_player_hints = 0,
  surface_player_transitions = 0,
}

local TIMEOUT = 600          -- drop the client after 10 s without a hello
local MAX_EXTRA = 7          -- clients beyond the first, on a server
local RECORDS_PER_MESSAGE = 80
local RESYNC_COOLDOWN = 120

function M.init_storage()
  storage.f3d = storage.f3d or {}
  local s = storage.f3d
  s.subs = s.subs or {}
  s.queue = s.queue or {}
  s.queued = s.queued or {}
  s.rseq = s.rseq or 0
  s.outbox = s.outbox or {}
  s.outbox_head = s.outbox_head or 1
  s.outbox_tail = s.outbox_tail or 0
  s.outbox_prio = s.outbox_prio or {}
  s.outbox_prio_head = s.outbox_prio_head or 1
  s.outbox_prio_tail = s.outbox_prio_tail or 0
  s.outbox_chunks = s.outbox_chunks or {}
  s.outbox_chunk_wait = s.outbox_chunk_wait or {}
  s.focus = s.focus or { x = 0, y = 0, r = 32 }
  s.working = s.working or {}
  s.belt_refresh = s.belt_refresh or {}
  s.pipe_refresh = s.pipe_refresh or {}
  s.wire_sigs = s.wire_sigs or {}
  s.surface_index = s.surface_index or 1
  s.handshake_tick = s.handshake_tick or 0
  s.resync_tick = s.resync_tick or 0
  s.damaged = s.damaged or {}
  storage.f3d_revs = storage.f3d_revs or {}
  if perf.on("shared_revs") and next(storage.f3d_revs) == nil then
    world.seed_shared_revs()
  end
end

local function send_records(kind, records)
  local parts = math.max(1, math.ceil(#records / RECORDS_PER_MESSAGE))
  for part = 1, parts do
    local slice = {}
    for i = (part - 1) * RECORDS_PER_MESSAGE + 1, math.min(part * RECORDS_PER_MESSAGE, #records) do
      slice[#slice + 1] = records[i]
    end
    transport.send_reliable({ t = kind, part = part, parts = parts, l = slice })
  end
end

-- The save's own name, the same for every client and kept when the bridge's version changes: what a
-- player makes in Zenith alone (pins, look-only turns, models chosen for buildings) is kept under it.
-- It is the first name the save's first client had, under which older versions kept those things. What a
-- further client made before 0.3.4 lies under a name of its own visit and isn't found again: only the map
-- seed would tie it to this save, and another save of the same seed has that too.
function M.name_save()
  storage.f3d_save_name = storage.f3d_save_name or M.first_state().save_id or storage.f3d.save_id
end

-- Starts the stream over: welcome, prototype dictionaries, then the client subscribes to chunks.
-- A full resync keeps the remote view of another surface (`keep_view`): clearing it there sent the
-- client back to the character's planet whenever packets were lost (H25: zooming into a planet
-- sometimes jumped back to Nauvis).
function M.handshake(keep_view)
  local s = storage.f3d
  if not (keep_view and s.view_si and game.get_surface(s.view_si)) then
    s.view_si, s.view_at, s.view_from = nil, nil, nil
  end
  s.remote_view = nil
  s.draw = nil  -- (drawings.lua: a new or restarted stream gets them again)
  belt_items.far_reset()
  movers.reset()
  robots.reset()
  rate.reset()
  photo.reset()
  transport.reset()
  world.clear()
  hull.reset()
  puppet.reset()
  screens.reset()
  combat.reset()
  repair.reset()
  turrets.reset()
  collectors.reset()
  shots.reset()
  driving.reset()
  map.reset()
  lod.reset()
  -- The far chunks said to be cached: not on a peer that has loaded since. Counted again, a joiner makes them in
  -- slices like the others, instead of each whole.
  storage.f3d_lod = nil
  pollution.reset()
  tree_looks.reset()
  ui_actions.reset()
  alerts.reset()
  requests.reset()
  world_facts.reset()
  alt_mode.contents_cmd({ on = 0 }) -- a client in Alt-mode says so again after the welcome
  s.working, s.st_at, s.st_in, s.split_sig, s.lamp_col, s.lamp_ao = {}, nil, nil, nil, nil, nil
  s.belt_refresh = {}
  s.pipe_refresh = {}
  s.evq = nil
  s.wire_sigs, s.wire_at, s.wire_in = {}, nil, nil
  s.gi_scan_tick = nil
  s.tr_idle, s.tr_active_tick = nil, nil
  s.handshake_tick = game.tick
  local c = puppet.get()
  name_tag.update(s)
  local surface = world.surface()
  s.surface_index = surface.index
  local p = c and c.position or { x = 0, y = 0 }
  s.focus = { x = p.x, y = p.y, r = 32 }
  s.puppet_unit = c and c.unit_number or 0
  -- A name for this client's stay in this save (the map seed and the tick it was first met): the
  -- client keeps its copies of chunks, the map and the far view under it. A new version of the bridge
  -- and a further client that comes back get a new one, as the counts those copies are checked
  -- against (`revs`) start over then too.
  if not s.save_id then
    local ok, seed = pcall(function() return game.surfaces[1].map_gen_settings.seed end)
    s.save_id = string.format("%s-%d", ok and tostring(seed) or "0", game.tick)
  end
  M.name_save()
  gfx.reset()
  transport.send_reliable(gfx.welcome_fields(M.surface_fields(surface, {
    t = "welcome",
    v = M.PROTOCOL,
    mod = script.active_mods["factorio-3d-bridge"],
    u = c and c.unit_number or 0,
    x = world.fixed(p.x),
    y = world.fixed(p.y),
    mp = game.is_multiplayer(),
    -- Square subscriptions (`sub` o, r, w) out to world.MAX_RADIUS: a client asks older bridges for a list.
    sq = world.MAX_RADIUS,
    sid = s.save_id,
    -- The planning commands take a surface of their own (`si`, MAP_OK).
    psi = 1,
    -- Factoriopedia's pages as this bridge makes them: the client keeps them on its disk by this number too.
    pv = pedia.VERSION,
    wid = storage.f3d_save_name,
    -- The link between add-ons and their mods (link.lua), its version.
    ext = link.VERSION,
    -- A filmed scene's cue tick set by remote.call("zenith", "set_cue", tick) (link.lua), if any.
    cue = link.cue(),
    -- The binary wire version it sends this client (transport.lua), absent for JSON text.
    bin = s.client and s.client.bin or nil,
    -- Distant Horizon LOD support (lod.lua), present when the client's hello asked for `lod`.
    lod = s.client and s.client.lod and 1 or nil,
    -- Trees' records say how each looks (tree_looks.lua), for a hello with `tv`: the client keeps such copies apart.
    tv = s.client and s.client.tv and 1 or nil,
    -- Freeplay's first words, for a person new to a new world (intro.lua).
    intro = intro.field(s, c),
    -- `chat` with `to` is understood (chat_lines.lua): without it a whisper would be said to everybody.
    ct = 1,
    -- The qualities by level, for a client with `sf`: an exact splitter filter's mask counts in this order.
    sfq = s.client and s.client.sf and registry.qualities() or nil,
    -- `throw` takes `si` for the artillery remote (capsules.lua M.afar).
    ra = perf.on("remote_artillery") and 1 or nil,
  }, c)))
  -- The rest a stage a tick (handshake_tick): together they took 35 ms in one tick on the owner's
  -- save. Meanwhile only the transport and the stages run (control.lua), as before for one tick.
  s.hs_stage = 1
end

-- The handshake after the welcome, in order, with each stage's price in work units.
-- The name <-> id dictionaries, the entity records, eprops and item uses are made once per load
-- (control.lua's warm-up), so those stages' prices are their sending: building the messages'
-- slices. The tile, item, fluid and decorative records are listed from the dictionaries each time.
local HANDSHAKE_STAGES = {
  { 100, function() send_records("protos", registry.entity_records()) end },
  { 100, function(s)
    send_records("tprotos", registry.tile_records())
    send_records("iprotos", registry.item_records())
    send_records("fprotos", registry.fluid_records())
    if s.client and s.client.dc then
      send_records("dprotos", registry.decorative_records())
    end
  end },
  { 100, function()
    transport.send_reliable({ t = "ready" })
    ui_actions.send_eprops()
    -- The steps' sounds from the prototypes (step_sounds.lua), in parts; none without the list.
    for _, msg in ipairs(step_sounds.messages(registry)) do
      transport.send_reliable(msg)
    end
    smoke_data.send(registry) -- `smk`, for a client that says so
  end },
  { 100, function() tiles.item_uses() end },
  -- Where each prototype comes from (`phist`, mod_owners.lua), for tooltips' mod owners.
  { 100, function() mod_owners.send() end },
  -- Things' own names (`names`), where the locale's text for their inner name isn't it. (Made while loading, only sent
  -- here: with the shortcuts below they fit the tick of the two before.)
  { 80, function()
    local parts = registry.name_parts()
    for i, l in ipairs(parts) do
      transport.send_reliable({ t = "names", part = i, parts = #parts, l = l })
    end
  end },
  -- (Before the state's stage, whose cost ends its tick: after it, the handshake took a tick more.)
  { 20, mod_shortcuts.send },
  { 400, function(s)
    puppet.send_initial()
    inventory.send_initial()
    crafting.invalidate()
    research.send_initial()
    planners.send_initial()
    logistics.send_initial()
    map.send_initial()
    planets.send_initial()
    equipment.send_initial()
    players.send_initial()
    ui_actions.clip_get({}) -- (an empty one too: the client may still draw another save's copy)
    mod_gui.reset() -- the new client gets every mod window on mod_gui's next round
    s.plat_sent = nil -- platforms.tick sends the panel's data within a second
    s.goal = nil -- and goal.tick the scenario's goal
    if s.client and s.client.tell_old then
      s.client.tell_old = nil
      puppet.message("This Zenith is older than the Zenith Bridge mod in this game: update Zenith.")
    end
  end },
}

function M.handshaking()
  return storage.f3d.hs_stage ~= nil
end

-- Stages of the handshake while the budget allows (one always runs in its tick).
function M.handshake_tick()
  local s = storage.f3d
  while s.hs_stage do
    local stage = HANDSHAKE_STAGES[s.hs_stage]
    if not stage then
      s.hs_stage = nil
      return
    end
    if not budget.can(stage[1], "handshake") then
      return
    end
    budget.spend(stage[1], "handshake")
    s.hs_stage = s.hs_stage + 1
    if not HANDSHAKE_STAGES[s.hs_stage] then
      s.hs_stage = nil
    end
    stage[2](s)
  end
end

-- The surface's name and index, and on a platform its index (pf), else the planet's name.
function M.surface_fields(surface, msg, character)
  msg.surface = surface.name
  msg.si = surface.index
  local p = platforms.of_surface(surface)
  if p then
    msg.pf = p.index
  else
    msg.planet = platforms.planet_of(surface)
    local client = storage.f3d.client
    if client and client.lod and client.fc and character and character.surface == surface then
      msg.fog = lod.arrival_chart(surface, character.force, math.floor(msg.x / 8192), math.floor(msg.y / 8192))
    end
  end
  return msg
end

-- The character moved to another surface (a platform and back, or the player's own trip in
-- single-player), or the remote view looks at another one (`view`). Lighter than a handshake:
-- the prototypes stay, and so do the inventory, the quickbar and research; the world is dropped
-- and the client subscribes again. Everything reliable from the old surface was queued before the
-- `surface` message, so the client can drop the old world when it arrives.
local retire_outbox_for_surface

function M.change_surface(c)
  local s = storage.f3d
  local surface = world.surface()
  local p = c.position
  if surface ~= c.surface and s.view_at then
    p = s.view_at
  end
  belt_items.far_reset()
  movers.reset()
  robots.reset()
  world.clear()
  hull.reset()
  screens.reset()
  combat.reset()
  repair.reset()
  turrets.reset()
  collectors.reset()
  shots.reset()
  driving.reset()
  map.reset()
  lod.reset()
  pollution.reset()
  tree_looks.reset()
  puppet.reset()
  s.working, s.st_at, s.st_in, s.split_sig, s.lamp_col, s.lamp_ao = {}, nil, nil, nil, nil, nil
  s.belt_refresh = {}
  s.pipe_refresh = {}
  s.evq = nil
  s.wire_sigs, s.wire_at, s.wire_in = {}, nil, nil
  s.gi_scan_tick = nil
  s.tr_idle, s.tr_active_tick = nil, nil
  local prev_si = s.surface_index
  if prev_si and prev_si ~= surface.index then
    retire_outbox_for_surface(s, prev_si)
  end
  s.surface_index = surface.index
  s.focus = { x = p.x, y = p.y, r = 32 }
  local msg = M.surface_fields(surface, { t = "surface", x = world.fixed(p.x), y = world.fixed(p.y) }, c)
  if surface ~= c.surface then
    msg.view = 1
  end
  transport.send_reliable_priority(msg)
  name_tag.update(s) -- (the game took it away as the character left the other surface)
  puppet.send_initial()
  platforms.send()
  planets.send_planet()
  planets.territories_soon()
end

---------------------------------------------------------------------------------------------
-- Several clients. The first client's state is storage.f3d, as it always was. On a server, a
-- hello from another port starts another client with a whole state of its own (and its own
-- character), kept in storage.f3d_extra by port; while it is served (its packets, its tick, each
-- game event) it is swapped in as storage.f3d, so every module works on "the client" unchanged.

local function extras()
  storage.f3d_extra = storage.f3d_extra or {}
  return storage.f3d_extra
end

-- Runs fn(...) with `state` as storage.f3d.
local first = nil  -- the first client's state while another is served (M.first_state)
function M.serve(state, fn, ...)
  local primary = storage.f3d
  local outer = first == nil
  if outer then
    first = primary
  end
  storage.f3d = state
  local ok, r1, r2, r3 = pcall(fn, ...)
  storage.f3d = primary
  if outer then
    first = nil
  end
  if not ok then
    error(r1, 0)
  end
  return r1, r2, r3
end

-- The first client's state, whichever is served now (link.lua finds clients from it).
function M.first_state()
  return first or storage.f3d
end
teams.init({ first_state = M.first_state, serve = M.serve })
platform_edit.first_state = M.first_state

local each_depth = 0

-- True while M.each_client is fanning out to every client state.
function M.in_each_client()
  return each_depth > 0
end

belt_sim.set_session(M.first_state, M.serve, M.in_each_client)
world.set_session(M.first_state, M.in_each_client)

local function each_client_body(fn, ...)
  if first and storage.f3d ~= first then
    -- An event the bridge raised itself while it serves another client (what that player builds or mines is an event at
    -- once): the first client hears of it too, and the one being served once, in the loop.
    M.serve(first, fn, ...)
  else
    fn(...)
  end
  for _, state in pairs(extras()) do
    M.serve(state, fn, ...)
  end
end

-- Runs fn(...) for the first client's state (connected or not, as before), then for each other
-- client's. Decrements depth even if a client callback errors so nesting never gets stuck.
function M.each_client(fn, ...)
  each_depth = each_depth + 1
  local ok, err = pcall(each_client_body, fn, ...)
  each_depth = each_depth - 1
  if not ok then
    error(err, 0)
  end
end

-- (From the first client's state: each_client goes on from it to the others, and another may be served now.)
tracker.everyone = function(fn, ...)
  M.serve(M.first_state(), M.each_client, fn, ...)
end
world.everyone = tracker.everyone

-- {player_index}: the player pressed "Show in Zenith" in the real game; the client playing their
-- character (single-player: the one client) is told to come to the front. True when one was.
-- A save keeps the client it was saved with: until the timeout drops it, a loaded game would send
-- `raise` to a Zenith that is gone and the key would do nothing. A live client says hello every
-- second, so one not heard from in 3 s isn't raised.
-- The tick goes on from the save's, though, so a client heard just before the save was made still
-- looks fresh after loading it. In single-player (one peer, so a module-local flag can't desync) a
-- loaded game raises no client until one says hello after the load.
M.RAISE_FRESH = 180
-- Ticks a raised Zenith has to say hello before it is taken for gone (it says hello every second).
M.RAISE_ANSWER = 90
local heard_since_load = true
function M.on_load()
  heard_since_load = false
end
function M.show_3d(event)
  local s = storage.f3d
  if s.client and game.tick - (s.client.last_seen or 0) <= M.RAISE_FRESH
      and (heard_since_load or game.is_multiplayer())
      and (not game.is_multiplayer() or puppet.owner() == game.get_player(event.player_index)) then
    log("[Zenith] Show in Zenith: raising the connected Zenith")
    transport.send_now({ t = "raise" })
    -- Say so, and watch that it answers: a live Zenith says hello within a second. One that
    -- doesn't (closed, hung) isn't waited for: the launcher is asked, so the key never looks dead.
    local player = game.get_player(event.player_index)
    if player and player.valid then
      player.print({ "f3d-launch.raising" })
    end
    s.client.raised = { tick = game.tick, player = event.player_index }
    return true
  end
  return false
end

-- Where Zenith's launcher listens (server/factorio-with-zenith.ps1, started with Factorio): asked to
-- start Zenith when "Show in Zenith" finds no client to raise. On a server the datagram goes from
-- the pressing player's own machine (for_player), where their launcher runs.
M.LAUNCH_PORT = 34209

-- Ticks the launcher has to answer (`launching`) before the player is told it isn't there. It answers
-- within milliseconds, and the button should explain itself at once when it can't start Zenith.
-- Without --enable-lua-udp Factorio takes send_udp and sends nothing (checked in 2.1.24), so this wait
-- is also how a game started without the launch options is found out.
M.LAUNCH_WAIT = 45
M.LAUNCH_HELP = "f3d-launch-help"

M.DOWNLOAD_URL = "https://github.com/Zenith-3D-Team/Zenith/releases"

-- Nothing on screen would otherwise say why the button did nothing: a window with what is missing,
-- step by step. A player may have this mod from the portal and no Zenith yet, or Zenith and a
-- Factorio started without its launch options; the bridge can't tell those apart (a mod can't look
-- for a program), so with no launcher both steps show. why:
--   "none"   no launcher answered: Factorio wasn't started with Zenith's launch options;
--   "zenith" the launcher answered but has no Zenith to start (never opened here: moved = false;
--            moved or removed since it was last opened: moved = true).
function M.launch_help(index, why, moved)
  log("[Zenith] Show in Zenith: can't start Zenith (" .. tostring(why) .. "), showing what is missing")
  local player = game.get_player(index)
  if not (player and player.valid) then
    return
  end
  local screen = player.gui.screen
  if screen[M.LAUNCH_HELP] then
    screen[M.LAUNCH_HELP].destroy()
  end
  local frame = screen.add({ type = "frame", name = M.LAUNCH_HELP, direction = "vertical",
    caption = { "f3d-launch.title" } })
  frame.force_auto_center()
  local function text(key, bold)
    local label = frame.add({ type = "label", caption = { key } })
    label.style.single_line = false
    label.style.maximal_width = 560
    if bold then
      label.style.font = "default-bold"
    end
  end
  local function copy_box(value)
    local box = frame.add({ type = "textfield", text = value })
    box.style.width = 560
  end
  text("f3d-launch.intro")
  if why == "zenith" then
    text(moved and "f3d-launch.step1-moved" or "f3d-launch.step1", true)
    copy_box(M.DOWNLOAD_URL)
    text("f3d-launch.step2-done")
  else
    text("f3d-launch.step1", true)
    copy_box(M.DOWNLOAD_URL)
    text("f3d-launch.step2", true)
  end
  text("f3d-launch.copy")
  text("f3d-launch.then")
  text("f3d-launch.or")
  frame.add({ type = "button", name = M.LAUNCH_HELP .. "-close", caption = { "f3d-launch.close" } })
end

function M.ask_launch(event)
  log("[Zenith] Show in Zenith: no Zenith connected, asking the launcher on " .. M.LAUNCH_PORT)
  local data = helpers.table_to_json({ t = "launch", k = game.tick })
  if game.is_multiplayer() then
    -- Sent from that player's machine only: whether it failed there isn't known to every peer,
    -- so nothing here may depend on it (desync). The wait covers both.
    pcall(helpers.send_udp, M.LAUNCH_PORT, data, event.player_index)
  else
    pcall(helpers.send_udp, M.LAUNCH_PORT, data)  -- without --enable-lua-udp it sends nothing: the wait finds out
  end
  local s = storage.f3d
  s.launch_wait = s.launch_wait or {}
  s.launch_wait[event.player_index] = game.tick + M.LAUNCH_WAIT
  s.launch_gate = game.tick + M.LAUNCH_WAIT
end

-- The launcher answered: it is there, and starts (or brings forward) Zenith itself, or says it has
-- no Zenith to start (`need` "zenith").
function M.launch_answered(event, msg)
  local waits = storage.f3d.launch_wait
  if not waits then
    return
  end
  local index = tonumber(event.player_index) or 0
  if waits[index] then
    waits[index] = nil
  elseif index == 0 then
    -- Read by the server (or single-player): the host's own launcher.
    for i in pairs(waits) do
      waits[i] = nil
      index = i
      break
    end
  end
  local player = index > 0 and game.get_player(index)
  if not (player and player.valid) then
    return
  end
  if msg and msg.need == "zenith" then
    return M.launch_help(index, "zenith", msg.moved == 1)
  end
  local help = player.gui.screen[M.LAUNCH_HELP]
  if help then
    help.destroy()
  end
  -- Zenith takes a while to start and join a big save: say it's coming, or the key looks dead.
  player.print({ "f3d-launch.starting" })
end

-- Each tick while a player waits: read their own machine's packets (a joined player's launcher
-- answers there), and show the help once the wait is over.
function M.launch_tick()
  local waits = storage.f3d.launch_wait
  if not waits or next(waits) == nil then
    return
  end
  for index, due in pairs(waits) do
    if game.is_multiplayer() then
      pcall(helpers.recv_udp, index)
    end
    if game.tick >= due then
      waits[index] = nil
      M.launch_help(index, "none")
    end
  end
end

function M.on_gui_click(event)
  local e = event.element
  if e and e.valid and e.name == M.LAUNCH_HELP .. "-close" then
    local frame = e.parent
    if frame and frame.valid then
      frame.destroy()
    end
  end
end

-- What a further client's player made and is in the middle of, beside the character: it waits with it
-- (`storage.f3d_parked_rest`, by the same key as f3d_parked) and is theirs again when they are back. The first client's
-- stays in its state. (Kept over a new version of the bridge as well: KEPT_ACROSS_VERSIONS.)
local RESTS = { "quickbar", "hist", "hist_scratch", "clipboard", "lib_cursor", "clip_history", "clip_head", "clip_count",
  "clip_at", "death", "dead_requests", "respawn", "trip", "own_color" }
-- Of those, what goes with the player, whichever character they play; the quickbar, a death and the colour chosen for the
-- bridge's own character stay with the character.
local MADE = { "hist", "hist_scratch", "clipboard", "lib_cursor", "clip_history", "clip_head", "clip_count", "clip_at" }
local WITH_CHARACTER = { "quickbar", "death", "dead_requests", "respawn", "trip", "own_color" }

-- Takes these out of a state (or a rest): a table of them, nil when there is nothing.
local function take_out(s, names)
  local out = {}
  for _, name in ipairs(names) do
    out[name], s[name] = s[name], nil
  end
  return next(out) ~= nil and out or nil
end

-- The script inventories among them would stay in the save for good once nobody comes back for them.
local function forget_rest(rest)
  if not rest then
    return
  end
  if history.release then
    history.release(rest)
  end
  for _, name in ipairs({ "hist_scratch", "clipboard", "lib_cursor", "clip_history" }) do
    local inventory = rest[name]
    if inventory and inventory.valid then
      inventory.destroy()
    end
  end
end

-- Several players may have the first place one after the other (cid_rank): what each made waits for them, by lasting id (or
-- session, for one that says none), in `storage.f3d_made`: {tick, made}. `s.made_by`: {key, cid, pn}, whose is in `s`.
local MAX_MADE = 16
local function keep_made(key, made)
  if not made then
    return
  end
  local all = storage.f3d_made or {}
  storage.f3d_made = all
  if all[key] then
    forget_rest(all[key].made)
  end
  all[key] = { tick = game.tick, made = made }
  local n, oldest = 0, nil
  for k, e in pairs(all) do
    n = n + 1
    if k ~= key and (not oldest or e.tick < all[oldest].tick or (e.tick == all[oldest].tick and k < oldest)) then
      oldest = k
    end
  end
  if n > MAX_MADE then
    forget_rest(all[oldest].made)
    all[oldest] = nil
  end
end

-- (hello) The first place has a new client: another player than the last starts with what is theirs.
local function change_hands(s)
  local c, was = s.client, s.made_by
  if not was and s.cids then
    was = { key = s.cids[1], cid = s.cids[1] }
  end
  local key = c.cid or c.sid
  local same = not was or was.key == key
  if not same and not was.cid then
    -- (An older Zenith has a new session each time, and says an id once it is updated.)
    same = not (was.pn and c.pn and was.pn ~= c.pn) and (not c.cid or not s.cids)
  end
  if not same then
    keep_made(was.key, take_out(s, MADE))
    local all = storage.f3d_made
    for name, v in pairs(all and all[key] and all[key].made or {}) do
      s[name] = v
    end
    if all then
      all[key] = nil
    end
  end
  s.made_by = { key = key, cid = c.cid, pn = c.pn }
end

-- What a client that goes on beside the first made while it had the first place, or nil.
local function take_made(s, key)
  local by, c = s.made_by, s.client
  if by and by.key == key and not (c and (c.cid or c.sid) == key) then
    s.made_by = nil
    return take_out(s, MADE)
  end
  local all = storage.f3d_made
  local e = all and all[key]
  if e then
    all[key] = nil
  end
  return e and e.made or nil
end

-- A character (nil: dead) and what goes with it wait for a client (`who`: cid, pn) to come back: by its lasting id (hello
-- `cid`), or for one that says none by its session id, the `key`. Returns the key, nil when there is nothing.
local function park(who, c, rest, key)
  storage.f3d_parked = storage.f3d_parked or {}
  storage.f3d_parked_at = storage.f3d_parked_at or {}
  storage.f3d_parked_cid = storage.f3d_parked_cid or {}
  storage.f3d_parked_pn = storage.f3d_parked_pn or {}
  storage.f3d_parked_rest = storage.f3d_parked_rest or {}
  local parked, cids, rests = storage.f3d_parked, storage.f3d_parked_cid, storage.f3d_parked_rest
  if not c and not rest then  -- (dead, there is no character, but a quickbar and the way to respawn)
    return nil
  end
  while (cids[key] and cids[key] ~= who.cid) or (parked[key] and parked[key].valid and parked[key] ~= c) do
    key = key .. "+"  -- (never over a character that waits, for another id or this one)
  end
  forget_rest(rests[key])
  parked[key], rests[key], cids[key] = c, rest, who.cid
  storage.f3d_parked_at[key] = game.tick
  -- (One that says no id: its Factorio's account, by which a Zenith with an id finds it once, own_parked.)
  storage.f3d_parked_pn[key] = not who.cid and who.pn or nil
  return key
end

-- The character (nil: dead) and the rest that wait under a key, which are somebody's again, and since when they waited and
-- for which lasting id.
local function unpark(key)
  local out = {}
  for i, name in ipairs({ "f3d_parked", "f3d_parked_rest", "f3d_parked_at", "f3d_parked_cid", "f3d_parked_pn" }) do
    local all = storage[name]  -- (an older bridge kept fewer of them)
    if all then
      out[i], all[key] = all[key], nil
    end
  end
  return out[1], out[2], out[3], out[4]
end

-- Returns the key under which its character waits, for a client beside the first.
local function drop_client()
  local s = storage.f3d
  local waits
  local port = s.client and s.client.port
  transport.forget_mux(port)
  link.client_changed(port, false)
  name_tag.remove(s) -- (a second client's state is forgotten below, and what drew the name with it)
  if s.extra and port then
    waits = park(s.client, s.puppet and s.puppet.valid and s.puppet or nil, take_out(s, RESTS), s.client.sid)
    extras()[port] = nil
  end
  if not rate.held() then
    s.rate = nil
  end
  s.photo_until = nil
  puppet.reset()
  screens.reset()
  combat.reset()
  repair.reset()
  turrets.reset()
  collectors.reset()
  shots.reset()
  driving.reset()
  map.reset()
  area_jobs.reset()
  lod.reset()
  pollution.reset()
  tree_looks.reset()
  world.clear()
  hull.reset()
  transport.reset()
  belt_items.far_reset()
  movers.reset()
  robots.reset()
  -- (The belt simulation's loaded belts and lanes: not kept in the save for a client that left.)
  belt_sim.drop()
  s.spks, s.spks_wait = nil, nil  -- (nor its speakers, speakers.lua)
  s.working, s.st_at, s.st_in, s.split_sig, s.lamp_col, s.lamp_ao = {}, nil, nil, nil, nil, nil
  s.wire_sigs, s.wire_at, s.wire_in = {}, nil, nil
  s.hs_stage = nil
  s.belt_refresh = {}
  s.pipe_refresh = {}
  s.evq = nil
  s.bp_up = nil  -- a blueprint string half arrived (planners.lua)
  s.client = nil
  -- (The surfaces' chunks, lod.lua, are listed for all clients: kept while one is left.)
  if not M.first_state().client and next(extras()) == nil then
    storage.f3d_chunks = nil
  end
  return waits
end

-- What outlives a client when the bridge's version changes: the character and whose it is, what
-- the player made, and the script inventories (dropped, they would stay in the save for good).
-- Everything else in a client's state is its connection and its jobs, and a save keeps those half
-- done in the old version's shape (a research job half sent and 0.1.1's belt round each stopped the
-- game when a new bridge read them). Nothing else can be needed: a new client beside the first
-- starts with only `extra`, its character and what init_storage makes (add_client).
local KEPT_ACROSS_VERSIONS = {
  extra = true, puppet = true, own_character = true, held_for = true, owner_index = true, owner_checked = true,
  owner_pick = true, client_pick = true, recheck = true, was_mp = true,
  zenith_owner = true, played_for = true, handed = true, cids = true, cid_pn = true, cid_sure = true, owed = true, unnamed = true,
  tag = true, explored = true, explored_forces = true,
}
-- The quickbar, the undo history, the clipboard and its history (ui_actions.lua, B3), a death.
for _, key in ipairs(RESTS) do
  KEPT_ACROSS_VERSIONS[key] = true
end
-- Who played the world in single-player, and the players the client was told of (puppet.lua played_alone, tell_split).
KEPT_ACROSS_VERSIONS.alone, KEPT_ACROSS_VERSIONS.split_told = true, true
-- The visitor in the first place (guest_out), and whose undo and clipboard are in it (change_hands).
KEPT_ACROSS_VERSIONS.guest, KEPT_ACROSS_VERSIONS.made_by = true, true

local function start_clean()
  depleted.take_over()  -- the planners with the depleted-drill filter
  -- (The resets stop the character walking, shooting and riding. An old state may not have what
  -- they read, and failing here would refuse the save.)
  local s = storage.f3d
  if not s.extra and not s.cids and s.client and s.client.pn then
    s.cid_pn = s.client.pn  -- (a bridge before the ids: whose the first character is, by name; named_first)
  end
  local ok, err = pcall(drop_client)
  if not ok then
    log("[Zenith] dropping a client from an older bridge: " .. tostring(err))
  end
  local s = storage.f3d
  world.seed_shared_revs(s.revs, s.revs_floor)
  for key in pairs(s) do
    if not KEPT_ACROSS_VERSIONS[key] then
      s[key] = nil
    end
  end
  M.init_storage()
end

-- A save loaded with other mods. On a new version of the bridge the save's clients and half-done
-- jobs are dropped, so the next hello starts a clean handshake; only `storage` changes, from what
-- the save holds, so every peer ends up the same.
function M.on_configuration_changed(data)
  M.each_client(M.init_storage)
  M.name_save()  -- before start_clean forgets the name an older version gave it
  map.share_explored()
  local change = data and data.mod_changes and data.mod_changes["factorio-3d-bridge"]
  if change and change.old_version and change.old_version ~= change.new_version then
    log("[Zenith] the bridge went from " .. tostring(change.old_version) .. " to " .. tostring(change.new_version)
      .. ": this save's clients and their unfinished work are dropped")
    -- A world an older bridge played isn't new, whatever freeplay says (bridges up to 0.2.1 told it nothing):
    -- no crash site there (takeover.lua). Asked before start_clean, which forgets `save_id`.
    M.each_client(function()
      local s = storage.f3d
      if storage.f3d_crash_site == nil and (s.own_character or s.puppet or s.save_id) then
        storage.f3d_crash_site = false
      end
    end)
    M.each_client(start_clean)
    -- A bridge without name tags (an older one in between) forgets them in storage and leaves their texts.
    rendering.clear("factorio-3d-bridge")
    storage.f3d_extra = {}
    storage.f3d_chunks = nil
  end
  storage.f3d_cd_sigs = nil
end

---------------------------------------------------------------------------------------------
-- Commands from the client

local handlers = {}
-- (Within one packet, M.on_packet) The port of a client of the relay whose place this hello, another Zenith's, took.
local came_over

-- A hello's `dd` (tiles out to which the client draws decoratives), or nil: a whole number 0-4096.
-- The binary wire version this bridge sends a client whose hello says `bin` (the highest it reads),
-- nil for JSON text: an older client, the map setting off, or a Factorio without string.pack.
local function binary_version(v)
  v = tonumber(v)
  if v and v >= 1 and string.pack and settings.global["f3d-binary-messages"].value then
    return math.min(math.floor(v), transport.WIRE_VERSION)
  end
  return nil
end

local function decorative_distance(v)
  v = tonumber(v)
  if v and v == v and v >= 0 then
    return math.min(4096, math.floor(v))
  end
  return nil
end

-- A hello's `chr`: how many chunks round the character it wants charted (map.lua chart_reach), or nil: as Factorio.
local function chart_chunks(v)
  v = tonumber(v)
  if v and v >= 3 then
    return math.min(5, math.floor(v))
  end
  return nil
end

-- A hello's `pn` (the Factorio account the client's PC plays under, L13), or nil.
local function player_name(v)
  if type(v) == "string" and v ~= "" and #v <= 100 then
    return v
  end
  return nil
end

-- A hello's `cid` (the client's lasting id: random, one per Zenith user folder), or nil. It alone says whose a
-- character is, so one short enough to guess isn't taken.
local function client_id(v)
  if type(v) == "string" and #v >= 32 and #v <= 64 and not v:find("[^%w]") then
    return v
  end
  return nil
end

-- The ids that have played the first client's character, in the order they came (`s.cids`): the first is whose it
-- is, a later one only plays it while those before it are away. nil when `cid` never did.
local MAX_CIDS = 16
local function cid_rank(s, cid)
  for i, id in ipairs(cid and s.cids or {}) do
    if id == cid then
      return i
    end
  end
  return nil
end

-- `cid` plays the first client's character now: those who came after it have no part in it any more. In single-player
-- too: the world may be hosted later. `s.cid_pn` is the name (`pn`) of the one it belongs to; a save from before the
-- ids may hold only that, and then nobody else's id is written down as the owner's.
local function note_cid(s, cid, pn)
  if s.extra or not cid or (not s.cids and s.cid_pn and pn ~= s.cid_pn) then
    return
  end
  s.cids = s.cids or {}
  local keep = cid_rank(s, cid) or math.min(#s.cids, MAX_CIDS - 1)
  for i = #s.cids, keep + 1, -1 do
    s.cids[i] = nil
  end
  if s.cids[keep] ~= cid then
    s.cids[keep + 1] = cid
  end
  if s.cids[1] == cid then
    s.cid_pn = pn or s.cid_pn
  end
end

-- A save from before the ids doesn't say which id its first character belongs to, and whoever said hello first got it.
-- The one whose name (`pn`) is the save's player's, or its last first client's, is the owner, also after somebody else
-- came first. Once only (`s.cid_sure`): from then on the id alone says it.
local function named_first(s, cid, pn)
  if cid and pn and not s.cid_sure and (pn == puppet.owner_name() or (not s.cids and pn == s.cid_pn)) then
    if cid_rank(s, cid) ~= 1 then
      s.cids = { cid }
    end
    s.cid_pn, s.cid_sure = pn, true
  end
end

function handlers.hello(msg, port)
  local s = storage.f3d
  local sid = tostring(msg.sid or "")
  if not s.client or s.client.sid ~= sid or s.client.port ~= port then
    heard_since_load = true
    local was = s.client
    local came_by_relay = came_over == port
      or (was ~= nil and was.rl == true and was.port == port and was.pm == console.from_player)
    s.bp_up = nil  -- the last client's half string: 0.3.3 and older count their ids from 1, so the next one's may be the same
    if s.client then
      link.client_changed(s.client.port, false)  -- another Zenith takes its place
    end
    s.client = { sid = sid, cid = client_id(msg.cid), port = port, last_seen = game.tick, z = msg.z == 1, dc = msg.dc == 1, b = msg.b == 1,
      bl = msg.bl == 1, bs = msg.bs == 1, bg = msg.bl == 1 and msg.bg == 1, br = msg.bl == 1 and msg.br == 1,
      ie = msg.ie == 1 or msg.ie == 2, ih_too = msg.ie == 2, ho = msg.ho == 1, rb = msg.rb == 1, rci = msg.rci == 1, v = tonumber(msg.v) or 0, mg = msg.mg ~= 0,
      dq = msg.dq == 1, lv = msg.lv == 1, dd = decorative_distance(msg.dd), pn = player_name(msg.pn), chr = chart_chunks(msg.chr),
      bin = binary_version(msg.bin), lod = msg.lod == 1 or msg.lod == true, fc = msg.fc == 1, lg = msg.lg == 1, sxp = msg.sxp == 1, ss = msg.ss == 1, sf = msg.sf == 1,
      gs = msg.gs == 1, gr = msg.gr == 1, vl = msg.vl == 1, sp = msg.sp == 1, spm = msg.spm == 1, spl = msg.spl == 1,
      wlp = msg.wlp == 1, hp = msg.hp == 1, sq = msg.sq == 1, cr = msg.cr == 1, ef = msg.ef == 1, gh = msg.gh == 1, pb = msg.pb == 1, sk = msg.sk == 1, skn = msg.skn == 1,
      smk = msg.smk == 1,
      dr = msg.dr == 1,
      cx = msg.cx == 1,
      spks = msg.spks == 1,
      calerts = msg.calerts == 1,
      tv = msg.tv == 1,
      ha = msg.ha == 1,
      mst = msg.mst == 1,
      mt = msg.mt == 1,
      fzc = msg.fzc == 1,
      -- (chat_lines.lua) The player whose machine it came in on, and whether it came through the relay: that never ends
      -- for a port, whatever session it says next.
      pm = console.from_player, rl = msg.rl == 1 or came_by_relay }
    if not rate.held() then
      s.rate = nil -- a new client starts at full rate; it sends `rate` if it wants another
    end
    s.bud = nil -- and with the default work budget, not one the last client set
    s.client.clp = msg.clp == 1
    if not s.extra and game.is_multiplayer() then
      change_hands(s)
    end
    note_cid(s, s.client.cid, s.client.pn)
    if storage.f3d_asked then
      storage.f3d_asked[sid] = nil  -- (it has its place: asked_at)
    end
    -- Its Factorio's player, already in the game, takes over the client's character (L13).
    puppet.claim_named()
    M.handshake()
    -- A Zenith older than this bridge (0.3.3 says `sxp` but no `clp`) can't say so itself: once per player.
    if msg.sxp == 1 and msg.clp ~= 1 and perf.on("old_client_note") then
      local player = console.from_player > 0 and game.get_player(console.from_player)
        or s.client.pn and game.get_player(s.client.pn) or nil
      local who = player and player.name or s.client.pn or s.client.cid or ""
      storage.f3d_old_told = storage.f3d_old_told or {}
      if not storage.f3d_old_told[who] then
        storage.f3d_old_told[who] = true
        if player then
          player.print({ "f3d-launch.old-client" })
        end
        s.client.tell_old = true  -- in the Zenith too, at the handshake's end: that is where its person looks
      end
    end
    link.client_changed(port, true)
    return
  end
  s.client.last_seen = game.tick
  heard_since_load = true
  s.client.rl = s.client.rl or msg.rl == 1
  s.client.v = tonumber(msg.v) or 0
  s.client.z = msg.z == 1
  s.client.b = msg.b == 1
  s.client.bl = msg.bl == 1
  -- A client that simulates belts itself (belt_sim.lua) gets `bs` instead of `bi`.
  s.client.bs = msg.bs == 1
  -- A client that plays the inserters' swings from events (inserters.lua) gets `ie` instead of `ih`
  -- (`ie` 1), or as well as `ih` (2: the item from the events, the pose from the samples).
  s.client.ie = msg.ie == 1 or msg.ie == 2
  s.client.ih_too = msg.ie == 2
  -- And with `ho` 1 (inserters.lua placed records) the items a hand put on a belt, by id, for the
  -- client's belt simulation to put on as the hand lets go.
  s.client.ho = msg.ho == 1
  -- And with `lg` 1 the lane groups with the lanes' meta (belt_sim_group.lua, `/f3d-bs grp`).
  s.client.lg = msg.lg == 1
  -- And with `ss` 1 the sources' schedule and its checks (belt_sim_sched.lua, `/f3d-bs sched` + `sched_send`).
  s.client.ss = msg.ss == 1
  -- And with `gs` 1 the lane groups' summaries (belt_sim_group_sum.lua, `/f3d-bs grp_sum`; needs `lg` and `grp`).
  s.client.gs = msg.gs == 1
  -- And with `gr` 1 whole groups read on one tick when it asks (`gre`; belt_sim_group_read.lua, `/f3d-bs grp_read`).
  s.client.gr = msg.gr == 1
  -- And with `vl` 1 it verifies its grouped lanes' reads (--belt-verify-lane): `/f3d-bs grp_nopc`, `grp_norun` may
  -- leave reads out inside its settled groups (belt_sim_group_read.lua quiet_unit).
  s.client.vl = msg.vl == 1
  -- (sched_noread) With them and `/f3d-bs sched_noread` the drop lanes / chains' belts / loaders' lanes on schedule
  -- go unread at their puts (belt_sim_sched.lua).
  -- And with `sp` / `spm` / `spl` 1 it predicts the drills' (and productivity bars') puts / the machine chains' puts and
  -- takes / the loaders' puts and takes itself, from ss / sv: only for such a client may the schedule take those
  -- sources off the polls and the belt watch (belt_sim_sched.lua retires, `/f3d-bs sched_plain_reads`); for any other
  -- it only looks on, its reads as with the schedule off.
  s.client.sp = msg.sp == 1
  s.client.spm = msg.spm == 1
  s.client.spl = msg.spl == 1
  -- And with `wlp` 1 its square's new lanes loaded first while it walks (belt_sim.lua, `/f3d-bs walk_load_prio`; a
  -- client without it is served as with the option off).
  s.client.wlp = msg.wlp == 1
  -- And with `hp` 1 it goes by inserters' hands (`hsw`; belt_sim_hand.lua, `/f3d-bs hand_puts`).
  s.client.hp = msg.hp == 1
  -- And with `sq` 1 it carries settled splitter sides on by the rule (`belt_sim_splitq.lua`, `/f3d-bs split_quiet`).
  s.client.sq = msg.sq == 1
  -- And with `cr` 1 it uses certainty-scored exact verification reads (`belt_sim_cert.lua`, `/f3d-bs cert_reads`).
  s.client.cr = msg.cr == 1
  -- And with `ef` 1 the runs of the lanes leading out of its square (`ef`; belt_sim_edge.lua, `/f3d-bs edge_flow`).
  s.client.ef = msg.ef == 1
  -- And with `gh` 1 compressed homogeneous full belt runs (`bs.gh`; belt_sim_group_sum.lua, `/f3d-bs hrun_compress`).
  s.client.gh = msg.gh == 1
  -- And with `pb` 1 the belts near its camera read whole all the time (`pb`; belt_playback.lua, `/f3d-bs playback`).
  s.client.pb = msg.pb == 1
  -- And with `tv` 1 each tree's own look (tree_looks.lua): `tv` in its record.
  s.client.tv = msg.tv == 1
  -- And with `sk` 1 what sticks to creatures: flames, slowdown, acid (stickers.lua, `/f3d-perf stickers`).
  -- (`skn` 1: their names as numbers in a list.)
  s.client.sk = msg.sk == 1
  s.client.skn = msg.skn == 1
  -- And with `ha` 1 an undo entry told again for its count alone (`hist` `again`; history.lua).
  s.client.ha = msg.ha == 1
  -- And with `smk` 1 the prototypes' smoke (smoke_data.lua); a client kept in a save from before it gets the list now.
  if msg.smk == 1 and not s.client.smk then
    s.client.smk = true
    if not M.handshaking() then
      smoke_data.send(registry)
    end
  end
  -- And with `dr` 1 mods' drawings in the world (drawings.lua, `/f3d-perf drawings`).
  s.client.dr = msg.dr == 1
  -- And with `spks` 1 what the programmable speakers play and their alerts (`spks`, `al` custom; speakers.lua).
  s.client.spks = msg.spks == 1
  -- And with `calerts` 1 mods' custom alerts in `al` (mod_alerts.lua, `/f3d-perf custom_alerts`).
  s.client.calerts = msg.calerts == 1
  -- And with `mst` 1 what each machine near is doing and how fast (machine_state.lua, `/f3d-perf machine_state`).
  s.client.mst = msg.mst == 1
  s.client.mt = msg.mt == 1
  -- And with `fzc` 1 frozen machines cell by cell (frozen_cells.lua: `fz` with cx, cy).
  s.client.fzc = msg.fzc == 1
  -- Worker robot flight simulation (robots.lua `rb`) and carried-item streaming (`rci`).
  s.client.rb = msg.rb == 1
  s.client.rci = msg.rci == 1
  -- Belt groups (belt_items.lua) build on kept lanes: a client says both.
  s.client.bg = msg.bl == 1 and msg.bg == 1
  -- Straight runs (belt_items.lua): plain lanes moved by the client, also on kept lanes.
  s.client.br = msg.bl == 1 and msg.br == 1
  -- Mods' windows (mod_gui.lua): off only for a client that says so; one that doesn't say gets them.
  s.client.mg = msg.mg ~= 0
  -- Datagram numbering (transport.lua `dg`): a client that says so counts the datagrams it loses.
  s.client.dq = msg.dq == 1
  -- Chunks it keeps after they leave its square (world.lua `kept`): told the counts its copy matches.
  s.client.lv = msg.lv == 1
  s.client.lod = msg.lod == 1 or msg.lod == true
  s.client.fc = msg.fc == 1
  -- (sx_packed, belt_sim.lua) A client that reads packed splitter rows in `bs.sx` (out0 -1) says `sxp`.
  s.client.sxp = msg.sxp == 1
  -- (belt_sim_read.lua) A client that predicts splitter filters with a quality rule says `sf`.
  s.client.sf = msg.sf == 1
  -- And with `clp` 1 it joins a copy that comes in parts (`clip`; ui_actions.lua send_clip_texts).
  s.client.clp = msg.clp == 1
  -- Binary frames (transport.lua): every hello says it again, so the map setting turned off takes
  -- effect at the next one (the client reads both kinds of datagram whatever the welcome said).
  local bin = binary_version(msg.bin)
  -- (Lower now, with reliable messages waiting in binary it no longer reads, chunk snapshots and `st`: the
  -- stream starts over, below, rather than leave a gap in `r`.)
  local restart = (bin or 0) < (s.client.bin or 0) and transport.binary_waiting(bin)
  s.client.bin = bin
  -- The account its PC's Factorio plays under (puppet.lua claim, L13): one said for the first time
  -- (its first hellos may come before the client read it), or another, is looked for in the game.
  local pn = player_name(msg.pn)
  if pn ~= s.client.pn then
    s.client.pn = pn
    note_cid(s, s.client.cid, pn)
    puppet.claim_named()
    name_tag.update(s)
    intro.named(s)
  end
  s.client.chr = chart_chunks(msg.chr)
  s.client.cx = msg.cx == 1
  -- How far it draws decoratives (world.lua dec_distance): further now, the chunks held come.
  local dd = decorative_distance(msg.dd)
  local grew = dd ~= s.client.dd and (dd == nil or (s.client.dd ~= nil and dd > s.client.dd))
  s.client.dd = dd
  if grew then
    world.dec_in_range()
  end
  -- Decoratives turned on in the client's settings: send the dictionary and resend the chunks.
  if msg.dc == 1 and not s.client.dc then
    s.client.dc = true
    send_records("dprotos", registry.decorative_records())
    world.resend_all()
  elseif msg.dc ~= 1 then
    s.client.dc = false
  end
  -- The client never got the welcome (lost packet): start over, at most every 2 seconds.
  if restart or (msg.w == 0 and game.tick - s.handshake_tick > 120) then
    M.handshake()
  end
end

function handlers.bye()
  drop_client()
end

-- (relay_mux) The relay says the one UDP port it reads every client's datagrams from (server/relay.py, once a second
-- per client): `p`, 1-65535. Only a connected client's port gets here (dispatch). The port isn't stored: transport.lua
-- keeps it module-local, deciding only which socket the bytes leave by. That the client came through the relay is
-- (`rl`, as in the hello: an older relay says it by `mux` alone).
function handlers.mux(msg, port)
  storage.f3d.client.rl = true
  local p = msg.p
  if type(p) == "number" and p >= 1 and p <= 65535 and p % 1 == 0 then
    transport.set_mux(port, p)
  end
end

-- A square (`o`, `r`, `w`, what the client sends) or a list (`c`, small ones: tests, older clients).
function handlers.sub(msg)
  if msg.w ~= nil then
    world.subscribe_square(msg.o, msg.r, msg.w, msg.h, msg.f)
  elseif type(msg.c) == "table" then
    world.subscribe(msg.c, msg.h)
  end
end

-- `pa`, optional (Q28): [x, y, r], the second small view a client draws (the locomotive window's camera):
-- its middle (fixed, on the map) and half side in tiles (8..64). Movers there are sent too (movers.lua,
-- /f3d-perf pip_movers); its chunks come in the client's own `sub`. Anything else is no area.
M.PIP_MAX = 64
function M.pip_area(pa)
  if type(pa) ~= "table" then
    return nil
  end
  local x, y, r = world.fixed_in(pa[1]), world.fixed_in(pa[2]), tonumber(pa[3])
  if not (x and y and r and r == r) then
    return nil
  end
  return { x = x / 256, y = y / 256, r = math.max(8, math.min(math.floor(r), M.PIP_MAX)) }
end

function handlers.focus(msg)
  local s = storage.f3d
  -- On the map and finite: every tick's searches round the focus use them (world.fixed_in).
  local x, y, r = world.fixed_in(msg.x), world.fixed_in(msg.y), tonumber(msg.r)
  local vr = tonumber(msg.vr)
  if x and y then
    local max_r = settings.global["f3d-max-focus-radius"].value
    -- ir, optional: the live inserter radius the client's view wants (whole tiles, 0..128; 0 = the
    -- detail radius alone; inserters.live_radius). Anything else, or none, is no `ir` (64-tile floor).
    local ir = msg.ir
    if not (type(ir) == "number" and ir == math.floor(ir) and ir >= 0 and ir <= 128) then
      ir = nil
    end
    s.focus = {
      x = x / 256,
      y = y / 256,
      r = math.max(8, math.min(r or 32, max_r)),
      vr = vr and math.max(12, math.min(math.floor(vr + 0.5), 96)) or nil,
      ir = ir,
      pa = M.pip_area(msg.pa),
    }
  end
  -- rv = 1: the 3D remote view, which shows moving things only where radars see (map.view_filter).
  s.remote_view = tonumber(msg.rv) == 1 or nil
end

-- The client saw a gap in the reliable sequence. full = 1 restarts everything (it is missing
-- prototypes or the server went back in time); otherwise its chunks are sent again: the ones
-- listed in `c`, or all of them. A list is cheap and already-queued chunks aren't queued twice,
-- so it skips the cooldown; that lets a lossy link converge chunk by chunk.
function handlers.resync(msg)
  local s = storage.f3d
  if msg.full ~= 1 and type(msg.c) == "table" then
    if msg.full == 0 then
      machine_state.say_again(s) -- (reliable messages were lost; without `full` only a kept chunk is out of date)
    end
    world.resend(msg.c)
    alerts.again()
    smoke_data.again()
    return
  end
  if game.tick - s.resync_tick < RESYNC_COOLDOWN then
    return
  end
  s.resync_tick = game.tick
  if msg.full == 1 then
    M.handshake(true)
  else
    world.resend_all()
    belt_items.far_reset()
    movers.reset()
    robots.reset()
    alerts.again()
    smoke_data.again()
  end
end

-- Selective NACK for missed reliable sequence numbers `r` (retransmits from transport's ring
-- buffer when `nack_ring` is on; when off, falls back to `world.resend(msg.c)` so aged-out or
-- cold misses when `nack_ring` is on rely on the client's timeout `resync` instead of gating
-- storage writes on the module-local ring).
function handlers.nack(msg)
  if type(msg.r) ~= "table" then
    return
  end
  if perf.on("nack_ring") then
    transport.retransmit(msg.r)
    return
  end
  if type(msg.c) == "table" then
    machine_state.say_again(storage.f3d)
    world.resend(msg.c)
  end
end

handlers.walk = puppet.walk
handlers.mine = puppet.mine
handlers.mine_stop = puppet.mine_stop
handlers.pickup = puppet.pickup
handlers.pickup_stop = puppet.pickup_stop
handlers.repair = repair.cmd
handlers.build = function(cmd)
  local bm = tonumber(cmd.bm)
  if not perf.on("forced_ghost") then
    if cmd.sf == 1 then
      return planners.superforced(cmd)
    end
    return building.build(cmd)
  end
  if (cmd.sf == 1 or bm == 2) and cmd.ghost ~= 1 then
    return planners.superforced(cmd)
  end
  return building.build(cmd)
end
handlers.blueprint = planners.blueprint
handlers.decon = planners.decon
handlers.upgrade = planners.upgrade
handlers.rotate = planners.rotate
handlers.bp_get = planners.get
handlers.bp_set = planners.set
handlers.bp_page = planners.page
handlers.bp_lib = planners.library
handlers.bp_rec = planners.record
handlers.bp_del = planners.delete
handlers.undo = history.undo
handlers.redo = history.redo
handlers.craft = puppet.craft
handlers.shoot = combat.shoot
handlers.gun = combat.gun
handlers.enter = driving.enter
handlers.drive = driving.drive
handlers.couple = driving.couple
handlers.open = screens.open
handlers.close = screens.close
handlers.set_recipe = screens.set_recipe
handlers.take = screens.take
handlers.put = screens.put
handlers.set_cb = screens.set_combinator
handlers.set_schedule = screens.set_schedule
handlers.train_go = screens.train_go
handlers.train_mode = screens.train_mode
handlers.set_stop = screens.set_stop
handlers.set_interrupts = screens.set_interrupts
handlers.rename_interrupt = screens.rename_interrupt
handlers.train_temp = screens.train_temp
handlers.train_add_stop = screens.train_add_stop
handlers.train_station = screens.train_station
-- (a pathfinder search for every stop: queued, once when "Add station" opens)
requests.add("train_access", screens.train_access, 200)
handlers.train_access = requests.handler("train_access")
requests.add("trains_list", trains.list, 100)
handlers.trains_list = requests.handler("trains_list")
handlers.train_mode_id = trains.set_mode_by_id
requests.add("stations_list", trains.stations, 100)
handlers.stations_list = requests.handler("stations_list")
requests.add("train_path", trains.path, 100)
handlers.train_path = requests.handler("train_path")
handlers.set_requests = screens.set_requests
handlers.set_storage_filter = screens.set_storage_filter
handlers.set_chest_logistics = screens.set_chest_logistics
handlers.set_char_requests = logistics.set_char_requests
handlers.land = planets.land
handlers.move = inventory.move
handlers.xfer = inventory.xfer
handlers.sort = inventory.sort
handlers.inv_filter = function(cmd)
  if cmd.u then
    return screens.set_open_filter(cmd)
  end
  return inventory.set_filter(cmd)
end
handlers.filter_copy = inventory.copy_filter
handlers.filter_paste = inventory.paste_filter
handlers.qb_set = inventory.qb_set
handlers.qb_sel = inventory.qb_sel
handlers.qb_page = inventory.qb_page
handlers.cancel_craft = crafting.cancel_craft
handlers.research = research.research
handlers.research_cancel = research.research_cancel
handlers.research_move = research.research_move
handlers.map = map.request
handlers.tag_add = map.add_tag
handlers.tag_del = map.remove_tag
handlers.tag_move = map.move_tag
handlers.msearch = map_search.ask
handlers.unghost = map.unghost
handlers.pick = map.pick
handlers.mtr = map.trains
handlers.mrp = map.roboports
handlers.lpad = map.landing_pad
handlers.lod_sub = lod.handle
handlers.bfar = belt_items.set_far
handlers.bfr = belt_items.far_request
handlers.bre = belt_items.resend
handlers.gre = belt_items.group_read
handlers.rate = rate.set
handlers.budget = budget.set
handlers.ups = gov.report  -- the client's UPS report (gov.lua); it is not input (mp.lua NOT_INPUT)

-- The bridge governor's `gv` rides in the budget report (`wb`); budget.lua cannot require gov.lua (a cycle).
budget.wb_extra = function()
  return { gv = gov.gv(), cr = belt_items.cert_wb() }
end
handlers.photo = photo.set

-- Whether the character's force may look at (and plan on) a surface: a planet, or one of its own platforms.
local function may_view(c, surface)
  local okp, platform = pcall(function() return surface.platform end)
  local okq, planet = pcall(function() return surface.planet end)
  return (okp and platform ~= nil and platform.valid and platform.force == c.force) or (okq and planet ~= nil)
end

-- {si, x, y}: the remote view looks at another surface (a planet or one of the force's
-- platforms), so the world streamed is that surface's, round (x, y); si 0 (or the character's)
-- goes back. The tick sees the change and sends `surface` with `view` set.
function handlers.view(cmd)
  local s = storage.f3d
  local c = puppet.get()
  local si = math.floor(tonumber(cmd.si) or 0)
  local surface = si > 0 and game.get_surface(si) or nil
  if surface and c and surface ~= c.surface and may_view(c, surface) then
    s.view_si, s.view_from = si, c.surface.index
    s.view_at = { x = (world.fixed_in(cmd.x) or 0) / 256, y = (world.fixed_in(cmd.y) or 0) / 256 }
  else
    s.view_si, s.view_at, s.view_from = nil, nil, nil
  end
end

-- While the remote view shows another surface, what Factorio's remote view allows goes to that
-- surface (puppet.surface): ghosts, planners, rotating, settings, copy and paste, undo. Building
-- there only ever places ghosts. What needs the character's hands waits (opening buildings there
-- works: screens.lua takes the surface).
local VIEW_BLOCKED = {}
for _, t in ipairs({ "mine", "pickup", "shoot", "drop", "fast", "wire", "wire_clear", "throw" }) do
  VIEW_BLOCKED[t] = true
end
local REMOTE_OK = {}
for _, t in ipairs({ "build", "blueprint", "decon", "upgrade", "rotate", "undo", "redo", "paste_settings",
                     "flip", "copy", "paste", "clip_cycle", "tile", "tile_mine", "rails", "unghost", "modreq", "rblk" }) do
  REMOTE_OK[t] = true
end
local GHOST_ONLY = { build = true, tile = true, rails = true }
-- Those with a surface of their own (`si`): planning on the 2D map, which shows any surface while the world streamed
-- stays the character's (the welcome's `psi` says this bridge takes it). As from the remote view: ghosts, no reach.
local MAP_OK = {}
for _, t in ipairs({ "build", "blueprint", "decon", "upgrade", "copy", "paste", "tile", "rails" }) do
  MAP_OK[t] = true
end
-- Also refused while riding a rocket or pod, or sitting in a hub (dispatch).
local RIDE_BLOCKED = {}
for _, t in ipairs({ "walk", "enter", "ride", "plat_board" }) do
  RIDE_BLOCKED[t] = true
end
handlers.plat_pause = platforms.pause
handlers.plat_del = platform_edit.delete
handlers.plat_name = platform_edit.rename
handlers.plat_board = platforms.board_command
handlers.set_inserter = screens.set_inserter
handlers.set_splitter = screens.set_splitter
handlers.set_loader = screens.set_loader
handlers.set_editor_entity = screens.set_editor_entity
handlers.set_switch = screens.set_switch
handlers.set_panel = screens.set_panel
handlers.set_bar = screens.set_bar
handlers.set_cc = screens.set_circuit
handlers.set_color = screens.set_color
handlers.set_lamp = screens.set_lamp
handlers.set_desc = screens.set_desc
handlers.set_speaker = screens.set_speaker
handlers.set_pump = screens.set_pump
handlers.set_targets = screens.set_targets
handlers.set_vehicle = screens.set_vehicle
handlers.set_artillery = screens.set_artillery
handlers.flush = screens.flush
handlers.set_train_group = screens.set_train_group
handlers.spider_go = spiders.go
handlers.spider_q = spiders.query
handlers.pin_q = pins.query
handlers.wire = wiring.wire
handlers.wire_clear = wiring.clear
handlers.drop = ui_actions.drop
handlers.fast = ui_actions.fast
handlers.paste_settings = planners.paste_settings
handlers.flip = ui_actions.flip
handlers.toggle_entity = ui_actions.toggle_entity
handlers.copy = ui_actions.copy
handlers.paste = ui_actions.paste
handlers.clip_cycle = ui_actions.clip_cycle
handlers.clip_get = ui_actions.clip_get
handlers.alt = ui_actions.alt
handlers.altc = alt_mode.contents_cmd
handlers.chat = chat_lines.say
requests.add("stats", ui_actions.stats, 300)
handlers.stats = requests.handler("stats")
handlers.eq_put = equipment.put
handlers.eq_take = equipment.take
handlers.eq_move = equipment.move
handlers.eq_toggle = equipment.toggle
handlers.respawn = puppet.respawn
handlers.tile = tiles.place
handlers.tile_mine = tiles.mine
handlers.throw = capsules.throw
handlers.rails = rail_planner.build
handlers.rblk = rail_blocks.query
space.add_handlers(handlers, screens)
-- set_section with u = 0 is the character's own sections; any other u is the open entity's.
local entity_section = handlers.set_section
handlers.set_section = function(cmd)
  if tonumber(cmd.u) == 0 then
    return logistics.set_char_section(cmd)
  end
  return entity_section(cmd)
end
handlers.set_char_color = logistics.set_char_color
handlers.lg_info = logistics.lg_info
handlers.gfx = gfx.ask
-- An add-on's message for its own Factorio mod (link.lua): raised as an event after the packet.
handlers.ext = link.receive
link.attach(M)
chat_lines.attach(M)
requests.add("pedia_index", pedia.index, 300)
handlers.pedia_index = requests.handler("pedia_index")
requests.add("pedia", pedia.page, 150)
-- (`live`, asked every two seconds while a planet's page is open: two reads, not a page's price, and no player's input, mp.lua.)
requests.add("pedia_live", pedia.live, 1)
do
  local page, live = requests.handler("pedia"), requests.handler("pedia_live")
  handlers.pedia = function(msg)
    return (msg.live == 1 and live or page)(msg)
  end
end
requests.add("pedia_locked", pedia.locked, 200)
handlers.pedia_locked = requests.handler("pedia_locked")
requests.add("sig_index", pedia.signals, 300)
handlers.sig_index = requests.handler("sig_index")
requests.add("lnets", logistics.networks, 300)
handlers.lnets = requests.handler("lnets")
requests.add("lnet", logistics.network, 150)
handlers.lnet = requests.handler("lnet")
handlers.set_lnet_name = logistics.set_network_name
requests.add("lnet_find", logistics.find_in_network, 150)
handlers.lnet_find = requests.handler("lnet_find")
requests.add("bonuses", force_info.bonuses, 300)
handlers.bonuses = requests.handler("bonuses")
handlers.alov = function() alerts.overview() end
requests.add("perms", force_info.permissions, 100)
handlers.perms = requests.handler("perms")
handlers.wfacts = world_facts.ask
handlers.cmd = console.run
handlers.mpress = mod_gui.press
handlers.mset = mod_gui.set
handlers.modreq = modules.request
requests.add("hinfo", modules.hover, 15, { max_same = 8, front = true, urgent = true })
handlers.hinfo = requests.handler("hinfo")
-- L6: the resource patch under the mouse on the map (a patch's tiles are read at once: priced as a big job).
requests.add("rpatch", resource_patch.answer, 400)
handlers.rpatch = requests.handler("rpatch")

-- J22, J28: items the character put into or took out of a building (a screen's slots, Ctrl+click, Z): the
-- turrets' ammo and burners' fuel in its reach are looked at again in a tick or two (alerts.lua), so their
-- warnings come and go then, not at the next read.
for _, t in ipairs({ "take", "put", "move", "xfer", "fast", "drop" }) do
  local handle = handlers[t]
  handlers[t] = function(cmd, port)
    handle(cmd, port)
    alerts.items_moved()
  end
end

-- (Bridge test 99_permissions: each has a rule in permissions.lua.)
function M.handler_names()
  local names = {}
  for name in pairs(handlers) do
    names[#names + 1] = name
  end
  table.sort(names)
  return names
end

-- The held buttons' commands only set a timer the tick works by, and a remote view lasts until the next `view`: one no
-- longer allowed ends it.
permissions.ends = {
  walk = function() puppet.walk({ d = -1 }) end,
  mine = puppet.mine_stop,
  pickup = function() storage.f3d.pickup = nil end,
  shoot = function() combat.shoot({ m = -1 }) end,
  repair = function() repair.cmd({}) end,
  drive = function(msg)
    driving.drive({ rd = 0 })
    driving.drive({ a = 0, s = 0 })
    if msg.rd ~= nil then
      transport.send_now({ t = "rd", u = 0 })  -- (also when none had started: the client shows it already)
    end
  end,
  view = function()
    local s = storage.f3d
    s.view_si, s.view_at, s.view_from = nil, nil, nil
  end,
  open = function()
    local sc = storage.f3d.screen
    if sc then
      transport.send_now({ t = "gui", u = sc.unit, closed = true })
      screens.close()
    end
  end,
}

local function dispatch(handler, msg, port)
  local s = storage.f3d
  if msg.t ~= "hello" and not (s.client and s.client.port == port) then
    return
  end
  if msg.t ~= "mux" then
    mp.input(msg)  -- (mp_idle) a player's input brings an idle client back to its speed (the relay's `mux` is not)
  end
  -- (Before the remote view and the hub: what is done from there is asked about too.)
  local no = permissions.refused(msg, console.from_player)
  if no then
    return permissions.denied(msg, no)
  end
  local afar = msg.t == "throw" and capsules.afar(msg)
  if s.view_si and VIEW_BLOCKED[msg.t] and not afar then
    transport.send_now({ t = "msg", text = "Not from another surface: that works where the character is", s = "cannot_build", rf = 1 })
    return
  end
  if MAP_OK[msg.t] and msg.si ~= nil then
    local me = puppet.get()
    local si = math.floor(world.fixed_in(msg.si) or 0)
    local surface = me and si > 0 and game.get_surface(si)
    if not surface or (surface ~= me.surface and not may_view(me, surface)) then
      transport.send_now({ t = "msg", text = "You can't build on that surface", s = "cannot_build", rf = 1 })
      return
    end
    s.act_si = surface.index
  elseif s.view_si and REMOTE_OK[msg.t] then
    s.act_si = s.view_si
  end
  if s.act_si and GHOST_ONLY[msg.t] then
    msg.ghost = 1
  end
  -- Riding a rocket or cargo pod nothing acts on the world; inside a platform's hub the platform
  -- is worked as from the remote view, as a player in a hub does: ghosts, not hands.
  local c = (RIDE_BLOCKED[msg.t] or VIEW_BLOCKED[msg.t] or REMOTE_OK[msg.t]) and puppet.get()
  if c then
    local pod, hub = puppet.pod(c), puppet.hub(c)
    if pod or (hub and not afar and (RIDE_BLOCKED[msg.t] or VIEW_BLOCKED[msg.t])) then
      s.act_si = nil
      if msg.t ~= "walk" then
        transport.send_now({ t = "msg", text = pod and "Not while flying" or "Not from inside the hub", s = "cannot_build", rf = 1 })
      end
      return
    end
    if hub and GHOST_ONLY[msg.t] then
      msg.ghost = 1
    end
  end
  -- What the character crafted is counted before a command moves items or changes the queue, and looked at afresh
  -- after it (crafting.lua). `walk` does neither, and comes every frame.
  local bag = msg.t ~= "walk"
  if bag then
    barrier.call("crafts", crafting.settle)
  end
  puppet.acts_at(msg.dk)
  local ok, err = pcall(handler, msg, port)
  puppet.acts_at(nil)
  s.act_si = nil
  if bag then
    barrier.call("crafts", crafting.look)
  end
  if not ok then
    log("[factorio-3d-bridge] error handling '" .. msg.t .. "': " .. tostring(err))
    transport.send_now({ t = "msg", text = "Bridge error: " .. tostring(err) })
  end
end

-- At most this many characters wait for clients that say no lasting id (hello `cid`). Those make a new
-- session id each time they start, so a restarted one never takes its old character back; and a
-- hello and a bye from a new id each time made a character (with the starter kit) and a storage entry
-- per pair, forever. Past the cap a new client takes over the character that has waited longest.
local MAX_PARKED = 16
-- And for clients with one, apart from those, so that nobody gets a character that waits for its owner: only past
-- this many (ids made up one after the other) does the one that waited longest go to a new client.
local MAX_PARKED_CID = 64

-- What waits: keys of f3d_parked and f3d_parked_rest whose character stands or that have something beside one. (In the
-- order pairs gives them, the same on every peer; whoever picks one picks by its tick and key.)
local function waiting()
  local keys, seen = {}, {}
  for key, c in pairs(storage.f3d_parked or {}) do
    if c.valid then
      keys[#keys + 1], seen[key] = key, true
    end
  end
  for key in pairs(storage.f3d_parked_rest or {}) do
    if not seen[key] then
      keys[#keys + 1] = key
    end
  end
  return keys
end

-- The character waiting longest among those with a lasting id (`owned`) or those without, once `cap` of them wait.
local function oldest_parked(owned, cap)
  local at, cids = storage.f3d_parked_at, storage.f3d_parked_cid
  local best, best_tick
  local n = 0
  for _, sid in ipairs(waiting()) do
    if (cids[sid] ~= nil) == owned then
      n = n + 1
      local t = at[sid] or 0
      if not best or t < best_tick or (t == best_tick and sid < best) then
        best, best_tick = sid, t
      end
    end
  end
  return n >= cap and best or nil
end

-- Which waiting character is this client's: its own session's, else the last one its lasting id left (two Zeniths
-- with one user folder leave two), else the last one left without an id by a client of the same name (`pn`: from
-- before the ids; it waits under the id from then on). nil when none is. One that waits for another id is never given.
local function own_parked(sid, cid, pn)
  local parked, at, cids = storage.f3d_parked or {}, storage.f3d_parked_at or {}, storage.f3d_parked_cid or {}
  local rests = storage.f3d_parked_rest or {}
  if (parked[sid] and parked[sid].valid or rests[sid]) and (cids[sid] == nil or cids[sid] == cid) then
    return sid
  end
  if not cid then
    return nil
  end
  local pns = storage.f3d_parked_pn or {}
  local best, best_tick, best_own
  for _, key in ipairs(waiting()) do
    local own = cids[key] == cid
    if own or (pn and not cids[key] and pns[key] == pn) then
      local t = at[key] or 0
      if not best or (own and not best_own) or (own == best_own and (t > best_tick or (t == best_tick and key < best))) then
        best, best_tick, best_own = key, t, own
      end
    end
  end
  return best
end

-- The state of the client with this lasting id, or nil; with `sid`, only that very session (its link made again from
-- another port), also one that says no id.
local function client_of(s, cid, sid)
  local function is(state)
    local c = state.client
    return c and c.cid == cid and (not sid or c.sid == sid)
  end
  if not cid and (sid or "") == "" then
    return nil
  elseif is(s) then
    return s
  end
  for _, state in pairs(extras()) do
    if is(state) then
      return state
    end
  end
  return nil
end

-- A Zenith that quits without a goodbye (a crash, killed) and starts again comes back with a new
-- session id, often from another port (the old one not yet free, or another client on it), while
-- the bridge still holds the old one for its timeout: as a second client it got a new character
-- at the spawn instead of its own. A live Zenith says hello every second (from its main thread),
-- so a hello from a new port is taken as the restart of a client silent STALE ticks or more, which
-- it replaces, character and all. One heard within LIVE ticks is alive: the new port is another
-- Zenith beside it. Between the two the new hello waits (it comes again in a second) rather than
-- guess. Ticks at normal speed: hellos are a real second apart, so more ticks when the game runs
-- faster (the debug menu's speed, up to 16x). A live Zenith frozen past STALE while another joins
-- loses its place to it, and gets a character of its own when it answers again.
local LIVE = 90
local STALE = 240

-- The tick this session (a new one of a lasting id that a client here has) first asked for a place. A client heard
-- since is alive, and the new one another Zenith with the same user folder; one heard only before may be this very
-- player's last session, gone without a goodbye, or from before the save was loaded (its ticks go on from there).
local function asked_at(sid)
  local asked = storage.f3d_asked or {}
  storage.f3d_asked = asked
  for id, tick in pairs(asked) do
    if game.tick - tick > TIMEOUT then
      asked[id] = nil
    end
  end
  asked[sid] = asked[sid] or game.tick
  return asked[sid]
end

-- The client a hello from a new port takes the place of: the first client's state (`s`) if it is
-- gone, else the other client silent longest (lowest port first on a tie), nil if none. Second,
-- true when one is neither heard lately nor gone yet. Only clients of the same lasting id count (or, for a
-- hello without one, those without one): anybody else's silence is not this client's restart. One without an id may
-- also be the asker's, from before its Zenith had one: in the first place with `may_first`, beside it with `may_extra`.
-- Two without an id are told apart by their names (`pn`), when both say one. `named`: the asker is one of the save's own
-- players, whom the first place would play: anybody's client there may be only the one the save was made with, so it is
-- waited for, and replaced once it is gone.
local function gone_client(s, sid, cid, pn, may_first, may_extra, named)
  local per = math.max(1, game.speed)
  local live, stale = LIVE * per, STALE * per
  local unsure = false
  local function silent(state, may)
    local c = state.client
    if not c then
      return -1
    end
    local its = cid and c.cid == cid
      or not c.cid and (not cid or may) and not (pn and c.pn and c.pn ~= pn)
    if not its and not (named and state == s) then
      return -1
    end
    local seen = c.last_seen or 0
    local q = game.tick - seen
    if q < stale and (q > live or ((cid or named) and seen <= asked_at(sid))) then
      unsure = true
    end
    return q
  end
  if silent(s, may_first) >= stale then
    return s, false
  end
  local best, best_quiet, best_port
  for port, state in pairs(extras()) do
    local q = silent(state, may_extra)
    if q >= stale and (not best or q > best_quiet or (q == best_quiet and port < best_port)) then
      best, best_quiet, best_port = state, q, port
    end
  end
  if best then
    return best, false
  end
  return nil, unsure
end

-- A new client next to the first: a fresh state, with its old character if it was here before.
local function add_client(msg, port, cid)
  local state = { extra = true }
  storage.f3d_parked = storage.f3d_parked or {}
  storage.f3d_parked_at = storage.f3d_parked_at or {}
  storage.f3d_parked_cid = storage.f3d_parked_cid or {}
  storage.f3d_parked_pn = storage.f3d_parked_pn or {}
  storage.f3d_parked_rest = storage.f3d_parked_rest or {}
  local parked, at, cids, pns = storage.f3d_parked, storage.f3d_parked_at, storage.f3d_parked_cid, storage.f3d_parked_pn
  local rests = storage.f3d_parked_rest
  for sid, c in pairs(parked) do
    if not c.valid then
      parked[sid] = nil
      if not rests[sid] then
        at[sid], cids[sid], pns[sid] = nil, nil, nil
      end
    end
  end
  local own = own_parked(tostring(msg.sid or ""), cid, player_name(msg.pn))
  local key = own or oldest_parked(false, MAX_PARKED) or oldest_parked(true, MAX_PARKED_CID)
  local c, rest = nil, nil
  if key then
    c, rest = unpark(key)
    if not own then
      forget_rest(rest)  -- (somebody else's quickbar and blueprints: the character alone goes to a new client)
      rest = nil
    end
  end
  local base_lod_revs = storage.f3d and storage.f3d.lod_revs
  local copied_lod_revs
  if base_lod_revs then
    copied_lod_revs = {}
    for si, tbl in pairs(base_lod_revs) do
      local copy_t = {}
      for rk, rev in pairs(tbl) do
        copy_t[rk] = rev
      end
      copied_lod_revs[si] = copy_t
    end
  end
  extras()[port] = state
  for _, name in ipairs(rest and RESTS or {}) do
    state[name] = rest[name]
  end
  local has_made = false
  for _, name in ipairs(MADE) do
    has_made = has_made or state[name] ~= nil
  end
  for name, v in pairs(not has_made and take_made(storage.f3d, cid or tostring(msg.sid or "")) or {}) do
    state[name] = v  -- (undo and clipboard from when it had the first place)
  end
  M.serve(state, function()
    M.init_storage()
    if copied_lod_revs then
      storage.f3d.lod_revs = copied_lod_revs
    end
    if c and c.valid then
      state.puppet = c
    end
    dispatch(handlers.hello, msg, port)
    -- (Another force's far view starts from its own chart.)
    if perf.on("chart_gate") and teams.own_force(state) ~= teams.own_force(M.first_state()) then
      state.lod_revs = nil
    end
  end)
end

local TAKES_CLIENT = { hello = true, bye = true, mux = true }

-- The first client goes, somebody else plays the first character: it is told why, and its next hello, in a second, gets
-- it a character of its own.
local function drop_visitor(why)
  puppet.message((why or "The player whose character this is came back: you get one of your own")
    .. (table_size(extras()) >= MAX_EXTRA and ", as soon as somebody leaves: the server is full" or ""))
  drop_client()
end

-- Whether that client is the visitor in the first place (takeover.lua rule 6).
local function is_guest(s, sid, cid)
  local guest = s.guest
  return guest ~= nil and (guest.sid == sid or (cid ~= nil and guest.cid == cid))
end

-- One of the save's own players comes, and the first place is theirs: the visitor who had it (here or not) goes on beside
-- it, with the same character, quickbar, undo and clipboard at their next hello.
local function guest_out(s)
  local who, c = s.guest, s.client
  if c then
    who = is_guest(s, c.sid, c.cid) and c or who
    drop_visitor("One of this world's players came, and this place is theirs: you go on with your character")
  end
  local body = s.own_character
  body = body and body.valid and body or nil
  local rest = take_out(s, WITH_CHARACTER)
  if not (s.made_by and s.made_by.key ~= (who.cid or who.sid)) then
    for name, v in pairs(take_out(s, MADE) or {}) do
      rest = rest or {}
      rest[name] = v
    end
    s.made_by = nil
  end
  park(who, body, rest, who.sid)
  s.puppet, s.own_character, s.guest = nil, nil, nil
  s.owner_checked, s.unnamed, s.cids, s.cid_pn, s.cid_sure = nil, nil, nil, nil, nil
end

-- (puppet.lua, for a player the bridge plays from now on) Its own character waits for the client whose it is, with its
-- quickbar. `gone`: that one has no part in the first place any more, else only when another client has it now.
local function own_aside(s, gone)
  local c, first = s.client, s.cids and s.cids[1]
  local who = s.guest or { sid = "own", cid = first, pn = not first and s.cid_pn or nil }
  local stays = not gone and c and (c.sid == who.sid or (c.cid ~= nil and c.cid == who.cid))
  if stays then
    who = c
    puppet.message("Your own character waits here for you: /f3d-player none plays it again")
  else
    s.cids = not gone and c and c.cid and { c.cid } or nil
    s.cid_pn, s.cid_sure = not gone and c and c.pn or nil, nil
  end
  -- (Not under a session's own key: after a dropout that one goes on with whom it played.)
  park(who, s.own_character, take_out(s, WITH_CHARACTER), who.sid .. "+")
  if s.puppet == s.own_character then
    s.puppet = nil
  end
  s.own_character, s.guest = nil, nil
end

-- (puppet.lua, with nobody to play for) The first client's own character, when one waits for it.
local function own_back(s)
  local c = s.client
  local key = not s.extra and c and own_parked(c.sid .. "+", c.cid, c.pn)
  local body = key and storage.f3d_parked and storage.f3d_parked[key]
  if not (body and body.valid) then
    return nil
  end
  local _, rest = unpark(key)
  local made = rest and take_out(rest, MADE)
  keep_made(c.cid or c.sid, made)  -- (from beside the first place; it has what it made here)
  for name, v in pairs(rest or {}) do
    s[name] = v
  end
  return body
end
puppet.bind_parking(own_aside, own_back, M.first_state)

-- An extra client whose link comes from another port now, or its Zenith's next session.
local function move_client(state, msg, port)
  local extra_list = extras()
  extra_list[state.client.port] = nil
  extra_list[port] = state
  M.serve(state, dispatch, handlers.hello, msg, port)
end

-- (/f3d-first) The character of the client chosen for the first one, which waits under `key` (nil: it had none), goes to
-- the one that played the first (`s.first_from`: its session and id, as far as known). `made_key`: the chosen one's own id,
-- or session, whose undo and clipboard stay theirs.
local function hand_on(s, key, made_key)
  local from = s.first_from or {}
  s.first_from = nil
  if not key then
    return
  end
  local c, rest, tick, cid = unpark(key)
  cid = from.cid or (not from.sid and cid) or nil
  if rest then
    keep_made(made_key, take_out(rest, MADE))
    rest = next(rest) ~= nil and rest or nil  -- (the quickbar stays with its character, as the first one's does)
  end
  -- (Not under the chosen one's session: it would be that one's again.)
  local to = park({ cid = cid, pn = from.pn }, c, rest, from.sid or key .. "+")
  if to then
    storage.f3d_parked_at[to] = tick
  end
end

local function leave_own(s, state)
  local c = state.client
  hand_on(s, M.serve(state, drop_client), c.cid or c.sid)
end

-- `cid` played the first character while its player was away, and has no part in it any more: `name`, that player, is in
-- the game themselves (puppet.somebody_elses).
local function no_part(s, cid, name)
  local rank = cid_rank(s, cid)
  if rank then
    table.remove(s.cids, rank)
    if not s.cids[1] then
      s.cids, s.cid_pn, s.cid_sure = nil, name, nil
    end
  end
end

-- On a server: where a hello that isn't from a client's own port belongs. True when it is dealt with here (another
-- client's state, a new one, or not answered yet), false when it takes the first client's place, and the character
-- that goes with it.
local function place_client(s, msg, port, cid)
  if s.client and s.client.port == port then
    return false
  end
  local sid, pn = tostring(msg.sid or ""), player_name(msg.pn)
  local here = client_of(s, cid, sid)
  if here == s then
    return false
  elseif here then
    move_client(here, msg, port)
    return true
  end
  if s.first_sid == sid then
    s.first_sid = nil
    if s.first_from then
      hand_on(s, own_parked(sid, cid, pn), cid or sid)  -- (it was dropped since the command: its character waits already)
    end
    if s.client then
      drop_visitor()
    end
    return false
  end
  local taken = not s.client and not puppet.plays_named(pn) and puppet.somebody_elses(pn) or nil
  if taken then
    no_part(s, cid, taken)
  end
  named_first(s, cid, pn)
  local rank = cid_rank(s, cid)
  local parked = own_parked(sid, cid, pn)
  local named = puppet.plays_named(pn)
  if s.guest and named and not parked and not is_guest(s, sid, cid)
      and (not s.client or table_size(extras()) < MAX_EXTRA) then
    guest_out(s)
    return false
  end
  -- Known by its name to be somebody else than the first character's owner: never that one, also while it is free.
  -- (But the save may have a player of its name, who is played then: takeover.choose.)
  local stranger = taken or (not rank and pn and s.cid_pn and pn ~= s.cid_pn and not named)
  -- (This very session's own character waits: a player who lost the network for a while, whoever else did. It never gets
  -- the first one's, though that place is free: its player comes back too, perhaps a second later.)
  if not (parked == sid and (storage.f3d_parked_cid or {})[sid] == cid) then
    if s.client and rank and s.client.cid and rank < (cid_rank(s, s.client.cid) or math.huge) then
      drop_visitor()  -- somebody new was given this one's character while it was away: its own again
    end
    if not s.client and not taken and (rank or (not cid and not stranger)) then
      return false
    end
    local new = not (parked or client_of(s, cid))
    local gone, unsure = gone_client(s, sid, cid, pn, rank or (new and not stranger), new and not rank, new and named)
    if unsure then
      return true  -- it says hello again in a second, by when the silent one has answered or is gone
    elseif gone == s then
      local c = s.client
      if (c.cid and c.cid ~= cid) or (pn and c.pn and c.pn ~= pn) then
        drop_client()  -- (somebody else's, in the save: `named`)
      end
      return false  -- the first client's Zenith started again: it takes its place and character
    elseif gone then
      move_client(gone, msg, port)
      return true
    elseif not s.client and not parked and not stranger then
      return false  -- nobody is in the first place, and it has no character of its own: as ever, the first one's
    end
  end
  if table_size(extras()) < MAX_EXTRA then
    add_client(msg, port, cid)
    if stranger and not parked and not s.client and extras()[port] then
      M.serve(extras()[port], puppet.message, "The first character here is " .. (taken or s.cid_pn)
        .. "'s: you have one of your own (/f3d-first hands the first one over)")
    end
  end
  return true
end

function M.on_packet(event)
  local ok_decode, msg = pcall(helpers.json_to_table, event.payload)
  if not ok_decode or type(msg) ~= "table" or type(msg.t) ~= "string" then
    return
  end
  if msg.t == "launching" then
    if event.source_port == M.LAUNCH_PORT then
      M.launch_answered(event, msg)
    end
    return
  end
  -- While a player's own machine is read for the launcher's answer (launch_tick), nothing else that waits in its port is
  -- for this server: a Zenith there would play here as the client on the same port.
  if (tonumber(event.player_index) or 0) > 0 and game.tick <= (storage.f3d.launch_gate or -1) and game.is_multiplayer() then
    return
  end
  local handler = handlers[msg.t]
  if not handler then
    return
  end
  local port = event.source_port
  console.from_player = tonumber(event.player_index) or 0
  link.from_packet(event)
  chat_lines.from_packet(event)
  came_over = nil
  -- (A table's text is its address, another on each peer.)
  if msg.t == "hello" and type(msg.sid) == "table" then
    return
  end
  local extra = extras()[port]
  if TAKES_CLIENT[msg.t] then
    -- A port is a machine's: another player's PC can send from the same number, and may not take over a live client.
    local held = (extra or storage.f3d).client
    if held and held.port == port and held.pm and held.pm ~= console.from_player
        and (msg.t ~= "hello" or game.tick - held.last_seen <= LIVE * math.max(1, game.speed)) then
      return
    end
  end
  local s = storage.f3d
  local hello = msg.t == "hello" and game.is_multiplayer()
  local cid = hello and client_id(msg.cid) or nil
  local there = (extra or s).client
  if hello and there and there.port == port and there.cid and there.cid ~= cid
      and (cid or there.sid ~= tostring(msg.sid or "")) then
    -- Another player's Zenith (or an older one, that says no id) on a port that one left without a goodbye: not its
    -- character's.
    came_over = there.rl == true and there.pm == console.from_player and port or nil -- (the relay's port stays the relay's)
    M.serve(extra or s, drop_client)
    extra = nil
  elseif hello and extra and there and s.first_sid and there.sid == s.first_sid and there.sid == msg.sid then
    leave_own(s, extra)
    extra = nil
  end
  if extra then
    return M.serve(extra, dispatch, handler, msg, port)
  end
  -- In single-player the game plays one character, so a new port takes over, as before.
  if hello and place_client(s, msg, port, cid) then
    return
  end
  profile.run("pkt:" .. msg.t, dispatch, handler, msg, port)
end

-- Returns false when there is no live client this tick.
function M.tick()
  local s = storage.f3d
  if game.tick - s.client.last_seen > TIMEOUT then
    drop_client()
    return false
  end
  local raised = s.client.raised
  if raised then
    if s.client.last_seen > raised.tick then
      s.client.raised = nil
    elseif game.tick - raised.tick > M.RAISE_ANSWER then
      local player = game.get_player(raised.player)
      log("[Zenith] Show in Zenith: the connected Zenith didn't answer, asking the launcher")
      s.client.raised = nil  -- silent, it no longer counts as fresh, and the timeout drops it
      if player and player.valid then
        player.print({ "f3d-launch.raise-lost" })
        M.ask_launch({ player_index = raised.player })
      end
    end
  end
  permissions.tick()
  -- A new character (a respawn after death) starts over, so the client's avatar is the new one.
  -- The same character on another surface (a space platform, or in single-player wherever the
  -- player went) only changes the world.
  local c = puppet.get()
  local theirs = not s.held_for and puppet.somebody_elses(s.client.pn)
  if theirs then
    no_part(s, s.client.cid, theirs)
    drop_visitor()  -- the character's player joined: it is theirs again, with everything
    return false
  end
  puppet.tell_shared()
  local landed = false  -- on the surface the remote view was showing: its index is s.surface_index already
  if c and s.view_si and c.surface.index ~= s.view_from then
    landed = c.surface.index == s.view_si
    -- As Factorio's remote view, it stays while the character travels (a rocket, a pod), unless the character has
    -- come to the surface watched. (A deleted surface's view is dropped by retire_surface_state.)
    if landed or not game.get_surface(s.view_si) then
      s.view_si, s.view_at, s.view_from = nil, nil, nil
    else
      s.view_from = c.surface.index
    end
  end
  if c and c.unit_number ~= s.puppet_unit then
    M.handshake()
  elseif c and (landed or world.surface().index ~= s.surface_index) then
    M.change_surface(c)
  end
  return true
end

function M.status_command(cmd)
  local s = storage.f3d
  local lines = barrier.report()  -- first: a step failing is the news
  for port, state in pairs(extras()) do
    local c = state.puppet
    -- Its own load as the first client's line has it (tools/bench/bridge_load.py reads them back):
    -- read with its state served, nothing changed; a state the read fails on shows only its place.
    local load = ""
    if state.client then
      pcall(M.serve, state, function()
        local subs = 0
        for _ in pairs(storage.f3d.subs or {}) do
          subs = subs + 1
        end
        load = string.format("; last seen %d ticks ago; %d chunks subscribed, %d queued, %d messages waiting, rate level %d",
          game.tick - (storage.f3d.client.last_seen or 0), subs, world.queued_count(), transport.backlog(), rate.level())
      end)
    end
    lines[#lines + 1] = string.format("[Zenith] another client on port %d, its character at %s%s", port,
      c and c.valid and string.format("%.1f, %.1f on %s", c.position.x, c.position.y, c.surface.name) or "none yet", load)
  end
  if s.client then
    local subs = 0
    for _ in pairs(s.subs) do
      subs = subs + 1
    end
    lines[#lines + 1] = string.format(
      "[Zenith] client on port %d, last seen %d ticks ago; %d chunks subscribed, %d queued, %d messages waiting",
      s.client.port, game.tick - s.client.last_seen, subs, world.queued_count(), transport.backlog())
    if rate.level() > 0 or rate.held() then
      lines[#lines + 1] = "[Zenith] slowed down to rate level " .. rate.level()
        .. (rate.held() and " (held by /f3d-rate)" or " (the client's `rate`)")
    end
    -- The client's protocol (its hello's `v`): one of an incompatible release reads messages wrong.
    if s.client.v and s.client.v ~= M.PROTOCOL then
      lines[#lines + 1] = string.format("[Zenith] the client speaks protocol %s and this bridge %d: update the older one",
        tostring(s.client.v), M.PROTOCOL)
    end
  else
    lines[#lines + 1] = "[Zenith] no client connected. Is Factorio running with --enable-lua-udp <port>?"
  end
  local c = s.client and puppet.get() or s.puppet  -- (nobody there: asking makes no character and decides nothing)
  if c and c.valid then
    lines[#lines + 1] = string.format("[Zenith] character at %.1f, %.1f on %s", c.position.x, c.position.y, c.surface.name)
    local held = puppet.held_for()
    local player = held or puppet.player_of(c)
    lines[#lines + 1] = player and string.format("[Zenith] playing as %s%s", player.name,
      held and " (standing in while they're not connected)" or "") or "[Zenith] playing the bridge's own character"
  end
  for _, line in ipairs(budget.report()) do
    lines[#lines + 1] = line
  end
  for _, line in ipairs(mp.report()) do
    lines[#lines + 1] = line
  end
  for _, line in ipairs(gov.report_line()) do
    lines[#lines + 1] = line
  end
  for _, line in ipairs(profile.report()) do
    lines[#lines + 1] = line
  end
  if perf.on("gc_pace") then
    lines[#lines + 1] = "[Zenith] " .. gc_pace.status()
  end
  M.reply(cmd, lines)
end

function M.selftest_command(cmd)
  M.reply(cmd, selftest.run())
end

-- Without a player the command came from the server console or RCON (or the client's console,
-- through `cmd`: console.capture). rcon.print answers RCON,
-- and print reaches the console's stdout (plain strings only); game.print would only go to the
-- chat.
function M.reply(cmd, lines)
  if console.capture then
    -- Only text goes back (`cmdr` is JSON kept in the outbox): /f3d-profile's lines carry
    -- profilers, which only Factorio can print, so they stay in Factorio's console and RCON.
    local held = false
    for _, line in ipairs(lines) do
      if type(line) == "string" then
        console.capture[#console.capture + 1] = line
      else
        held = true
      end
    end
    if held then
      console.capture[#console.capture + 1] =
        "[Zenith] the profiler's times print only in Factorio: /f3d-status in its console or over RCON"
    end
    return
  end
  local player = cmd.player_index and game.get_player(cmd.player_index)
  for _, line in ipairs(lines) do
    if player then
      player.print(line)
    else
      rcon.print(line)
      if type(line) == "string" then
        print(line)
      end
    end
  end
end

function M.platform_command(cmd)
  -- `new` makes a platform and its surface out of nothing, for tests: from Factorio's console or
  -- RCON only. From Zenith's console (`cmd` over UDP, which anything on localhost can send) each
  -- packet made another surface, for good.
  if console.capture and tostring(cmd.parameter or ""):match("^%s*(%S+)") == "new" then
    M.reply(cmd, { "[Zenith] /f3d-platform new works from Factorio's console or RCON, not from Zenith's" })
    return
  end
  M.reply(cmd, platforms.console(cmd))
end

function M.player_command(cmd)
  M.reply(cmd, puppet.player_command(cmd, console.capture ~= nil))
end

-- /f3d-first [number | name]: lists the Zeniths on the server, or says whose the first client's character is from now
-- on. For a save that doesn't tell (from before the ids) or an owner who lost theirs. The chosen one and the one who
-- plays the first character change characters at the chosen one's next hello, within a second (place_client).
function M.first_command(cmd)
  if not game.is_multiplayer() then
    return M.reply(cmd, { "[Zenith] in single-player there is one character" })
  end
  local s = M.first_state()
  local states, ports = {}, {}
  if s.client then
    states[1] = s
  end
  for port, state in pairs(extras()) do
    if state.client then
      ports[#ports + 1] = port
    end
  end
  table.sort(ports)
  for _, port in ipairs(ports) do
    states[#states + 1] = extras()[port]
  end
  local arg = tostring(cmd.parameter or ""):match("^%s*(.-)%s*$")
  local lines, chosen = {}, nil
  for i, state in ipairs(states) do
    local c = state.client
    lines[i] = string.format("[Zenith] %d %s, port %d%s", i, c.pn or "(no account name)", c.port,
      state == s and ": plays the first character" or "")
    if arg ~= "" and not chosen and (arg == c.pn or tonumber(arg) == i) then
      chosen = state
    end
  end
  if chosen then
    local c = chosen.client
    local was = s.client or {}
    s.first_from = { sid = was.sid, pn = was.pn, cid = was.cid or (not s.client and s.cids and s.cids[1]) or nil }
    s.first_sid = chosen ~= s and c.sid or nil
    s.cids = c.cid and { c.cid } or nil
    s.cid_pn, s.cid_sure = c.pn, true
    if s.guest then
      s.guest = { sid = c.sid, cid = c.cid, pn = c.pn }  -- (the visitor's character is this one's now)
    end
    lines = { "[Zenith] the first character is " .. (c.pn or ("the one's on port " .. c.port)) .. " from now on" }
  elseif arg ~= "" then
    table.insert(lines, 1, "[Zenith] no Zenith " .. arg .. " here")
  elseif #lines == 0 then
    lines[1] = "[Zenith] no Zenith is connected"
  end
  M.reply(cmd, lines)
end

-- /f3d-rate <0-3> [hold] | free: every client's slow-down level, as its `rate` command would set it
-- (for measuring; the client sets its own). With `hold` the level stays against the clients' `rate`
-- commands until `/f3d-rate free`.
function M.rate_command(cmd)
  local param = tostring(cmd.parameter or "")
  if param:match("^%s*free%s*$") then
    M.each_client(rate.free)
    M.reply(cmd, { "[Zenith] rate level " .. rate.level() .. " (the client's again)" })
    return
  end
  local l = tonumber(param:match("^%s*(%-?%d+)")) or 0
  if param:match("hold") then
    M.each_client(rate.hold, l)
    M.reply(cmd, { "[Zenith] rate level " .. rate.level() .. " held (/f3d-rate free gives it back)" })
    return
  end
  M.each_client(rate.set, { l = l })
  M.reply(cmd, { "[Zenith] rate level " .. rate.level() })
end

-- /f3d-bs [name on|off|number|default]: the belt simulation's switches (belt_sim.lua), to test its
-- fixes one by one; with no arguments it says them.
function M.bs_command(cmd)
  M.reply(cmd, belt_sim.option_command(cmd.parameter))
end

-- /f3d-perf [name on|off|default]: the performance switches (perf.lua); with no arguments it says them.
function M.perf_command(cmd)
  local before_shared = perf.on("shared_revs")
  -- In a multiplayer game the switches that show what Factorio hides (or let the relay's clients in) are set by an admin in Factorio, its console or
  -- RCON: a Zenith's own console message that comes in on the server's machine, or over the relay, names no player to
  -- ask about.
  local hidden = perf.sets_hidden(cmd.parameter)
  if hidden and console.capture and game.is_multiplayer()
      and ((console.from_player or 0) == 0 or chat_lines.over_relay()) then
    M.reply(cmd, { "[Zenith] " .. hidden .. " is switched from Factorio's console or RCON in a multiplayer game" })
    return
  end
  M.reply(cmd, perf.command(cmd.parameter))
  local after_shared = perf.on("shared_revs")
  if after_shared and not before_shared then
    world.seed_shared_revs()
  elseif before_shared and not after_shared then
    world.sync_shared_to_clients()
  end
end

-- /f3d-ih trace [ticks] [radius] | off: the inserter hands' debug trace (inserters.lua).
function M.ih_command(cmd)
  M.reply(cmd, inserters.command(cmd.parameter))
end

function M.profile_command(cmd)
  local param = tostring(cmd.parameter or "")
  if param:match("^%s*reset%s*$") then
    profile.reset()
    M.reply(cmd, { "[Zenith] profile window reset at tick " .. tostring(game.tick) })
    return
  end
  local n, only = param:match("^%s*trace%s*(%d*)%s*(%S*)")
  if n then
    local ticks = profile.trace(n ~= "" and n or 600, only)
    M.reply(cmd, { "[Zenith] tracing each module's time for " .. ticks .. " ticks into the log (f3dtrace lines)" })
    return
  end
  local on = profile.toggle()
  M.reply(cmd, { on and "[Zenith] profiling on: /f3d-status shows each module's time per tick after 10 s"
    or "[Zenith] profiling off" })
end

-- Every kind of message that goes through the bulk outbox (transport.send_reliable and its likes, not `_priority`). `surface`
-- goes out before what waits there, so what waits of the surface left behind (true: it names a chunk or things by place or
-- number, and is told anew once the client looks there again) must not arrive after it. false: it holds on any surface, or
-- (`planet`) the new surface's own follows it, or (`smk`) the bridge counts on its arrival and takes it back later.
-- tools/mod_tests/bridge_world/94_surface_outbox.py finds every kind in the sources and fails for one that isn't here.
M.BULK_KINDS = {
  chunk = true, ents = true, dec = true, kept = true, crp = true, tv = true, ac = true, am = true, aiu = true, st = true,
  mst = true, rdr = true,
  welcome = false, ready = false, protos = false, tprotos = false, iprotos = false, fprotos = false, dprotos = false,
  eprops = false, steps = false, smk = false, iuse = false, phist = false, names = false, recipes = false, rdet = false, rmap = false,
  techs = false, rdone = false, clog = false, ccol = false, surfs = false, planet = false, pidx = false, plock = false,
  bp = false, bpl = false, quals = false, cue = false, sigx = false, mshort = false, lgd = false,
}

local function read_entity_surface_index(e)
  return e.surface.index
end

local function evq_item_si(it)
  if type(it) ~= "table" then
    return nil
  end
  if it.si ~= nil then
    return it.si
  end
  if it.e and it.e.valid then
    local ok, esi = pcall(read_entity_surface_index, it.e)
    if ok and esi ~= nil then
      return esi
    end
  end
  if type(it.key) == "string" then
    local parsed = tonumber(it.key:match("^(%d+):"))
    if parsed then
      return parsed
    end
  end
  return nil
end

local function outbox_msg_rs(msg)
  if type(msg) ~= "table" then
    return nil
  end
  if msg.rs ~= nil then
    return msg.rs
  end
  if type(msg.__text) == "string" then
    local parsed = msg.__text:match(',"rs":(%d+)')
    if parsed then
      return tonumber(parsed)
    end
  end
  if msg.__si ~= nil then
    return msg.__si
  end
  return nil
end

retire_outbox_for_surface = function(s, si)
  local head = s.outbox_head or 1
  local tail = s.outbox_tail or 0
  local kept_ckeys = {}
  local dropped_ckeys = {}
  if s.outbox and head <= tail then
    local last_marker = nil
    for i = head, tail do
      local msg = s.outbox[i]
      if type(msg) == "table" and (msg.t == "surface" or msg.t == "welcome") then
        last_marker = i
      end
    end
    local cur_si = last_marker == nil and s.surface_index or nil
    local ckey_si = {}
    local kept_msgs = {}
    local dropped_any = false
    for i = head, tail do
      local msg = s.outbox[i]
      if msg ~= nil then
        local t = type(msg) == "table" and msg.t or nil
        if t == "surface" or t == "welcome" then
          cur_si = msg.si or (i == last_marker and s.surface_index or nil)
          ckey_si = {}
          kept_msgs[#kept_msgs + 1] = msg
        elseif M.BULK_KINDS[t] then
          local ckey = msg.__ckey
          local rs = outbox_msg_rs(msg)
          local msg_si = rs or (ckey and ckey_si[ckey]) or cur_si
          if t == "chunk" and ckey and rs ~= nil then
            ckey_si[ckey] = rs
          end
          if msg_si == si then
            dropped_any = true
            if ckey then
              dropped_ckeys[ckey] = true
              msg.__ckey = nil
              if s.outbox_chunks then
                local n = (s.outbox_chunks[ckey] or 0) - 1
                s.outbox_chunks[ckey] = n > 0 and n or nil
              end
            end
          else
            if ckey then
              kept_ckeys[ckey] = true
            end
            kept_msgs[#kept_msgs + 1] = msg
          end
        else
          if type(msg) == "table" and msg.__ckey then
            kept_ckeys[msg.__ckey] = true
          end
          kept_msgs[#kept_msgs + 1] = msg
        end
      end
    end
    if dropped_any then
      s.outbox = kept_msgs
      s.outbox_head = 1
      s.outbox_tail = #kept_msgs
    end
  end
  for ckey in pairs(dropped_ckeys) do
    if not kept_ckeys[ckey] and s.outbox_chunk_wait then
      s.outbox_chunk_wait[ckey] = nil
    end
  end
  if s.surface_index == si then
    if s.outbox_chunks then
      local drop_chunks = {}
      for ckey in pairs(s.outbox_chunks) do
        if not kept_ckeys[ckey] then
          drop_chunks[#drop_chunks + 1] = ckey
        end
      end
      for i = 1, #drop_chunks do
        s.outbox_chunks[drop_chunks[i]] = nil
      end
    end
    if s.outbox_chunk_wait then
      local drop_wait = {}
      for ckey in pairs(s.outbox_chunk_wait) do
        if not kept_ckeys[ckey] then
          drop_wait[#drop_wait + 1] = ckey
        end
      end
      for i = 1, #drop_wait do
        s.outbox_chunk_wait[drop_wait[i]] = nil
      end
    end
  end
end

local function retire_refresh_array(list, si)
  if type(list) ~= "table" then
    return list
  end
  local kept = {}
  for i = 1, #list do
    local at = list[i]
    if type(at) ~= "table" or at.surface ~= si then
      kept[#kept + 1] = at
    end
  end
  return kept
end

-- Purges pending per-client streaming/refresh state targeting `si` on `on_surface_cleared`
-- or `on_surface_deleted` without disturbing other surfaces or unrelated clients.
function M.retire_surface_state(s, si, is_delete)
  if not (s and si) then
    return false
  end
  if s.surface_index == si then
    s.subs, s.queue, s.queued = {}, {}, {}
    if s.dec_dirty then s.dec_dirty = {} end
    if s.rank then s.rank = {} end
    if s.have then s.have = {} end
    if s.order then s.order = {} end
    if s.counted then s.counted = {} end
    if s.sent then s.sent = {} end
    s.hull, s.hull_at, s.hull_said = nil, nil, nil
    if s.working then s.working = {} end
    machine_state.reset(s)
    if s.wire_sigs then s.wire_sigs = {} end
    s.sub_o, s.sub_r, s.sub_rows, s.sub_n, s.sub_f = nil, nil, nil, nil, nil
    s.refresh_cursor, s.snap, s.count_cursor, s.rq = nil, nil, nil, nil
    s.count_bo, s.count_iv, s.count_next, s.count_qstreak = nil, nil, nil, nil
    s.tv, s.tv_at, s.unc, s.unc_at = nil, nil, nil, nil
    s.dec_held, s.dec_sent, s.dec_queue, s.dec_queued, s.dec_next_tick = nil, nil, nil, nil, nil
    s.st_at, s.st_in, s.split_sig, s.lamp_col, s.lamp_ao = nil, nil, nil, nil, nil
    s.wire_at, s.wire_in, s.gi_scan_tick, s.tr_idle, s.tr_active_tick = nil, nil, nil, nil, nil
    s.alt = nil
  end
  tree_looks.forget(s, si)
  if s.kept then
    local q = s.kept
    local kept = {}
    for i = (q.h or 1), #q do
      local e = q[i]
      if type(e) == "table" and e[4] ~= si then
        kept[#kept + 1] = e
      end
    end
    s.kept = #kept > 0 and kept or nil
  end
  retire_outbox_for_surface(s, si)
  if s.belt_refresh then
    s.belt_refresh = retire_refresh_array(s.belt_refresh, si)
  end
  if s.pipe_refresh then
    s.pipe_refresh = retire_refresh_array(s.pipe_refresh, si)
  end
  if s.cliff_refresh then
    s.cliff_refresh = retire_refresh_array(s.cliff_refresh, si)
  end
  if s.evq then
    local q = s.evq
    local kept = {}
    local new_pend = {}
    for i = 1, #(q.list or {}) do
      local it = q.list[i]
      if type(it) == "table" and not it.done then
        local it_si = evq_item_si(it)
        local dead_invalid = it_si == nil and not (it.e and it.e.valid) and (s.surface_index == si or is_delete == true)
        if it_si ~= si and not dead_invalid then
          kept[#kept + 1] = it
          if it.key ~= nil then
            new_pend[it.key] = it
          end
        end
      end
    end
    if s.surface_index == si then
      q.sa, q.sa_u = nil, nil
    end
    if #kept == 0 and not q.sa and not q.sa_u then
      s.evq = nil
    else
      q.list = kept
      q.pend = new_pend
    end
  end
  if s.scan_chunk_idx and s.scan_chunk_idx.si == si then
    s.scan_chunk_idx = nil
  end
  if s.bs and s.bs.si == si then
    local prev = storage.f3d
    storage.f3d = s
    belt_sim.drop()
    storage.f3d = prev
  end
  if storage and storage.f3d_sched and storage.f3d_sched[si] ~= nil then
    storage.f3d_sched[si] = nil
  end
  if is_delete and s.view_si == si then
    s.view_si, s.view_at, s.view_from = nil, nil, nil
  end
  if perf.on("rev_extra_events") then
    world.invalidate_surface_revs(si, s)
  end
  M.counts.surface_retired = M.counts.surface_retired + 1
  if is_delete then
    M.counts.surface_delete_retires = M.counts.surface_delete_retires + 1
  else
    M.counts.surface_clear_retires = M.counts.surface_clear_retires + 1
  end
  return true
end

local function read_define_event(name)
  return defines.events[name]
end

local function retire_current_surface(si, is_delete)
  M.retire_surface_state(storage and storage.f3d, si, is_delete)
end

function M.on_surface_event(event, is_delete)
  local si = event and event.surface_index
  if not si then
    return
  end
  if is_delete == nil then
    local ok_sd, id_sd = pcall(read_define_event, "on_surface_deleted")
    is_delete = ok_sd and id_sd ~= nil and event.name == id_sd
  end
  if M.in_each_client() then
    retire_current_surface(si, is_delete)
  else
    M.each_client(retire_current_surface, si, is_delete)
  end
end

local function player_surface_hint_current(pid)
  local s = storage and storage.f3d
  if not (s and s.client) or M.handshaking() or s.view_si ~= nil or s.held_for then
    return
  end
  local c = puppet.get()
  if not (c and c.valid) then
    return
  end
  local unit = c.unit_number or 0
  if unit == 0 or unit ~= s.puppet_unit then
    return
  end
  local po = puppet.player_of(c)
  local associated = (po ~= nil and po.valid and po.index == pid)
    or (s.player_index ~= nil and s.player_index == pid and (po == nil or (po.valid and po.index == pid)))
    or (s.character ~= nil and s.character == c and s.owner_index == pid)
  if not associated then
    return
  end
  local target_surf = world.surface()
  if not (target_surf and target_surf.index ~= s.surface_index) then
    return
  end
  M.counts.surface_player_hints = M.counts.surface_player_hints + 1
  M.counts.surface_player_transitions = M.counts.surface_player_transitions + 1
  M.change_surface(c)
end

function M.on_player_changed_surface(event)
  if not (perf.exp("map_inval_034") or perf.exp("circuit_ev_034")) then
    return
  end
  local pid = event and event.player_index
  if not pid then
    return
  end
  if M.in_each_client() then
    player_surface_hint_current(pid)
  else
    M.each_client(player_surface_hint_current, pid)
  end
end

local hooked_surface_events = {}

local function hook_surface_event(ev_name, fn)
  if not (script and script.on_event and defines and defines.events) then
    return
  end
  local ok_ev, ev_id = pcall(read_define_event, ev_name)
  if not (ok_ev and ev_id) then
    return
  end
  local before = script.get_event_handler and script.get_event_handler(ev_id) or nil
  if hooked_surface_events[ev_id] and before ~= nil then
    return
  end
  hooked_surface_events[ev_id] = true
  script.on_event(ev_id, function(event)
    if before then
      before(event)
    end
    fn(event)
  end)
end

function M.register_events()
  hook_surface_event("on_surface_cleared", function(event) M.on_surface_event(event, false) end)
  hook_surface_event("on_surface_deleted", function(event) M.on_surface_event(event, true) end)
  hook_surface_event("on_player_changed_surface", M.on_player_changed_surface)
end

M.register_events()

console.extra["f3d-status"] = M.status_command
console.extra["f3d-selftest"] = M.selftest_command
console.extra["f3d-platform"] = M.platform_command
console.extra["f3d-player"] = M.player_command
console.extra["f3d-first"] = M.first_command
console.extra["f3d-profile"] = M.profile_command
console.extra["f3d-rate"] = M.rate_command
console.extra["f3d-bs"] = M.bs_command
console.extra["f3d-perf"] = M.perf_command
console.extra["f3d-ih"] = M.ih_command

return M
