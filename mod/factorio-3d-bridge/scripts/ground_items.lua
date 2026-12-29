-- Items lying on the ground (item-entity) near the client's camera. They don't move, so the
-- list goes out twice a second, or every detail interval while the character is picking up so
-- picked-up items vanish promptly. Item-entities have no unit number; the client just redraws
-- the whole list.
--
-- Read-only: nothing here touches `storage`, so it is safe in multiplayer.

local registry = require("scripts.registry")
local transport = require("scripts.transport")
local world = require("scripts.world")
local rate = require("scripts.rate")
local perf = require("scripts.perf")
local tracker = require("scripts.tracker")
local puppet = require("scripts.puppet")
local teams = require("scripts.map_teams")

local M = {}

local INTERVAL = 30
local SAFETY_TICKS = 300
local MOVE_THRESHOLD = 2
local ITEMS_PER_MESSAGE = 300
-- A spilled chest can leave thousands of items; past this the list is cut short.
local MAX_ITEMS = 3000

M.counts = { scans = 0, skips = 0 }

function M.mark_dirty()
  local s = storage.f3d
  if s then
    s.gi_dirty = true
  end
end

-- Something was built, changed or died: items may lie there now. Not said of what the client can't see (map_teams.lua),
-- as the list going again would tell of it.
function M.changed(entity)
  local veil = teams.veil()
  if not (veil and entity and entity.valid and veil(entity)) then
    M.mark_dirty()
  end
end

tracker.listeners[#tracker.listeners + 1] = M.changed

puppet.ground_dirty_listeners[#puppet.ground_dirty_listeners + 1] = M.mark_dirty

local function collect(surface, f, r)
  local flat, n = {}, 0
  local found = surface.find_entities_filtered({
    area = { { f.x - r, f.y - r }, { f.x + r, f.y + r } },
    type = "item-entity",
  })
  for _, e in pairs(teams.without(found, teams.veil(true))) do
    local stack = e.stack
    if stack.valid_for_read then
      local p = e.position
      flat[#flat + 1] = registry.item_id(stack.name)
      flat[#flat + 1] = world.fixed(p.x)
      flat[#flat + 1] = world.fixed(p.y)
      n = n + 1
      if n >= MAX_ITEMS then
        return flat, #found
      end
    end
  end
  return flat, #found
end

-- Like `bi`, every update is the full list, split into parts that share the tick `k`.
local function send(flat)
  local per = ITEMS_PER_MESSAGE * 3
  local parts = math.max(1, math.ceil(#flat / per))
  for part = 1, parts do
    local slice = {}
    for i = (part - 1) * per + 1, math.min(part * per, #flat) do
      slice[#slice + 1] = flat[i]
    end
    transport.send_now({ t = "gi", part = part, parts = parts, l = slice })
  end
end

-- (event_gate_exact) The list last sent, by client state: {list, tick}. Module-local, deciding only whether a
-- packet goes: the list is filtered by a view that may differ on a peer that joined, so it must not be stored.
local sent_lists = setmetatable({}, { __mode = "k" })

-- Whether two flat lists hold the same values in the same order.
local function same_list(a, b)
  if not b or #a ~= #b then
    return false
  end
  for i = 1, #a do
    if a[i] ~= b[i] then
      return false
    end
  end
  return true
end

function M.tick()
  local s = storage.f3d
  local f = s.focus
  local r = math.min(settings.global["f3d-detail-radius"].value, f.r)
  local interval = s.pickup and settings.global["f3d-detail-interval"].value or INTERVAL
  if r <= 0 then
    s.gi_r = 0
    s.gi_scan_tick = nil
    return
  end
  if not rate.due("gi", interval) then
    return
  end
  local surface = world.surface()
  local si = surface.index
  -- (event_gate_exact: looked at every time; an unchanged list waits for the gate's safety round to go again.)
  local exact = perf.on("event_gate") and perf.on("event_gate_exact")
  local hush = exact and not s.pickup and not s.gi_dirty and s.gi_scan_tick ~= nil and s.gi_si == si
    and sent_lists[s] ~= nil and game.tick - sent_lists[s].tick < SAFETY_TICKS
  if perf.gate_waits() and not s.pickup and not s.gi_dirty and s.gi_scan_tick
      and s.gi_si == si and s.gi_r == r and game.tick - s.gi_scan_tick < SAFETY_TICKS then
    local dx, dy = f.x - (s.gi_x or f.x), f.y - (s.gi_y or f.y)
    if dx * dx + dy * dy <= MOVE_THRESHOLD * MOVE_THRESHOLD then
      M.counts.skips = M.counts.skips + 1
      return
    end
  end
  s.gi_dirty = nil
  s.gi_scan_tick = game.tick
  s.gi_x, s.gi_y, s.gi_r, s.gi_si = f.x, f.y, r, si
  M.counts.scans = M.counts.scans + 1
  local flat, read = collect(surface, f, r)
  rate.read("gi", read)
  if exact then
    if hush and same_list(flat, sent_lists[s].list) then
      return
    end
    sent_lists[s] = { list = flat, tick = game.tick }
  else
    sent_lists[s] = nil
  end
  send(flat)
end

return M
