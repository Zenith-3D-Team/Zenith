-- Mods' custom alerts (LuaPlayer.add_custom_alert), which `al` shows with the programmable speakers' under `custom`
-- (alerts.lua). The game keeps them per player, so each client gets its own player's (puppet.alert_player), and a
-- character no player has gets none. A player's are read once a tick, however many clients see them. Only for a client whose hello says `calerts` (an older one would print a message that is a
-- LocalisedString as it stands). `custom_alerts` (/f3d-perf) off: none, as before.
--
-- An entry is the speakers' shape, [x, y, surface index, name, unit (0: no entity), message, icon or "", on the map],
-- the message a string or a LocalisedString for the client to put into words. The game doesn't say whether an alert
-- shows on the map, so it does.

local puppet = require("scripts.puppet")
local perf = require("scripts.perf")
local world = require("scripts.world")
local display_panel = require("scripts.display_panel")

local M = {}

perf.OPTIONS.custom_alerts = true
perf.ORDER[#perf.ORDER + 1] = "custom_alerts"

local MAX_ALERTS = 500       -- read a time, at most
local MAX_LOCALISED = 600    -- bytes of a LocalisedString as JSON; a longer one is left out

-- A message as text, for its size and to tell two apart.
function M.text(message)
  if type(message) == "table" then
    return helpers.table_to_json(message)
  end
  return message
end

local function message_of(m)
  if type(m) == "string" then
    return display_panel.cut(m, display_panel.MAX_TEXT)
  elseif type(m) == "table" and #helpers.table_to_json(m) <= MAX_LOCALISED then
    return m
  elseif type(m) == "number" then
    return tostring(m)
  end
  return ""
end

local function icon_of(s)
  if type(s) ~= "table" or type(s.name) ~= "string" then
    return ""
  end
  local q = s.quality
  if type(q) ~= "string" then
    q = q and q.name
  end
  return { s.type or "item", s.name, q ~= "normal" and q or nil }
end

-- A speaker's own alert is speakers.lua's (and `--speakers=off` shows none), not a mod's.
local function speakers_own(e)
  if e.type ~= "programmable-speaker" then
    return false
  end
  local ok, shows = pcall(function() return e.alert_parameters.show_alert end)
  return ok and shows == true
end

local function entry(alert, si)
  local e = alert.target
  if e and not e.valid then
    e = nil
  end
  if e and speakers_own(e) then
    return nil
  end
  local p = e and e.position or alert.position
  if not p then
    return nil
  end
  local name = e and e.name or (alert.prototype and alert.prototype.name) or ""
  return { world.fixed(p.x), world.fixed(p.y), si, name, e and e.unit_number or 0, message_of(alert.message),
    icon_of(alert.icon), 1 }
end

local function read(player, out)
  local kind = defines.alert_type.custom
  local seen = 0
  for si, by_type in pairs(player.get_alerts({ type = kind })) do
    for _, list in pairs(by_type) do
      for _, alert in pairs(list) do
        seen = seen + 1
        if seen > MAX_ALERTS then
          return
        end
        out[#out + 1] = entry(alert, si)
      end
    end
  end
end

local reads, read_at = {}, -1  -- player index -> their entries, of this tick (only sent, never stored)

local function entries_of(player)
  if read_at ~= game.tick then
    reads, read_at = {}, game.tick
  end
  local out = reads[player.index]
  if not out then
    out = {}
    local ok, err = pcall(read, player, out)
    if not ok then
      log("[factorio-3d-bridge] mods' alerts: " .. tostring(err))
    end
    reads[player.index] = out
  end
  return out
end

-- The alerts now, for a client that knows them (not to be changed). Looked at only.
function M.list()
  local client = storage.f3d and storage.f3d.client
  local player = client and client.calerts and perf.on("custom_alerts") and puppet.alert_player()
  if not player then
    return {}
  end
  return entries_of(player)
end

return M
