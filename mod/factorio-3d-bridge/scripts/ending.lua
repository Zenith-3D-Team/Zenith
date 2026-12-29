-- The scenario is finished, won or lost: `won`, once for every client (docs/PROTOCOL.md). Factorio raises
-- on_pre_scenario_finished 1 to 3 times in neighbouring ticks for one ending, and with no player in the game
-- goes on by itself right after it.

local transport = require("scripts.transport")
local session = require("scripts.session")

local M = {}

-- The event again within so many ticks of the last is the same ending.
local SAME = 60

-- (Clients share the event, so the fields are copied for each: the transport writes the client's own into them.)
local function send(fields)
  local msg = { t = "won" }
  for k, v in pairs(fields) do
    msg[k] = v
  end
  transport.send_reliable_priority(msg)
  transport.flush_priority()
end

-- Registered beside the per-client handlers, not through them: one ending is counted once for all clients
-- (storage.f3d_ending, outside the clients' storage.f3d). It goes out within the event, as the tick may be the last
-- for a while.
function M.on_finished(event)
  local w = event.player_won and 1 or 0
  local last = storage.f3d_ending
  local again = last ~= nil and last.w == w and game.tick - last.tick <= SAME
  storage.f3d_ending = { tick = game.tick, w = w }
  if again then
    return
  end
  session.each_client(send, {
    w = w,
    played = game.ticks_played,
    sa = script.active_mods["space-age"] and 1 or 0,
    lv = script.level.level_name,
  })
  transport.end_tick()
end

return M
