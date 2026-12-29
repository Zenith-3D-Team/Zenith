-- Chat (docs/PROTOCOL.md `chat`): what a client says is said in the game under its player's name, to their force, to
-- everybody (`to` "*") or to one player (`to` a name); what players type in Factorio, and the game's own lines (joins,
-- deaths, kicks...), go to the clients they are for.
--
-- Whose line it is. A packet that came in on a player's own machine is that player's. One that came in on the server
-- itself is the player the client plays. But server/relay.py, wherever it runs, has one password for all, which
-- doesn't show who somebody is: such a client speaks as "<name> (Zenith)", as the name over its character says, other mods don't hear it as
-- the player, it isn't given what is whispered to them and has no admin's commands, unless the server's owner picked the
-- player by name (takeover.picked; no commands even then).
--
-- Kept in `storage`, outside the clients' states (they belong to the game or to a UDP port, not to a client):
-- f3d_muted, f3d_banned {[player index] = true}, since nothing in the API tells; f3d_said
-- {[port] = {at, n}}, the lines said lately ("relay": by all who came through it). A print is part of the game, so
-- whether it happens hangs only on `storage` and the event. The module's own variables live within one event; `typed`
-- and `waiting`, within one tick, only word what is sent to clients.

local transport = require("scripts.transport")
local puppet = require("scripts.puppet")
local takeover = require("scripts.takeover")
local permissions = require("scripts.permissions")
local name_tag = require("scripts.name_tag")
local teams = require("scripts.map_teams")
local barrier = require("scripts.barrier")

local M = {}

local CHAT_MAX = 500      -- bytes of a line from a client
local GAME_MAX = 4000     -- of one typed in Factorio
local NAME_MAX = 100
local LINES, WITHIN = 10, 300 -- at most so many lines a client in so many ticks (at normal speed)
local GUEST_LINES = 30     -- and all of the relay's together: a new connection has a new port

local session             -- session.lua (M.attach): its states, without requiring it back
local machine = 0         -- the player whose machine the packet being handled came in on, 0 for the server
local later = {}          -- functions to run once the packet's handler is done (M.flush)
local echoing = false     -- our own on_console_chat is being raised
local acting = nil        -- the name of the admin whose command is being run
local typed = nil         -- {what, by, tick}: the last admin command typed in Factorio
local waiting = {}        -- {what, make}: lines that wait for who did it

function M.attach(s)
  session = s
end

local function get(obj, key)
  local ok, v = pcall(function() return obj[key] end)
  return ok and v or nil
end

local function enabled()
  return settings.global["f3d-chat-as-player"].value
end

---------------------------------------------------------------------------------------------
-- Text

-- Whether every byte over 127 belongs to a whole character (the game and JSON take nothing else).
local function proper(text)
  if not text:find("[\128-\255]") then
    return true
  end
  local rest = text:gsub("[\194-\223][\128-\191]", " "):gsub("\224[\160-\191][\128-\191]", " ")
    :gsub("\237[\128-\159][\128-\191]", " "):gsub("[\225-\236\238\239][\128-\191][\128-\191]", " ")
    :gsub("\240[\144-\191][\128-\191][\128-\191]", " "):gsub("\244[\128-\143][\128-\191][\128-\191]", " ")
    :gsub("[\241-\243][\128-\191][\128-\191][\128-\191]", " ")
  return not rest:find("[\128-\255]")
end

-- `text` as one line of at most `most` bytes, "" when it isn't text: a second line could pass for the game's own. Control
-- characters, Unicode's line ends and what turns the writing direction round become spaces. Rich text stays, as in Factorio.
function M.one_line(text, most)
  if type(text) ~= "string" then
    return ""
  end
  if #text > most then
    text = text:sub(1, most):gsub("[\192-\255][\128-\191]*$", "")
  end
  if not proper(text) then
    text = text:gsub("[\128-\255]+", "?")
  end
  text = text:gsub("%c", " "):gsub("\194[\128-\159]", " "):gsub("\226\128[\168-\174]", " "):gsub("\226\129[\166-\169]", " ")
  return (text:match("^%s*(.-)%s*$"))
end

-- [r, g, b] 0-1 of a Color, or nil.
local function rgb(color)
  if type(color) ~= "table" and type(color) ~= "userdata" then
    return nil
  end
  local r, g, b = tonumber(color.r or color[1]) or 1, tonumber(color.g or color[2]) or 1, tonumber(color.b or color[3]) or 1
  local most = math.max(r, g, b) > 1 and 255 or 1
  local function part(v)
    return math.floor(v / most * 1000 + 0.5) / 1000
  end
  return { part(r), part(g), part(b) }
end

local function tag_of(p)
  local tag = p and get(p, "tag")
  return tag and tag ~= "" and tag or nil
end

---------------------------------------------------------------------------------------------
-- Who is who

-- session.on_packet, for each packet before its handler runs.
function M.from_packet(event)
  machine = tonumber(event.player_index) or 0
end

-- Whether the served client came through the relay (session.lua's hello: `rl`).
function M.over_relay()
  return storage.f3d.client.rl == true
end

-- The player the served client is, `on` the player whose machine it is on (0: the server's), nil: none; and whether it
-- may pass for them.
local function person(on)
  local s = storage.f3d
  local guest = game.is_multiplayer() and M.over_relay()
  if on > 0 and not guest then
    local p = game.get_player(on)
    return p, p ~= nil
  end
  local p = permissions.played()
  return p, p ~= nil and (not guest or takeover.picked(s, p))
end

local function is_player(index)
  local p, sure = person(storage.f3d.client.pm or 0)
  return sure and p.index == index
end

local function silenced(p)
  local muted, banned = storage.f3d_muted, storage.f3d_banned
  return p ~= nil and ((muted and muted[p.index]) or (banned and banned[p.index])) or false
end

-- fn() with each client's state served. (From the first one's: session.each_client goes on from it to the others, and
-- another may be served now.)
local function each_client(fn)
  local function connected()
    if storage.f3d.client then
      fn()
    end
  end
  session.serve(session.first_state(), session.each_client, connected)
end

local function own_force_is(index)
  return teams.own_force(storage.f3d).index == index
end

---------------------------------------------------------------------------------------------
-- What a client says

-- Counts a line of the client on `port`: nil when it may be said, else why not ("" when that was said already).
local function too_many(port, most)
  local now, age = game.tick, WITHIN * math.max(1, game.speed)
  local book = storage.f3d_said or {}
  storage.f3d_said = book
  local e = book[port]
  if not e or now - e.at >= age or now < e.at then
    for other, o in pairs(book) do
      if now - o.at >= age or now < o.at then
        book[other] = nil
      end
    end
    e = { at = now, n = 0 }
    book[port] = e
  end
  e.n = e.n + 1
  if e.n <= most then
    return nil
  end
  return e.n == most + 1 and "Too many chat lines at once: wait a few seconds" or ""
end

-- The line as Factorio's console shows it.
local function shown(from, color, tag, mark, text)
  return { "", string.format("[color=%.3f,%.3f,%.3f]", color[1], color[2], color[3]), from, tag and " " .. tag or "", "[/color]",
    mark and { "", " (", { "command-output." .. mark }, ")" } or "", ": ", text }
end

local GUEST_COLOR = { 0.6, 0.8, 1 }

-- As over the character, but an account's name only of what Factorio has in one: a client can say anything there.
local function guest_name(s)
  local pn = s.client.pn
  return (not pn or pn:find("^[%w_%-%.]+$")) and name_tag.label(s) or "Zenith"
end

-- Says `text` for the served client, `to` as in the message; `quiet`: without the sender's own copy of a whisper. Why
-- not, or nil when it was said.
local function speak(text, to, quiet)
  local s = storage.f3d
  text = M.one_line(text, CHAT_MAX)
  if text == "" then
    return ""
  end
  local why = too_many(s.client.port, LINES) or M.over_relay() and too_many("relay", GUEST_LINES) or nil
  if why then
    return why
  end
  local c = puppet.get()
  local p, sure = person(machine)
  local typist = machine > 0 and game.get_player(machine) or nil
  local named = s.client.pn and game.get_player(s.client.pn) or nil
  if silenced(p) or silenced(permissions.played()) or silenced(typist) or silenced(named) then
    return "You are muted"
  end
  local whisper = to ~= "" and to ~= "*"
  if not whisper and not enabled() then
    game.print({ "", "[color=0.6,0.8,1][Zenith][/color]: ", text })
    transport.send_now({ t = "chat", from = "Zenith", text = text })
    return nil
  end

  local from = p and (sure and p.name or p.name .. " (Zenith)") or guest_name(s)
  local color = p and rgb(get(p, "chat_color")) or not p and c and rgb(get(c, "color")) or nil
  local tag = sure and tag_of(p) or nil
  local force = p and p.force or teams.own_force(s)
  local msg = { t = "chat", from = from, text = text, c = color, tg = tag }
  local once = { skip = defines.print_skip.never } -- (else the same word said twice within a second is dropped)
  color = color or GUEST_COLOR

  if whisper then
    local target = game.get_player(to)
    if not target then
      return string.format('Player "%s" was not found.', to)
    end
    local heard = target.connected
    msg.to = target.name
    each_client(function()
      if storage.f3d ~= s and is_player(target.index) then
        heard = true
        transport.send_now(msg)
      end
    end)
    local mine = sure and p.index == target.index
    if not heard and not mine then
      return target.name .. " isn't online."
    end
    if target.connected then
      target.print(shown(from, color, tag, "whisper", text), once)
    end
    if not quiet then
      transport.send_now(msg)
    end
    return nil
  end

  if to == "*" then
    msg.to = "*"
    game.print(shown(from, color, tag, "shout", text), once)
  else
    force.print(shown(from, color, tag, nil, text), once)
  end
  each_client(function()
    if to == "*" or storage.f3d == s or own_force_is(force.index) then
      transport.send_now(msg)
    end
  end)
  -- Other mods hear a plain line as the player's own, once no client's state is served (as link.lua's messages).
  if to == "" and sure and p.connected then
    local index = p.index
    later[#later + 1] = function()
      echoing = true
      local ok, err = pcall(script.raise_console_chat, { player_index = index, message = text })
      echoing = false
      if not ok then
        log("[Zenith] a mod's handler of a chat line failed: " .. tostring(err))
      end
    end
  end
  return nil
end

-- {text, to?}: to "" the own force, "*" everybody, else a player's name.
function M.say(cmd)
  local to = cmd.to == nil and "" or cmd.to
  if type(to) ~= "string" or #to > NAME_MAX or to:find("%c") then
    return
  end
  local why = speak(cmd.text, to)
  if why and why ~= "" then
    puppet.refuse_any(why)
  end
end

-- /whisper from a client that doesn't know `to` (console.lua): why not, or nil.
function M.whisper(name, text)
  if name == "*" or #name > NAME_MAX then
    return 'Player "' .. M.one_line(name, NAME_MAX) .. '" was not found.'
  end
  return speak(text, name, true)
end

-- An admin's command (console.lua), run once the packet is handled; `by`, their name, for the line that tells of it.
function M.admin(by, fn)
  later[#later + 1] = function()
    acting = by
    local ok, err = pcall(fn)
    acting = nil
    if not ok then
      error(err, 0)
    end
  end
end

-- control.lua, after each packet's handler.
function M.flush()
  if #later == 0 then
    return
  end
  local list = later
  later = {}
  for _, fn in ipairs(list) do
    barrier.call("chat", fn)
  end
end

---------------------------------------------------------------------------------------------
-- What players type in Factorio

local function from_player(p, text, to)
  return { t = "chat", from = p and p.name or "", text = M.one_line(text, GAME_MAX), to = to, tg = tag_of(p),
    c = p and rgb(get(p, "chat_color")) or nil }
end

local function on_console_chat(event)
  local p = event.player_index and game.get_player(event.player_index)
  if echoing or silenced(p) then
    return
  end
  local msg = from_player(p, event.message)
  each_client(function()
    if not p or own_force_is(p.force.index) then
      transport.send_now(msg)
    end
  end)
end

local SAYS = { s = "*", shout = "*", w = "whisper", whisper = "whisper" } -- (/reply: the event doesn't tell to whom)
local BY = { kick = "kick", ban = "ban", unban = "unban", promote = "promote", demote = "demote", mute = "mute", unmute = "unmute" }

local function release(what, by)
  local keep = {}
  for _, w in ipairs(waiting) do
    if what == nil or w.what == what then
      w.make(by)
    else
      keep[#keep + 1] = w
    end
  end
  waiting = keep
end

local function on_console_command(event)
  local name = event.command
  local p = event.player_index and game.get_player(event.player_index)
  if BY[name] and (not p or p.admin) then
    typed = { what = name, by = p and p.name or "<server>", tick = game.tick }
    return release(name, typed.by)
  end
  local how = SAYS[name]
  if not how or silenced(p) or not enabled() then
    return
  end
  if how == "*" then
    local msg = from_player(p, event.parameters, "*")
    if msg.text ~= "" then
      each_client(function() transport.send_now(msg) end)
    end
    return
  end
  local to, text = tostring(event.parameters or ""):match("^%s*(%S+)%s+(.+)$")
  local target = to and game.get_player(to)
  if not target then
    return
  end
  local msg = from_player(p, text, target.name)
  each_client(function()
    if is_player(target.index) then
      transport.send_now(msg)
    end
  end)
end

---------------------------------------------------------------------------------------------
-- The game's own lines: `ev` the kind, `ls` Factorio's text, `text` ours in English

-- `force`, optional: only for that force's clients.
local function tell(ev, index, ls, text, force)
  if not enabled() then
    return
  end
  local msg = { t = "chat", from = "", ev = ev, pi = index or 0, ls = ls, text = text }
  each_client(function()
    if not force or own_force_is(force) then
      transport.send_now(msg)
    end
  end)
end

local function name_of(index)
  local p = index and game.get_player(index)
  return p and p.name or nil
end

local function joined(event)
  local name = name_of(event.player_index)
  if name and game.is_multiplayer() then
    tell("join", event.player_index, { "multiplayer.player-joined-game", name }, name .. " has joined the game")
  end
end

-- By disconnect_reason: Factorio's text and ours; false: the kick's or the ban's own line says it.
local LEFT = {}
for reason, words in pairs({
  afk = { "player-was-afk", "was away for too long and has been disconnected" },
  dropped = { "player-dropped", "has lost the connection" },
  reconnect = { "player-reconnect", "is connecting again from elsewhere" },
  wrong_input = { "wrong-input", "has been disconnected: broken data" },
  desync_limit_reached = { "player-desynced-disconnect", "has been disconnected: out of step with the game" },
  cannot_keep_up = { "player-cant-keep-up", "has been disconnected: too slow for this game" },
  switching_servers = { "player-switching-servers", "is going to another server" },
  kicked = false, kicked_and_deleted = false, banned = false,
}) do
  LEFT[defines.disconnect_reason[reason]] = words
end

local function left(event)
  local name = name_of(event.player_index)
  local words = LEFT[event.reason]
  if name and words ~= false and game.is_multiplayer() then
    words = words or { "player-left-game", "has left the game" }
    tell("leave", event.player_index, { "multiplayer." .. words[1], name }, name .. " " .. words[2])
  end
end

-- (To their own force only: the place would give another team away.)
local function died(event)
  local p = game.get_player(event.player_index)
  if not p then
    return
  end
  local on, at = get(p, "physical_surface") or p.surface, get(p, "physical_position") or p.position
  local place = string.format("[gps=%d,%d,%s]", math.floor(at.x), math.floor(at.y), on.name)
  local cause = event.cause
  if not (cause and cause.valid) then
    return tell("died", p.index, { "multiplayer.player-died", p.name, place }, p.name .. " has died at " .. place, p.force.index)
  end
  local killer = cause.type == "character" and puppet.player_of(cause)
  local by = killer and killer.name or cause.localised_name
  local plain = killer and killer.name or cause.name:gsub("%-", " ")
  tell("died", p.index, { "multiplayer.player-died-by", p.name, by, place }, p.name .. " has died at " .. place .. ", killed by " .. plain, p.force.index)
end

-- `event` told as `ev` by Factorio's text `key` once it is known who did it: the event's by_player, the admin whose
-- command runs here, or who typed the command in Factorio (on_console_command comes in the same tick, before or after).
-- When no command came, it was a script (M.tick); game.kick_player and its like raise the command's event too, without a
-- player, so what another mod does through them can't be told from the server's console.
local function done(ev, key, words, event, name, reason)
  if not (name and game.is_multiplayer()) then
    return
  end
  local index = event.player_index
  local function make(by)
    local ls, text = { key, name, by or { "script" } }, name .. " " .. words .. " by " .. (by or "a script")
    if reason then
      ls[4] = reason ~= "" and reason or { "unspecified" }
      text = text .. (reason ~= "" and ": " .. reason or "")
    end
    tell(ev, index, ls, text)
  end
  local by = name_of(event.by_player) or acting or (typed and typed.tick == game.tick and typed.what == ev and typed.by)
  if by then
    make(by)
  else
    waiting[#waiting + 1] = { what = ev, make = make }
  end
end

-- control.lua, each tick.
function M.tick()
  if waiting[1] then
    release(nil, nil)
  end
end

-- (The client turns a written \n into a line's end, as Factorio's texts have them.)
local function reason_of(event)
  return (M.one_line(event.reason or "", CHAT_MAX):gsub("\\n", " "))
end

local function remember(list, index, on)
  if index then
    storage[list] = storage[list] or {}
    storage[list][index] = on
  end
end

local function kicked(event)
  done("kick", "player-was-kicked", "has been kicked", event, name_of(event.player_index), reason_of(event))
end

local function banned(event)
  remember("f3d_banned", event.player_index, true)
  done("ban", event.player_index and "player-was-banned" or "unknown-player-was-banned", "has been banned", event,
    M.one_line(event.player_name, NAME_MAX), reason_of(event))
end

local function unbanned(event)
  remember("f3d_banned", event.player_index, nil)
  done("unban", "player-was-unbanned", "has been unbanned", event, M.one_line(event.player_name, NAME_MAX))
end

local function promoted(event)
  done("promote", "player-was-promoted", "has been made an admin", event, name_of(event.player_index))
end

local function demoted(event)
  done("demote", "player-was-demoted", "is no longer an admin, changed", event, name_of(event.player_index))
end

local function muted(event)
  remember("f3d_muted", event.player_index, true)
  done("mute", "command-output.player-muted", "has been muted", event, name_of(event.player_index))
end

local function unmuted(event)
  remember("f3d_muted", event.player_index, nil)
  done("unmute", "command-output.player-unmuted", "has been unmuted", event, name_of(event.player_index))
end

-- (A removed player's number can go to another.)
local function removed(event)
  remember("f3d_banned", event.player_index, nil)
  remember("f3d_muted", event.player_index, nil)
end

-- Once an event, not once a client: control.lua registers it after its loop, with `also(event id, fn, step name)`, which
-- keeps the handlers an event has.
function M.register(also)
  local ev = defines.events
  for id, fn in pairs({
    [ev.on_console_chat] = on_console_chat, [ev.on_console_command] = on_console_command,
    [ev.on_player_joined_game] = joined, [ev.on_player_left_game] = left, [ev.on_player_died] = died,
    [ev.on_player_kicked] = kicked, [ev.on_player_banned] = banned, [ev.on_player_unbanned] = unbanned,
    [ev.on_player_promoted] = promoted, [ev.on_player_demoted] = demoted,
    [ev.on_player_muted] = muted, [ev.on_player_unmuted] = unmuted, [ev.on_player_removed] = removed,
  }) do
    also(id, fn, "chat")
  end
end

return M
