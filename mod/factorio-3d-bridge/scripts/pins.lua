-- Factorio 2.0's pins (QOL M3). Factorio keeps a player's pins in the save (LuaPlayer::add_pin), but
-- the bridge's character has no player of its own on a headless server, so the client keeps them
-- (pins.gd). A pinned vehicle, spidertron or character moves: the client asks where those are now,
-- so their arrows follow them anywhere. Nothing is kept here.

local transport = require("scripts.transport")
local world = require("scripts.world")
local puppet = require("scripts.puppet")
local teams = require("scripts.map_teams")

local M = {}

local MAX = 100 -- pins a query

-- Whether the character may be told where `e` is: its own force's and its friends' entities.
local function seen(e, force)
  if e.force == force then
    return true
  end
  local ok, friend = pcall(function() return force.get_friend(e.force) end)
  return ok and friend == true
end

-- {l = [unit, ...]}: sends `pinp` {l = [[unit, x, y (fixed), surface index], ...], g = [unit, ...]}:
-- where each is now, and the ones gone. game.get_entity_by_unit_number finds only what has the
-- get-by-unit-number flag (vehicles, rolling stock, characters), which is what the client asks about.
-- Another force's entities aren't said either way.
function M.query(cmd)
  local l, g = {}, {}
  local c = puppet.get()
  if c and type(cmd.l) == "table" then
    for i, u in ipairs(cmd.l) do
      if i > MAX then
        break
      end
      local n = tonumber(u)
      if n and n > 0 then
        n = math.floor(n)
        local e = game.get_entity_by_unit_number(n)
        if not (e and e.valid) then
          g[#g + 1] = n
        elseif seen(e, c.force) and not teams.hides(e, true) then
          l[#l + 1] = { n, world.fixed(e.position.x), world.fixed(e.position.y), e.surface.index }
        end
      end
    end
  end
  transport.send_now({ t = "pinp", l = l, g = g })
end

return M
