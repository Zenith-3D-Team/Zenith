-- What sticks to creatures, characters and vehicles near the client's camera: the flames on a burning biter, the
-- slowdown capsule's swirl, a spitter's acid (`sk`, for a client whose hello says `sk` 1). Factorio keeps each as an
-- entity of type "sticker" on its owner, drawn over it for as long as it burns or slows.
--
-- One search of the square for all of them, never one a unit: four times a second while there are any or the fight is
-- fresh (shots.lua's busy_tick: a hit, a shot, a cloud near the focus), once a second otherwise, slower on the client's
-- or the governor's word (rate.lua `sk`). What is kept in storage, and what the search costs the work budget, comes from
-- the search on the tick, before anything is left out by the remote view, so every peer has the same.

local transport = require("scripts.transport")
local world = require("scripts.world")
local map = require("scripts.map")
local perf = require("scripts.perf")
local teams = require("scripts.map_teams")
local rate = require("scripts.rate")
local budget = require("scripts.budget")

local M = {}

local INTERVAL = 15
local QUIET_INTERVAL = 60
local QUIET_TICKS = 60
local MAX_RADIUS = 48
local MAX_STICKERS = 300
local PER_UNIT = 4 -- stickers read for one work unit (a dozen reads each)

-- Clients (their state tables) whose last list wasn't empty: module-local, for what is sent depends on what this peer's
-- remote view may show.
local told = setmetatable({}, { __mode = "k" })

local function sticked_to(e) return e.sticked_to end
local function time_to_live(e) return e.time_to_live end

function M.tick()
  local s = storage.f3d
  if not (s.client and s.client.sk) or not perf.on("stickers") then
    return
  end
  local shots = s.shots
  local quiet = not s.stuck and game.tick - (shots and shots.busy_tick or 0) > QUIET_TICKS
  if not rate.due("sk", quiet and QUIET_INTERVAL or INTERVAL) then
    return
  end
  local f = s.focus
  local r = math.min(f.r, MAX_RADIUS)
  if r <= 0 then
    return
  end
  local found = world.surface().find_entities_filtered({ area = { { f.x - r, f.y - r }, { f.x + r, f.y + r } }, type = "sticker" })
  budget.spend(2 + math.ceil(math.min(#found, MAX_STICKERS) / PER_UNIT), "stickers")
  local seen = map.view_filter() -- (the loose one: it decides only what is sent)
  -- For a client that says `skn` the names once, in `n`, and their numbers in `l`: 200 burning biters in 2 KB, not 6.
  local names, number = s.client.skn and {} or nil, {}
  local l = {}
  for _, e in pairs(teams.without(found, teams.veil())) do
    if #l >= MAX_STICKERS * 3 then
      break
    end
    local ok, owner = pcall(sticked_to, e)
    local unit = ok and owner and owner.valid and owner.unit_number
    if unit and not teams.hides(owner, true) then
      local p = owner.position
      if not seen or seen(p.x, p.y) then
        local okt, left = pcall(time_to_live, e)
        local n, name = #l, e.name
        if names then
          if not number[name] then
            names[#names + 1] = name
            number[name] = #names
          end
          name = number[name]
        end
        l[n + 1], l[n + 2], l[n + 3] = unit, name, okt and left or 0
      end
    end
  end
  -- (An empty list once, when the last one is gone.)
  if #l > 0 or told[s] then
    transport.send_now({ t = "sk", l = l, n = names })
  end
  told[s] = #l > 0 or nil
  s.stuck = #found > 0 or nil
end

function M.reset()
  if storage.f3d then
    storage.f3d.stuck = nil
    told[storage.f3d] = nil
  end
end

return M
