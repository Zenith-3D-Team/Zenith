-- Saving a world so that Factorio alone finds it whole (docs/SAVES-IN-PLACE.md).
--
-- On Zenith's server the save's player is away and the bridge stands in with a character of its own
-- (takeover.lua). Saved like that and opened without the bridge, the player is where they were with
-- nothing, and their things are on a character that belongs to nobody. So `/f3d-save [name]`:
--
-- 1. gives the stand-in back: it becomes the away player's own character (LuaPlayer::set_controller),
--    which logs it off with everything it carries, its health and the vehicle it sits in;
-- 2. puts the game's speed, the pause and the day/night freeze back as the world had them before the
--    debug menu changed them, and ends every client's remote drive, whose hidden driver is no part of the world;
-- 3. asks Factorio to save (game.server_save: the file is written at the end of the tick);
-- 4. AWAY_TICKS later stands in again, as after loading (puppet.lua), with the health, the vehicle or hub,
--    the personal roboport's switch and the spidertrons that followed it. The client is told nothing: `me` says the new unit number.
--
-- Personal robots that are out would lose their character both times, so they come back into the
-- inventory first, with what they carry; the roboport sends them out again.
--
-- A world with no player in it (Zenith made it, nobody joined) has nobody to give the character to.
-- The answer then says which character it is, and Zenith writes a few lines into the save's own script
-- that hand it to the first player Factorio makes (client/scripts/menu/save_files.gd). They find it on foot and
-- in a vehicle's seat, but nothing finds a character inside a platform's hub: that one stands beside it in the file.
--
-- Everything that lasts a tick is in `storage` (storage.f3d.handed, storage.f3d_saving), so every peer
-- does the same. The answer over RCON is one line of JSON: {ok, why?, who?, own?, paused?, first?}.

local puppet = require("scripts.puppet")
local name_tag = require("scripts.name_tag")
local mp = require("scripts.mp")
local driving = require("scripts.driving")

local M = {}

M.AWAY_TICKS = 5

local function follow_target(v)
  local ok, t = pcall(function() return v.follow_target end)
  return ok and t or nil
end

-- The spidertrons that follow a character, wherever on its surface they are.
local function followers(c)
  local out = {}
  for _, v in pairs(c.surface.find_entities_filtered({ type = "spider-vehicle", force = c.force })) do
    if follow_target(v) == c then
      out[#out + 1] = v
    end
  end
  return out
end

-- The character's own robots that are out, back into its inventory (one there is no room for stays out).
local function recall_robots(c)
  local ok, network = pcall(function()
    local cell = c.logistic_cell
    return cell and cell.valid and cell.mobile and cell.logistic_network or nil
  end)
  if not (ok and network and network.valid) then
    return
  end
  local inventory = c.get_main_inventory()
  for _, kind in ipairs({ "construction_robots", "logistic_robots" }) do
    local got, robots = pcall(function() return network[kind] end)
    for _, r in pairs(got and robots or {}) do
      if r.valid then
        pcall(r.mine, { inventory = inventory, force = false, raise_destroyed = true })
      end
    end
  end
end

-- Its combat robots (LuaEntity.following_robots) follow it again.
local function give_robots(c, robots)
  for _, r in pairs(type(robots) == "table" and robots or {}) do
    if r.valid then
      pcall(function() r.combat_robot_owner = c end)
    end
  end
end

-- Into a space platform's hub, where a character gets only in a cargo pod: one of the hub's own, there and back within
-- the tick (force_finish_*; seen in 2.1.28). Nil when it is in, else why not: it stands beside the hub then.
local function try_hub(c, hub)
  local pod
  local ok, err = pcall(function()
    if c.surface.index ~= hub.surface.index then
      assert(c.teleport(hub.position, hub.surface), "it couldn't come back to the platform")
    end
    pod = assert(hub.create_cargo_pod(), "the hub made no cargo pod")
    pod.set_passenger(c)
    pod.cargo_pod_destination = { type = defines.cargo_destination.station, station = hub }
    pod.force_finish_ascending()
    pod.force_finish_descending()
  end)
  if puppet.hub(c) then
    return nil
  end
  if pod and pod.valid and not puppet.pod(c) then
    pod.destroy()
  end
  return ok and "the pod didn't dock" or tostring(err)
end

-- A hub whose hatches are all taken makes no pod, so it is tried again for a while (hub_tick).
-- storage.f3d_into_hub = {character, hub, si = the surface it waits on, again, till = ticks}.
local HUB_AGAIN_TICKS, HUB_TILL_TICKS = 30, 600

local function into_hub(c, hub)
  storage.f3d_into_hub = try_hub(c, hub)
    and { character = c, hub = hub, si = c.surface.index, again = game.tick + HUB_AGAIN_TICKS, till = game.tick + HUB_TILL_TICKS } or nil
end

-- The hub that `c` still waits to get into; nil too once it went elsewhere.
local function hub_waited_for(c)
  local w = storage.f3d_into_hub
  if w and c.valid and w.character == c and w.hub.valid and c.surface.index == w.si
      and not (puppet.hub(c) or puppet.pod(c) or puppet.vehicle(c)) then
    return w.hub
  end
end

local function hub_tick()
  local w = storage.f3d_into_hub
  if not w or game.tick < w.again then
    return
  end
  local c = w.character
  local hub = hub_waited_for(c)
  local why = hub and try_hub(c, hub)
  if why and game.tick < w.till then
    w.again, w.si = game.tick + HUB_AGAIN_TICKS, c.surface.index
    return
  end
  storage.f3d_into_hub = nil
  if why then
    log("[Zenith] the character stays beside the hub: " .. why)
    puppet.message("Your character couldn't get back into the platform's hub after the save and stands beside it")
  end
end

-- A character inside a platform's hub, to beside it: only another surface takes it out (planets.lua land), there and back
-- within the tick. True when it stands beside the hub; else it is in there still, or goes back in.
local function out_of_hub(c, hub)
  local ok, err = pcall(function()
    local home, other = hub.surface, game.get_surface(1)
    assert(c.teleport(c.force.get_spawn_position(other), other), "it couldn't leave the hub") -- (false, not an error, when it fails)
    local beside = home.find_non_colliding_position("character", hub.position, 16, 0.5)
    assert(beside and c.teleport(beside, home) or c.teleport(hub.position, home), "it couldn't come back beside the hub")
  end)
  if ok and not puppet.hub(c) then
    return true
  end
  log("[Zenith] the character out of the hub for the save: " .. tostring(err))
  if not puppet.hub(c) then
    into_hub(c, hub)
  end
  return false
end

local IN_POD = "the character is on its way in a rocket or a cargo pod; save again once it has arrived"
local IN_HUB = "the character couldn't be taken out of the platform's hub, and nothing in Factorio would find it in there; save again"

-- 1. Returns a table for the answer; `why` in it when the character couldn't be given back. Second, for a character
-- without a player that was in a hub: {character, hub}, to put it back into once the file is written.
local function hand_over(s)
  local c = s.puppet
  if not (c and c.valid) then
    return { who = "none" } -- dead: the player is where they were, their things lie in the corpse
  end
  local owner = puppet.owner()
  if not owner then
    if puppet.pod(c) then
      return { why = IN_POD }
    end
    local hub, inside = puppet.hub(c), nil
    if hub and not out_of_hub(c, hub) then
      return { why = IN_HUB }
    end
    hub = hub or hub_waited_for(c)
    if hub then
      inside = { character = c, hub = hub }
      storage.f3d_into_hub = nil
      s.handed = { tick = game.tick + M.AWAY_TICKS + 1 } -- nobody is played till it is back in (M.tick): the client sees nothing of it
    end
    local p = c.position
    return { who = "own", own = { u = c.unit_number, x = p.x, y = p.y, s = c.surface.name } }, inside
  end
  if owner.connected then
    return { who = "here" } -- they play it themselves
  end
  if s.held_for ~= owner.index then
    return { why = "the character isn't " .. owner.name .. "'s" }
  end
  if puppet.pod(c) then
    -- The new stand-in would be left behind on the ground.
    return { why = IN_POD }
  end
  local vehicle = c.vehicle
  local keep = {
    tick = game.tick + M.AWAY_TICKS,
    health = c.health,
    gun = select(2, pcall(function() return c.selected_gun_index end)),
    dispatch = select(2, pcall(function() return c.allow_dispatching_robots end)),
    robots = select(2, pcall(function() return c.following_robots end)),
    vehicle = vehicle,
    hub = puppet.hub(c) or hub_waited_for(c),
    passenger = vehicle and select(2, pcall(function() return vehicle.get_passenger() == c end)) == true or nil,
    followers = followers(c),
  }
  recall_robots(c)
  if owner.physical_surface_index ~= c.surface.index then
    -- Factorio gives a player only a character on their own surface.
    local ok, moved = pcall(owner.teleport, c.position, c.surface)
    if not (ok and moved) then
      return { why = "the player couldn't be moved to " .. c.surface.name }
    end
  end
  for _, r in pairs(type(keep.robots) == "table" and keep.robots or {}) do
    pcall(function() r.combat_robot_owner = nil end) -- (a character that logs off takes its combat robots with it)
  end
  name_tag.remove(s) -- Factorio writes the player's name over it, in the saved file too
  local ok, err = pcall(owner.set_controller, { type = defines.controllers.character, character = c })
  if not ok then
    name_tag.update(s)
    give_robots(c, keep.robots)
    return { why = tostring(err) }
  end
  s.puppet, s.held_for = nil, nil
  s.handed = keep
  return { who = "player" }
end

-- 4. puppet.get stood in again with `c`: what the stand-in before it had and an inventory doesn't say.
local function restore(s, c, keep)
  s.puppet_unit = c.unit_number -- the same character to the client: no new handshake (session.lua)
  if keep.health then
    pcall(function() c.health = keep.health end)
  end
  if type(keep.gun) == "number" then
    pcall(function() c.selected_gun_index = keep.gun end)
  end
  if keep.dispatch == false then
    pcall(function() c.allow_dispatching_robots = false end) -- the personal roboport switched off (Alt+F)
  end
  give_robots(c, keep.robots)
  if keep.hub and keep.hub.valid then
    into_hub(c, keep.hub)
  end
  local v = keep.vehicle
  if v and v.valid then
    pcall(keep.passenger and v.set_passenger or v.set_driver, c)
  end
  for _, f in pairs(keep.followers or {}) do
    if f.valid then
      pcall(function() f.follow_target = c end)
    end
  end
end

-- 2. The debug menu's changes to the game itself, and what was there before (console.lua says each one).
-- storage.f3d_as_found = {speed = {was, now}, frozen = {[surface index] = {was, now}}}: undone in the save only while the game
-- still has the menu's value; one set since by a command or a mod is the world's own.
local function noted(entry, was, now)
  if type(entry) == "table" and entry.now == was then
    was = entry.was
  end
  return { was = was, now = now }
end

function M.note_speed(was)
  local f = storage.f3d_as_found or {}
  storage.f3d_as_found = f
  f.speed = noted(f.speed, was, game.speed)
end

function M.note_freeze(surface, was)
  local f = storage.f3d_as_found or {}
  storage.f3d_as_found = f
  f.frozen = f.frozen or {}
  f.frozen[surface.index] = noted(f.frozen[surface.index], was, surface.freeze_daytime)
end

local function as_found()
  local f = storage.f3d_as_found or {}
  local now = { tick = game.tick + M.AWAY_TICKS, frozen = {} }
  if type(f.speed) == "table" and f.speed.now == game.speed and f.speed.was ~= game.speed then
    now.speed = game.speed
    game.speed = f.speed.was
  end
  for si, e in pairs(f.frozen or {}) do
    local surface = game.get_surface(si)
    if surface and type(e) == "table" and surface.freeze_daytime == e.now and e.was ~= e.now then
      now.frozen[si] = e.now
      surface.freeze_daytime = e.was
    end
  end
  storage.f3d_saving = now
end

-- The debug menu's changes back, and a character without a player into its hub, once the file is written (control.lua, each tick).
function M.tick()
  hub_tick()
  local pause = storage.f3d_pause_after
  if pause and not storage.f3d_saving and (not storage.f3d.handed or game.tick >= pause) then
    storage.f3d_pause_after = nil
    game.tick_paused = true
  end
  local now = storage.f3d_saving
  if not now or game.tick < now.tick then
    return
  end
  storage.f3d_saving = nil
  if now.speed then
    game.speed = now.speed
  end
  for si, frozen in pairs(now.frozen or {}) do
    local surface = game.get_surface(si)
    if surface then
      surface.freeze_daytime = frozen
    end
  end
  local inside = now.inside
  local c = inside and inside.character
  if c and c.valid and inside.hub.valid and not (puppet.hub(c) or puppet.pod(c) or puppet.vehicle(c)) then
    into_hub(c, inside.hub)
  end
end

-- `/f3d-save [name]`: the answer, as a table. `release_hold`: console.lua's, a screenshot's hold. `each_client`: session.lua's.
function M.save(name, release_hold, each_client)
  if name:find("[/\\:*?\"<>|]") then
    return { ok = 0, why = "a save's name can't have / \\ : * ? \" < > |" }
  end
  if not game.is_multiplayer() then
    return { ok = 0, why = "only on a server" }
  end
  local s = storage.f3d
  if storage.f3d_saving or (s.handed and game.tick < s.handed.tick) then
    return { ok = 0, why = "a save is under way", first = storage.f3d_save_said } -- (Zenith asks again when an answer got lost)
  end
  local answer, inside = hand_over(s)
  if answer.why then
    answer.ok = 0
    return answer
  end
  release_hold()
  each_client(driving.end_remote_drive)
  if game.tick_paused then
    answer.paused = 1 -- a paused game doesn't save until it runs; Zenith pauses it again
    game.tick_paused = false
  end
  as_found()
  storage.f3d_saving.inside = inside
  if name == "" then
    game.server_save() -- over the save the server was started on: the copy Zenith plays
  else
    game.server_save(name)
  end
  answer.ok = 1
  answer.tick = game.tick
  storage.f3d_save_said = answer
  return answer
end

puppet.bind_restore(restore, into_hub, recall_robots)

---------------------------------------------------------------------------------------------
-- What Zenith needs over RCON besides, without Lua commands: after one Factorio gives a save no more
-- achievements.

-- Who else is in the game: other Zeniths, and connected players other than the one this client's character is (their own
-- Factorio window may be joined).
local function others()
  local s = storage.f3d
  local n = math.max(#mp.states() - 1, 0)
  local c = s.puppet
  local mine = c and c.valid and puppet.player_of(c)
  for _, p in pairs(game.players) do
    if p.connected and p.index ~= s.held_for and p.index ~= s.owner_index and not (mine and p.index == mine.index) then
      n = n + 1
    end
  end
  return n
end

-- `/f3d-pause on|off`: a paused game runs no mod code, so the bridge's packets can't let it go again. Asked for while a
-- save is under way, it waits until the character is played again (M.tick).
-- For Zenith's Esc menu (menu_pause.gd):
-- `menu` pauses only a game played alone that nothing else has paused or keeps running, and says "paused" only when it did;
-- `check` says "paused <others>" or "running <others>".
function M.pause_command(cmd)
  local paused = game.tick_paused or storage.f3d_pause_after ~= nil
  if cmd.parameter == "check" then
    return (paused and "paused " or "running ") .. others()
  elseif cmd.parameter == "menu" then
    if paused then
      return "already"
    elseif others() > 0 then
      return "shared"
    elseif storage.f3d_saving or storage.f3d.handed or storage.f3d_hold then
      return "busy"
    end
    game.tick_paused = true
    return "paused"
  end
  local on = cmd.parameter == "on"
  storage.f3d_pause_after = nil
  if on and (storage.f3d_saving or storage.f3d.handed) then
    storage.f3d_pause_after = game.tick + 60 -- (nobody may be connected to play it: then paused anyway)
  else
    game.tick_paused = on
  end
  return on and "paused" or "resumed"
end

-- Whose per-player settings are shown: the player the bridge plays for; nil in a world without one.
local function settings_player()
  return puppet.held_for() or puppet.owner()
end

local SETTING_KINDS = { ["runtime-global"] = "map", ["runtime-per-user"] = "player", startup = "startup" }

-- {n name, m mod, k kind, t type, d default, v value (none for a per-player one without a player), min, max,
-- a allowed values, ln the name when the mod gives another text than its locale's [mod-setting-name]}
local function setting_row(p, player)
  local kind = SETTING_KINDS[p.setting_type]
  local values
  if kind == "map" then
    values = settings.global
  elseif kind == "startup" then
    values = settings.startup
  elseif player then
    values = settings.get_player_settings(player)
  end
  local now = values and values[p.name]
  local ln = p.localised_name
  if type(ln) == "table" and ln[1] == "mod-setting-name." .. p.name and #ln == 1 then
    ln = nil
  end
  return { n = p.name, m = p.mod, k = kind, t = (p.type:gsub("%-setting$", "")), d = p.default_value, v = now and now.value,
    min = p.minimum_value, max = p.maximum_value, a = p.allowed_values, ln = ln }
end

-- `/f3d-setting list <from> [count]`: every mod's settings that aren't hidden, by mod and the mods' own order, as
-- {n how many there are, l the rows from <from> on, p and pi the player's name and index}. Reading is open to any mod.
local function setting_list(from, count)
  local all = {}
  for _, p in pairs(prototypes.mod_setting) do
    if not p.hidden and SETTING_KINDS[p.setting_type] then
      all[#all + 1] = p
    end
  end
  table.sort(all, function(a, b)
    if a.mod ~= b.mod then
      return a.mod < b.mod
    elseif a.order ~= b.order then
      return a.order < b.order
    end
    return a.name < b.name
  end)
  local player = settings_player()
  local out = { n = #all, l = {}, p = player and player.name, pi = player and player.index }
  for i = from, math.min(#all, from + count - 1) do
    out.l[#out.l + 1] = setting_row(all[i], player)
  end
  return helpers.table_to_json(out)
end

-- What only reads: `list` and `get <name>` (one row); nil for anything else. Also for the client's console (console.lua).
function M.read_settings(parameter)
  local from, count = parameter:match("^list%s*(%d*)%s*(%d*)$")
  if from then
    return setting_list(math.max(1, tonumber(from) or 1), math.max(1, math.min(100, tonumber(count) or 100)))
  end
  local name = parameter:match("^get (.+)$")
  if name then
    local p = prototypes.mod_setting[name]
    return p and helpers.table_to_json(setting_row(p, settings_player())) or "there is no setting " .. name
  end
end

-- `/f3d-setting`: the bridge's map settings as JSON; `/f3d-setting <name> <value as JSON>` changes one of the bridge's
-- own (map or per player: Factorio lets a mod change no other's).
function M.setting_command(cmd)
  local parameter = tostring(cmd.parameter or "")
  local read = M.read_settings(parameter)
  if read then
    return read
  end
  local name, value = parameter:match("^(f3d%-[%w%-]+)%s+(.+)$")
  if not name then
    local out = {}
    for key, setting in pairs(settings.global) do
      if key:sub(1, 4) == "f3d-" then
        out[key] = setting.value
      end
    end
    return helpers.table_to_json(out)
  end
  local values = settings.global
  if not values[name] then
    local player = settings_player()
    values = player and settings.get_player_settings(player) or {}
    if not values[name] then
      return "there is no setting " .. name
    end
  end
  local list = helpers.json_to_table("[" .. value .. "]")
  if not list or list[1] == nil then
    return "not a value: " .. value
  end
  local ok, err = pcall(function()
    values[name] = { value = list[1] }
  end)
  return ok and "" or tostring(err)
end

return M
