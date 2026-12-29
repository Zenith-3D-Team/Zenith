-- Several clients on one server (docs/multiplayer/plan-4-players.md, "Rates and budget"): once a tick, before the
-- clients are served, the bridge counts the clients and gives each
--   s.mp_slot   its turn (0-7, the lowest free, kept for the client's life; the first client 0): rate.lua's jobs and
--               transport.lua's dg_stride datagrams run on (tick + slot), so clients' updates don't land together;
--   s.mp_floor  the slowest level it is served at (rate.level() takes the client's own level or this, the higher):
--               1 at 2 clients, 2 at 3 or more (`/f3d-perf mp_rate_max`), 3 while it is idle (no input for
--               `mp_idle_ticks`, `/f3d-perf mp_idle`);
--   s.mp_share  its part of one work budget for all (`/f3d-perf mp_budget_split`, `mp_budget_total` units a tick):
--               a client that ran out of budget in the last second shares what the others don't use, each at
--               least budget.FLOOR.
-- One client: none of it (every field nil), as before. Everything is in storage, written here from on_tick and in
-- M.input from packets, and read from storage and game.tick: the same on every peer.

local perf = require("scripts.perf")
local rate = require("scripts.rate")

local M = {}

M.SLOTS = 8
local FLOOR_UNITS = 50  -- budget.FLOOR (budget.lua requires transport; kept apart to keep this module small)
local WANT_TICKS = 60

-- Message types that are not a player's input: the client sends them on its own.
local NOT_INPUT = { hello = true, sub = true, rate = true, budget = true, nack = true, resync = true, bre = true, gre = true,
  ping = true, ack = true, unsub = true, bfar = true, ir = true, ups = true, alov = true, wfacts = true }

-- The live client states, the first then the others by port (a fixed order).
local function states()
  local out = {}
  local first = storage.f3d
  if first and first.client then
    out[#out + 1] = first
  end
  local extra = storage.f3d_extra
  if extra then
    local ports = {}
    for port, st in pairs(extra) do
      if st.client then
        ports[#ports + 1] = port
      end
    end
    table.sort(ports)
    for _, port in ipairs(ports) do
      out[#out + 1] = extra[port]
    end
  end
  return out
end

M.states = states

local function count_floor(n)
  if n < 2 or not perf.on("mp_rate_floor") then
    return 0
  end
  return math.min(perf.number("mp_rate_max"), n >= 4 and 3 or (n >= 3 and 2 or 1))
end

-- Once a tick before the clients are served.
function M.tick()
  local list = states()
  local n = #list
  local mp = storage.f3d_mp
  if not mp then
    mp = {}
    storage.f3d_mp = mp
  end
  mp.n = n
  local tick = game.tick
  if n < 2 then
    for _, s in ipairs(list) do
      s.mp_slot, s.mp_floor, s.mp_share = nil, nil, nil
    end
    return
  end
  -- Slots: kept, and the lowest free for a client without one.
  local used = {}
  for _, s in ipairs(list) do
    if s.mp_slot then
      if used[s.mp_slot] then
        s.mp_slot = nil  -- (two with one slot, after a load: the later one takes another)
      else
        used[s.mp_slot] = true
      end
    end
  end
  for _, s in ipairs(list) do
    if not s.mp_slot then
      for k = 0, M.SLOTS - 1 do
        if not used[k] then
          s.mp_slot = k
          used[k] = true
          break
        end
      end
      s.mp_slot = s.mp_slot or 0
    end
  end
  -- Floors: by count, 3 while idle. A floor going up eases the glided jobs in (rate.lua EASE_TICKS).
  local base = count_floor(n)
  local idle_after = perf.on("mp_idle") and perf.number("mp_idle_ticks") or nil
  for _, s in ipairs(list) do
    s.last_input = s.last_input or tick
    local f = base
    if idle_after and tick - s.last_input >= idle_after then
      f = 3
    end
    f = f > 0 and f or nil
    if f ~= s.mp_floor then
      local old = rate.level_of(s)
      s.mp_floor = f
      local new = rate.level_of(s)
      if new > old then
        s.rate_from, s.rate_at = old, tick
      end
    end
  end
  -- Budget shares.
  if not perf.on("mp_budget_split") then
    for _, s in ipairs(list) do
      s.mp_share = nil
    end
    return
  end
  local total = perf.number("mp_budget_total")
  local wanting = 0
  for _, s in ipairs(list) do
    local b = s.bud
    if b and (b.want_until or -1) >= tick then
      wanting = wanting + 1
    end
  end
  local each = math.max(FLOOR_UNITS, math.floor(total / n))
  local rich = wanting > 0 and math.max(FLOOR_UNITS, math.floor((total - FLOOR_UNITS * (n - wanting)) / wanting)) or each
  for _, s in ipairs(list) do
    local b = s.bud
    if wanting == 0 then
      s.mp_share = each
    elseif b and (b.want_until or -1) >= tick then
      s.mp_share = rich
    else
      s.mp_share = FLOOR_UNITS
    end
  end
end

M.WANT_TICKS = WANT_TICKS

-- A packet from the served client (session.lua dispatch): input unless the client sends it on its own, or a
-- focus that moved under a tile. Back to its own speed at once if it was idle.
function M.input(msg)
  if not perf.on("mp_idle") then
    return
  end
  local s = storage.f3d
  local t = msg.t
  if NOT_INPUT[t] or t == "pedia" and msg.live == 1 then
    return
  end
  if t == "focus" then
    local x, y = tonumber(msg.x) or 0, tonumber(msg.y) or 0
    local lx, ly = s.input_fx, s.input_fy
    s.input_fx, s.input_fy = x, y
    if lx and math.abs(x - lx) < 256 and math.abs(y - ly) < 256 then
      return
    end
  end
  s.last_input = game.tick
  if s.mp_floor == 3 then
    local n = storage.f3d_mp and storage.f3d_mp.n or 1
    local f = count_floor(n)
    s.mp_floor = f > 0 and f or nil
  end
end

-- (mp_item_max) With several clients a belt item distance `r` (the client's `bfar` n or r, tiles) is capped at
-- mp_item_max tiles (0: not capped): moving items and far lane icons only that far round each player.
function M.item_r(r)
  if not r then
    return r
  end
  local cap = perf.number("mp_item_max")
  local mp = storage.f3d_mp
  if cap > 0 and mp and (mp.n or 1) >= 2 then
    r = math.min(r, cap)
  end
  local s = storage.f3d
  local g = s and s.gov_items
  if g then
    r = math.min(r, g)  -- (the governor's cap, gov.lua)
  end
  return r
end

-- The moving-item cap `n` (the client's `bi_cap`; nil or -1 = unlimited) held to the governor's s.gov_updates.
function M.item_cap(n)
  local s = storage.f3d
  local g = s and s.gov_updates
  if not g then
    return n
  end
  if not n or n < 0 then
    return g
  end
  return math.min(n, g)
end

-- The belt simulation's slow-down level: the higher of the served client's own rate level and the governor's
-- s.gov_belts (gov.lua's last steps; belts slow last).
function M.belt_level()
  local s = storage.f3d
  if not s then
    return 0
  end
  return math.max(s.rate or 0, s.gov_belts or 0)
end

-- The served client's slot (0 with one client or with mp_phase off).
function M.slot()
  local s = storage.f3d
  if not (s and s.mp_slot) or not perf.on("mp_phase") then
    return 0
  end
  return s.mp_slot
end

-- How many clients are connected (from the last tick's count).
function M.count()
  local mp = storage.f3d_mp
  return mp and mp.n or 1
end

-- A line for /f3d-status.
function M.report()
  local list = states()
  if #list < 2 then
    return {}
  end
  local parts = {}
  for _, s in ipairs(list) do
    parts[#parts + 1] = string.format("port %s slot %s level %d (own %d, floor %d) budget %s",
      tostring(s.client and s.client.port), tostring(s.mp_slot), rate.level_of(s), s.rate or 0, s.mp_floor or 0,
      tostring(s.mp_share or (s.bud and s.bud.limit)))
  end
  return { "[Zenith] multiplayer: " .. #list .. " clients; " .. table.concat(parts, "; ") }
end

return M
