-- The scenario's goal, the text Factorio shows at the top left (LuaPlayer.set_goal_description), for the client to draw
-- (`goal`). Only with a real player, as the text is kept for each; the bridge's own character has none. No event says
-- that it changed.

local transport = require("scripts.transport")
local puppet = require("scripts.puppet")

local M = {}

-- `goal` is sent unreliably: said again this often.
local INTERVAL, PHASE, REPEAT = 60, 33, 600
local LONGEST = 8000 -- bytes; a longer text isn't shown

local function text_of(player)
  local ok, v = pcall(function() return player.get_goal_description() end)
  if not ok or v == nil then
    return ""
  end
  if type(v) ~= "table" then
    return tostring(v)
  end
  return (v[1] == nil or v[1] == "" and v[2] == nil) and "" or v
end

function M.tick()
  if game.tick % INTERVAL ~= PHASE then
    return
  end
  local s = storage.f3d
  local player = puppet.owner()
  local text = player and player.valid and player.connected and text_of(player) or ""
  local key = helpers.table_to_json({ text })
  if #key > LONGEST then
    text, key = "", helpers.table_to_json({ "" })
  end
  if text == "" and not s.goal or key == s.goal and game.tick - s.goal_at < REPEAT then
    return
  end
  s.goal, s.goal_at = key, game.tick
  local level = script.level
  transport.send_now({ t = "goal", text = text, lv = level.level_name, cp = level.campaign_name })
end

return M
