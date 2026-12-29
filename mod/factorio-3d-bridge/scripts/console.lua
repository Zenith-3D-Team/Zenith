-- The client's console: the console commands the bridge runs for the character it plays (`cmd`,
-- answered with `cmdr`), and the `zenith` remote interface that the client's Lua commands over
-- RCON use for `game.player` (RCON has no player of its own).
--
-- Lua itself never runs from a packet: anything on localhost can send UDP, and /c is for admins.
-- Lua commands go over RCON (a password) or into Factorio itself (Ctrl+F9).

local transport = require("scripts.transport")
local puppet = require("scripts.puppet")
local save_back = require("scripts.save_back")
local platforms = require("scripts.platforms")
local link = require("scripts.link")
local perf = require("scripts.perf")
local mod_gui = require("scripts.mod_gui")
local permissions = require("scripts.permissions")
local chat_lines = require("scripts.chat_lines")

local M = {}

-- Commands of the mod's own (/f3d-status...), filled in by session.lua: name -> fn(cmd).
M.extra = {}
-- While a command runs for the client, session.reply adds its lines here instead of printing.
M.capture = nil
-- The player whose machine the packet being handled came in on (on_udp_packet_received's
-- player_index, set by session.on_packet for each packet), 0 for the server itself. Event data, so
-- the same on every peer.
M.from_player = 0

-- In a multiplayer game console commands are for admins (owner's rule), from Zenith's console
-- (`cmd`) and the mod's own commands in Factorio's (control.lua). What counts is who sent it: a
-- packet that came in on a player's machine (or a command typed by a player) is that player's, and
-- they must be an admin. A packet that came in on the server itself (a Zenith beside a headless
-- server, whatever character it plays) is from the server's own machine, whose console and RCON
-- are its owner's anyway.
function M.allowed(player_index)
  local idx = tonumber(player_index) or 0
  if idx == 0 or not game.is_multiplayer() then
    return true
  end
  local p = game.get_player(idx)
  return p ~= nil and p.admin == true
end

-- The kit /cheat all gives the bridge's character. Factorio's own kit is chosen inside the
-- engine and isn't listed anywhere the mod can read, so this one is ours: armour, its equipment
-- and robots to fill it.
local CHEAT_KIT = {
  { "power-armor-mk2", 1 }, { "fusion-reactor-equipment", 2 }, { "exoskeleton-equipment", 4 },
  { "personal-roboport-mk2-equipment", 2 }, { "battery-mk2-equipment", 2 }, { "energy-shield-mk2-equipment", 2 },
  { "personal-laser-defense-equipment", 2 }, { "construction-robot", 50 }, { "night-vision-equipment", 1 },
}

local function words_of(text)
  local w = {}
  for word in string.gmatch(text or "", "%S+") do
    w[#w + 1] = word
  end
  return w
end

-- The LuaPlayer whose character the client plays, if any: the owner while connected, the player
-- in single-player. The bridge's own character on a new map (or a stand-in while the owner is
-- away) has none.
function M.player()
  local c = puppet.get()
  return c and puppet.player_of(c) or nil
end

-- The name the console calls the character by: its player's, the player it stands in for, or nil.
local function name_of(c)
  local p = c and puppet.player_of(c) or puppet.held_for()
  return p and p.name or nil
end

---------------------------------------------------------------------------------------------
-- The commands

local commands = {}

local function seconds_text(ticks)
  local s = math.floor(ticks / 60)
  local parts = {}
  local units = { { 86400, "day" }, { 3600, "hour" }, { 60, "minute" }, { 1, "second" } }
  for _, u in ipairs(units) do
    local n = math.floor(s / u[1])
    s = s - n * u[1]
    if n > 0 then
      parts[#parts + 1] = n .. " " .. u[2] .. (n == 1 and "" or "s")
    end
  end
  if #parts == 0 then
    return "0 seconds"
  end
  if #parts == 1 then
    return parts[1]
  end
  return table.concat(parts, ", ", 1, #parts - 1) .. " and " .. parts[#parts]
end

function commands.version()
  return { tostring(script.active_mods["base"] or "?") }
end

function commands.seed()
  local nauvis = game.surfaces["nauvis"] or game.surfaces[1]
  return { tostring(nauvis.map_gen_settings.seed) }
end

function commands.time()
  return { seconds_text(game.ticks_played) }
end

-- Factorio's line: "[planet=nauvis] Nauvis - Evolution factor: 0.0001. (Time 100%) ...", each
-- part's share of the factor.
function commands.evolution(words)
  local c = puppet.get()
  local surface = words[1] and game.surfaces[words[1]] or (not words[1] and ((c and c.surface) or game.surfaces[1])) or nil
  if not surface then
    return { 'Surface "' .. tostring(words[1]) .. '" does not exist.' } -- core locale: surface-name-doesnt-exist
  end
  local enemy = game.forces["enemy"]
  local ok, factor, t, p, k = pcall(function()
    return enemy.get_evolution_factor(surface), enemy.get_evolution_factor_by_time(surface),
      enemy.get_evolution_factor_by_pollution(surface), enemy.get_evolution_factor_by_killing_spawners(surface)
  end)
  if not ok then
    return { "No evolution on " .. surface.name }
  end
  local sum = t + p + k
  local function share(x)
    return string.format("%d%%", sum > 0 and math.floor(x / sum * 100 + 0.5) or 0)
  end
  local okp, lp = pcall(function() return surface.planet end)
  local planet = okp and lp and string.format("[planet=%s] ", lp.name) or ""
  -- Factorio writes the planet's locale name, which the mod can't read as text; for the five
  -- planets it is their name with a capital.
  local name = okp and lp and (surface.name:sub(1, 1):upper() .. surface.name:sub(2)) or surface.name
  return { string.format("%s%s - Evolution factor: %.4f. (Time %s) (Pollution %s) (Spawner kills %s)",
    planet, name, factor, share(t), share(p), share(k)) }
end

function commands.players(words)
  -- Factorio takes "online" / "o" and "count" / "c" in either order.
  local only_online, only_count = false, false
  for _, w in ipairs(words) do
    only_online = only_online or w == "online" or w == "o"
    only_count = only_count or w == "count" or w == "c"
  end
  local list = {}
  for _, p in pairs(game.players) do
    if p.connected or not only_online then
      list[#list + 1] = "  " .. p.name .. (p.connected and " (online)" or "")
    end
  end
  local lines = { string.format(only_online and "Online players (%d):" or "Players (%d):", #list) }
  if only_count then
    return lines
  end
  for _, l in ipairs(list) do
    lines[#lines + 1] = l
  end
  return lines
end

function commands.admins(words)
  local only_online = words[1] == "online" or words[1] == "o"
  local lines = {}
  for _, p in pairs(game.players) do
    if p.admin and (p.connected or not only_online) then
      lines[#lines + 1] = "  " .. p.name .. (p.connected and " (online)" or "")
    end
  end
  table.insert(lines, 1, string.format("Admins (%d):", #lines))
  return lines
end

-- A save holds the game still for everyone (seconds on a big base), and anything on localhost can
-- send this: one a minute at most.
local SAVE_EVERY = 3600

-- Zenith's Mod settings page without RCON: it only reads (save_back.lua).
commands["f3d-setting"] = function(_, text)
  return { save_back.read_settings(text) or "Settings are only read here" }
end

commands["server-save"] = function()
  if not game.is_multiplayer() then
    return { "Only a multiplayer game saves on the server" }
  end
  local last = storage.f3d_server_save
  if last and game.tick - last < SAVE_EVERY then
    return { string.format("Saved %d seconds ago: once a minute at most from here", math.floor((game.tick - last) / 60)) }
  end
  storage.f3d_server_save = game.tick
  game.server_save()
  return { "Saving the map on the server" }
end

-- Factorio's /cheat for the character the bridge plays: research everything and cheat mode
-- (a player's setting: only when a player plays the character); `all` also gives a kit;
-- `off` ends cheat mode; a planet or platform name moves the character there.
function commands.cheat(words)
  local c = puppet.get()
  if not c then
    return { "No character to cheat for" }
  end
  local arg = words[1]
  local player = M.player() or puppet.held_for()
  if arg == "off" then
    if not player then
      return { "The bridge's own character has no cheat mode to turn off" }
    end
    player.cheat_mode = false
    return { "Cheat mode off" }
  end
  if arg and arg ~= "all" then
    local planet = game.planets and game.planets[arg]
    local ok, err
    if planet then
      ok, err = platforms.descend(c, arg)
    else
      local p = platforms.by_name(c.force, arg)
      if not p then
        return { "No planet or platform called " .. arg }
      end
      ok, err = platforms.board(c, p)
    end
    return { ok and ("Moved to " .. arg) or err }
  end
  c.force.research_all_technologies()
  local lines = { "Researched every technology" }
  if player then
    player.cheat_mode = true
    lines[#lines + 1] = "Cheat mode on for " .. player.name
  else
    lines[#lines + 1] = "Cheat mode is a player's: the bridge's own character has none, so crafting still takes time"
  end
  if arg == "all" then
    local given = 0
    for _, kit in ipairs(CHEAT_KIT) do
      if prototypes.item[kit[1]] then
        given = given + c.insert({ name = kit[1], count = kit[2] })
      end
    end
    lines[#lines + 1] = string.format("Gave the character %d items: power armour MK2, equipment and robots", given)
  end
  return lines
end

function commands.editor(_words)
  local p = M.player()
  if not p or not p.valid then
    return { "The map editor needs a connected Factorio player (start with --player or use RCON)." }
  end
  local ok, err = pcall(function()
    p.toggle_map_editor()
  end)
  if not ok then
    return { "Could not toggle map editor: " .. tostring(err) }
  end
  local ok_ctrl, ctrl = pcall(function()
    return p.controller_type
  end)
  if ok_ctrl and defines and defines.controllers and ctrl == defines.controllers.editor then
    return { "Map editor enabled" }
  elseif ok_ctrl and defines and defines.controllers then
    return { "Map editor disabled" }
  end
  return { "Toggled map editor" }
end

function commands.screenshot(words)
  local x = words[1] and tonumber(words[1]) or nil
  local y = words[2] and tonumber(words[2]) or nil
  local zoom = words[3] and tonumber(words[3]) or nil
  if words[1] and (not x or not y) then
    return { "/screenshot [x y zoom]: takes a screenshot of the game's view" }
  end
  local opts = {}
  local c = puppet.get()
  local p = M.player()
  if p and p.valid then
    opts.player = p
  end
  if c and c.valid then
    opts.surface = c.surface
  end
  if x and y then
    opts.position = { x = x, y = y }
  elseif c and c.valid then
    opts.position = c.position
  end
  if zoom and zoom > 0 then
    opts.zoom = zoom
  end
  local ok, err = pcall(function()
    game.take_screenshot(opts)
  end)
  if not ok then
    return { "Could not take screenshot: " .. tostring(err) }
  end
  return { "Screenshot requested" }
end

function commands.whisper(words, raw_args)
  local target_name = words[1]
  local msg = raw_args and raw_args:match("^%S+%s+(.+)$") or ""
  if not target_name or msg == "" then
    return { "/whisper <player> <message>: to one player" }
  end
  local why = chat_lines.whisper(target_name, msg)
  return { why or string.format("Whispered to %s: %s", target_name, msg) }
end

commands.w = commands.whisper

-- Players sent away, silenced or made admins: only for an admin whose packets come in on their own machine. What comes
-- in on the server itself (0), or through server/relay.py, may be anybody: the relay has one password for all. It needs RCON.
local ADMIN = {
  kick = { "Kicking %s", function(p, _, reason)
    if reason then game.kick_player(p, reason) else game.kick_player(p) end
  end },
  ban = { "Banning %s", function(p, name, reason)
    if reason then game.ban_player(p or name, reason) else game.ban_player(p or name) end
  end, unknown = true },
  unban = { "Unbanning %s", function(p, name) game.unban_player(p or name) end, unknown = true },
  mute = { "Muting %s", function(p) game.mute_player(p) end },
  unmute = { "Unmuting %s", function(p) game.unmute_player(p) end },
  promote = { "Making %s an admin", function(p) p.admin = true end },
  demote = { "%s is no longer an admin", function(p) p.admin = false end },
}
for name, c in pairs(ADMIN) do
  commands[name] = function(words, raw_args)
    if not game.is_multiplayer() then
      return { "/" .. name .. " is for multiplayer games" }
    end
    local by = M.from_player > 0 and game.get_player(M.from_player) or nil
    if not (by and by.admin) or chat_lines.over_relay() then
      return { "/" .. name .. " needs RCON, or Factorio's own console: nobody has shown here to be an admin" }
    end
    local who = words[1]
    if not who or #who > 100 then
      return { "/" .. name .. " <player>" .. ((name == "kick" or name == "ban") and " <reason>" or "") }
    end
    local p = game.get_player(who)
    if not p and not c.unknown then
      return { 'Player "' .. who .. '" was not found.' }
    end
    local reason = chat_lines.one_line(raw_args:match("^%S+%s+(.+)$"), 200)
    chat_lines.admin(by.name, function() c[2](p, who, reason ~= "" and reason or nil) end)
    return { string.format(c[1], p and p.name or who) }
  end
end

---------------------------------------------------------------------------------------------
-- /f3d-debug: the client's debug menu (debug_menu.gd): the time of day, the day/night cycle, the
-- game's speed, pausing, and moving the character to a spot. Every reply carries the state (`dbg`,
-- M.debug_state), so the menu shows what the game has, not what it asked for.

-- game.speed's range here; past these the client's drawn clock can't keep up anyway.
local SPEED_MIN, SPEED_MAX = 1 / 60, 16

local function debug_surface()
  local c = puppet.get()
  return c and c.valid and c.surface or game.surfaces["nauvis"] or game.surfaces[1]
end

-- A screenshot's hold (`/f3d-debug hold on|off`, the client's shot_pause.gd): the game slowed to
-- Factorio's slowest speed instead of tick-paused, so the bridge still ticks (about once every 1.7 s),
-- reads the client's packets and can let it go again; works in single-player too, where nothing
-- else could resume a tick-paused game. The speed before is kept and comes back on `hold off`, and by
-- itself HOLD_TICKS game ticks after the last `hold on` (about 50 s), so a client that crashed or
-- left never leaves the game slowed. A player who changes the speed meanwhile keeps theirs.
local HOLD_SPEED = 0.01
local HOLD_TICKS = 30

function M.release_hold()
  local h = storage.f3d_hold
  storage.f3d_hold = nil
  if h and game.speed == HOLD_SPEED then
    game.speed = h.speed
  end
end

-- Each tick (control.lua), with or without a client: the hold's watchdog.
function M.hold_tick()
  local h = storage.f3d_hold
  if h and (game.tick >= h.ends or game.speed ~= HOLD_SPEED) then
    M.release_hold()
  end
end

-- {dt time of day (0 noon, 0.5 midnight), fz 1 frozen, sp speed, pa 1 paused, hd 1 held for a
-- screenshot, ad 1 always day, s surface, x, y the character and sx, sy its force's spawn there
-- (1/256 tiles)}
function M.debug_state()
  local surface = debug_surface()
  local state = { dt = math.floor(surface.daytime * 1000 + 0.5) / 1000, fz = surface.freeze_daytime and 1 or 0,
    sp = game.speed, pa = game.tick_paused and 1 or 0, hd = storage.f3d_hold and 1 or 0,
    ad = surface.always_day and 1 or 0, s = surface.name }
  local c = puppet.get()
  if c and c.valid then
    state.x, state.y = math.floor(c.position.x * 256 + 0.5), math.floor(c.position.y * 256 + 0.5)
    local spawn = c.force.get_spawn_position(surface)
    state.sx, state.sy = math.floor(spawn.x * 256 + 0.5), math.floor(spawn.y * 256 + 0.5)
  end
  return state
end

local function on_off(word)
  if word == "on" or word == "1" then
    return true
  elseif word == "off" or word == "0" then
    return false
  end
  return nil
end

commands["f3d-debug"] = function(words)
  local what = words[1]
  local surface = debug_surface()
  if what == nil or what == "state" then
    return { string.format("Time of day %.3f%s, speed %gx%s, on %s", surface.daytime, surface.freeze_daytime and " (frozen)" or "",
      game.speed, game.tick_paused and ", paused" or "", surface.name) }
  elseif what == "daytime" then
    local v = tonumber(words[2])
    if not v or v ~= v or math.abs(v) > 1e6 then
      return { "/f3d-debug daytime <0-1>: 0 is noon, 0.5 midnight" }
    end
    surface.daytime = v - math.floor(v)
    return { string.format("Time of day on %s: %.3f", surface.name, surface.daytime) }
  elseif what == "freeze" then
    local on = on_off(words[2])
    if on == nil then
      on = not surface.freeze_daytime
    end
    local was = surface.freeze_daytime
    surface.freeze_daytime = on
    save_back.note_freeze(surface, was)
    return { (on and "The day/night cycle on %s is frozen" or "The day/night cycle on %s runs"):format(surface.name) }
  elseif what == "speed" then
    local v = words[2] == "1/60" and SPEED_MIN or tonumber(words[2])
    if not v or v ~= v then
      return { string.format("/f3d-debug speed <%g-%g>: 1 is normal", SPEED_MIN, SPEED_MAX) }
    end
    local was = game.speed
    game.speed = math.max(SPEED_MIN, math.min(SPEED_MAX, v))
    save_back.note_speed(was)
    return { string.format("Game speed %gx", game.speed) }
  elseif what == "pause" then
    local on = on_off(words[2])
    if on == nil then
      on = not game.tick_paused
    end
    game.tick_paused = on
    return { on and "The game is paused" or "The game runs" }
  elseif what == "hold" then
    if on_off(words[2]) == false then
      M.release_hold()
      return { "The game runs" }
    elseif game.tick_paused then
      return { "The game is paused already" }
    end
    if not storage.f3d_hold then
      storage.f3d_hold = { speed = game.speed }
      game.speed = HOLD_SPEED
    end
    storage.f3d_hold.ends = game.tick + HOLD_TICKS
    return { "The game is held for a screenshot" }
  elseif what == "teleport" then
    local c = puppet.get()
    local x, y = tonumber(words[2]), tonumber(words[3])
    if not c or not c.valid then
      return { "No character to move" }
    elseif not x or not y or x ~= x or y ~= y or math.abs(x) > 1e6 or math.abs(y) > 1e6 then
      return { "/f3d-debug teleport <x> <y>: tiles on the character's surface" }
    elseif puppet.vehicle(c) then
      return { "Get out of the vehicle first" }
    end
    local spot = c.surface.find_non_colliding_position("character", { x = x, y = y }, 32, 0.5)
    if not spot or not c.teleport(spot) then
      return { string.format("Nowhere free to stand near %.0f, %.0f", x, y) }
    end
    return { string.format("Moved the character to %.1f, %.1f", spot.x, spot.y) }
  end
  return { "/f3d-debug [state | daytime <0-1> | freeze [on | off] | speed <x> | pause [on | off] | hold [on | off] | teleport <x> <y>]" }
end

---------------------------------------------------------------------------------------------
-- {id, text}: one console line from the client ("/cheat all"). Answered with {t = "cmdr", id,
-- l = lines, ok = 0 when the bridge doesn't know the command, na = 1 when the sender may not run
-- console commands here, dbg = M.debug_state() after /f3d-debug}.

function M.run(cmd)
  local text = tostring(cmd.text or ""):gsub("^%s*/?", ""):gsub("^%s+", "")
  local words = words_of(text)
  local name = table.remove(words, 1) or ""
  local raw_args = text:match("^%S+%s*(.*)$") or ""
  local reply = { t = "cmdr", id = math.floor(tonumber(cmd.id) or 0) }
  local fn = commands[name]
  if not M.allowed(M.from_player) then
    reply.l = { "Console commands are for admins in a multiplayer game" }
    reply.na = 1
  elseif game.is_multiplayer() and chat_lines.over_relay() and not perf.on("relay_commands")
      and not permissions.changes_nothing(name, words[1]) then
    -- (A list of what may, so that a new command is shut until somebody opens it.)
    reply.l = { "Over the network this needs RCON, or Factorio's own console: nobody has shown here to be an admin" }
    reply.na = 1
  elseif fn then
    local ok, lines = pcall(fn, words, raw_args)
    reply.l = ok and lines or { "Error: " .. tostring(lines) }
    if name == "f3d-debug" then
      local got, state = pcall(M.debug_state)
      if got then
        reply.dbg = state
      end
    end
  elseif M.extra[name] then
    M.capture = {}
    local ok, err = pcall(M.extra[name], { name = name, parameter = table.concat(words, " ") ~= "" and table.concat(words, " ") or nil })
    reply.l = M.capture
    M.capture = nil
    if not ok then
      reply.l[#reply.l + 1] = "Error: " .. tostring(err)
    end
  else
    reply.l = {}
    reply.ok = 0
  end
  transport.send_reliable_priority(reply)
end

---------------------------------------------------------------------------------------------
-- remote.call("zenith", ...): for the client's Lua commands over RCON, and for the Factorio mods
-- that talk to their Zenith add-ons (link.lua; docs/ADDONS.md "Messages to your Factorio mod").
-- Without an argument player, character and name are the client being served, as they always
-- were; with a client's id (link.lua: its port, as the events and clients() give it), that client's.

function M.register_remote()
  remote.add_interface("zenith", {
    -- The LuaPlayer playing the client's character, or nil.
    player = function(client)
      if client == nil then
        return M.player()
      end
      return link.with_client(client, M.player)
    end,
    -- The client's character (LuaEntity), or nil.
    character = function(client)
      if client == nil then
        return puppet.get()
      end
      return link.with_client(client, puppet.get)
    end,
    -- The name of the player the character is, or stands in for (nil: the bridge's own).
    name = function(client)
      if client == nil then
        return name_of(puppet.get())
      end
      return link.with_client(client, function() return name_of(puppet.get()) end)
    end,
    -- The link's version (1), so a mod can tell a bridge that has it.
    link = function() return link.VERSION end,
    -- The event an add-on's message arrives as: {client, channel, data, player_index, machine}.
    on_message = link.on_message,
    -- The event a client coming or going raises: {client, joined, player_index}.
    on_client = link.on_client,
    -- {on_gui_text_changed, on_gui_checked_state_changed, on_gui_selection_state_changed,
    -- on_gui_value_changed, on_gui_switch_state_changed, on_gui_elem_changed = event id}: what the player does to a mod's window in Zenith (a
    -- textfield, checkbox, drop-down, list-box, slider, switch, choose-elem-button), raised with Factorio's field names
    -- (element, player_index, text / state / selected_index / value / switch_state / element_value). A script can't raise
    -- Factorio's own events of those names.
    gui_events = mod_gui.events,
    -- send(client, channel, data): true, or false and why.
    send = link.send,
    -- {{client, player_index}, ...}, the first client first.
    clients = link.clients,
    -- allows(client, action, machine?): whether the permission group of that client's player allows a defines.input_action
    -- (its name, "build"), as the bridge asks for its own commands; `machine` as on_message gives it. False: no such client.
    allows = function(client, action, machine)
      return link.with_client(client, function() return permissions.allows(action, machine) end) or false
    end,
    -- set_cue(tick): a filmed scene's cue at that game tick (nil or -1 clears it); the clients'
    -- add-ons read it as api.world.cue_tick(). Returns the cue now set, -1 when none.
    set_cue = link.set_cue,
  })
end

return M
