-- Which machines near the focus are frozen (`fz`; Aquilo, and any planet whose things need heating).
--
-- For a client whose hello says `fzc`: cell by cell, a cell being a chunk's 32 x 32 tiles. Every tick cells are looked
-- through, nearest the focus first, until about READS things that can freeze were read; one that holds more goes on
-- next tick. So a big base is read whole, however many warm pipes stand between the frozen machines, and no tick pays
-- for all of it. A cell is told when what is frozen in it changed, and again every AGAIN ticks, as `fz` may get lost; one
-- that thawed by an empty list, EMPTIES times. Three empty lists of the whole (no cx, cy) come first, on a new
-- surface and after a handshake: they clear what the client may still hold.
-- For any other client: M.all, the whole list in one message, once a second, of the first MOST things found.
--
-- storage.f3d.frost = { si = surface, on = whether its things need heating, clear = empty whole lists still to send,
-- cells = {{cx, cy}, ...} left in this round, at = how many of them are done, cell = one not read to its end, next = the
-- next round's tick, sent = {["cx,cy"] = {h = its list as one number, t = the tick, left = empty lists to come}} }.

local transport = require("scripts.transport")
local budget = require("scripts.budget")
local perf = require("scripts.perf")
local rate = require("scripts.rate")
local teams = require("scripts.map_teams")

local M = {}

M.counts = { reads = 0, most = 0, searches = 0 } -- things read, the most in a tick, cells searched (tests)

local CELL = 32
local READS = 400    -- things that can freeze read in a tick
local SEARCHES = 12  -- cells searched in a tick
local ROUND = 60
local AGAIN = 240
local EMPTIES = 3
local CLEARS = 3
local MOST = 2000    -- M.all's
local PRICE = 30     -- work units, a tick with READS read
local SHARE = 0.25
M.READS = READS

-- Names of entities that freeze without heat (prototype heating_energy > 0).
local freezers
local function read_heating_energy(proto)
  return proto.heating_energy
end
local function freezing_names()
  if not freezers then
    freezers = {}
    for name, proto in pairs(prototypes.entity) do
      local ok, e = pcall(read_heating_energy, proto)
      if ok and type(e) == "number" and e > 0 then
        freezers[#freezers + 1] = name
      end
    end
  end
  return freezers
end

local function read_needs_heat(surface)
  return surface.planet and surface.planet.prototype.entities_require_heating
end

-- (A platform has no planet: nothing freezes there.)
local function needs_heat(surface)
  local ok, need = pcall(read_needs_heat, surface)
  return not ok or need == true
end

local function read_frozen(e)
  return e.frozen
end

-- The units of all frozen things near the focus, in one go.
function M.all(surface, f)
  local out = {}
  if perf.on("event_gate") and not needs_heat(surface) then
    return out
  end
  local names = freezing_names()
  if #names == 0 then
    return out
  end
  local found = surface.find_entities_filtered({ area = { { f.x - f.r, f.y - f.r }, { f.x + f.r, f.y + f.r } },
    name = names, limit = MOST })
  for _, e in pairs(teams.only(found, true)) do
    local ok, cold = pcall(read_frozen, e)
    if ok and cold and e.unit_number then
      out[#out + 1] = e.unit_number
    end
  end
  return out
end

---------------------------------------------------------------------------------------------
-- Cell by cell

-- The cells the focus square reaches, nearest first.
local function cells_round(f)
  local out = {}
  local mx, my = f.x / CELL - 0.5, f.y / CELL - 0.5
  for cy = math.floor((f.y - f.r) / CELL), math.floor((f.y + f.r) / CELL) do
    for cx = math.floor((f.x - f.r) / CELL), math.floor((f.x + f.r) / CELL) do
      out[#out + 1] = { cx, cy, (cx - mx) ^ 2 + (cy - my) ^ 2 }
    end
  end
  table.sort(out, function(a, b)
    if a[3] ~= b[3] then
      return a[3] < b[3]
    elseif a[2] ~= b[2] then
      return a[2] < b[2]
    end
    return a[1] < b[1]
  end)
  return out
end

local function search(surface, cx, cy)
  M.counts.searches = M.counts.searches + 1
  local found = surface.find_entities_filtered({ area = { { cx * CELL, cy * CELL }, { (cx + 1) * CELL, (cy + 1) * CELL } },
    name = freezing_names() })
  -- (The exact view: what follows from it is in storage.)
  return { cx = cx, cy = cy, found = teams.only(found), at = 1, l = {}, h = 7 }
end

-- Reads on in a cell, at most `most` things; how many it read.
local function read_on(cell, most)
  local found, l = cell.found, cell.l
  local first = cell.at
  local last = math.min(#found, first + most - 1)
  for i = first, last do
    local e = found[i]
    if e.valid then
      local ok, cold = pcall(read_frozen, e)
      local unit = ok and cold and e.unit_number
      if unit then
        -- (One reaching over the edge is its middle's cell's.)
        local p = e.position
        if math.floor(p.x / CELL) == cell.cx and math.floor(p.y / CELL) == cell.cy then
          l[#l + 1] = unit
          cell.h = (cell.h * 31 + unit) % 2147483647
        end
      end
    end
  end
  cell.at = last + 1
  return last - first + 1
end

-- A cell read to its end: told if the client doesn't have it so, or its last telling is long ago.
local function tell(fr, cell)
  local k = cell.cx .. "," .. cell.cy
  local was, now = fr.sent[k], game.tick
  if #cell.l > 0 then
    if was and was.h == cell.h and now - was.t < AGAIN then
      return
    end
    fr.sent[k] = { h = cell.h, t = now }
  elseif was then
    local left = (was.left or EMPTIES) - 1
    fr.sent[k] = left > 0 and { h = 0, t = now, left = left } or nil
  else
    return -- (nothing frozen there, and the client was never told of any)
  end
  transport.send_now({ t = "fz", cx = cell.cx, cy = cell.cy, l = cell.l })
end

-- Every tick for a client that says `fzc`.
function M.tick(surface, f)
  local s, now = storage.f3d, game.tick
  local fr = s.frost
  if not fr or fr.si ~= surface.index then
    fr = { si = surface.index, on = needs_heat(surface), clear = CLEARS, next = now, sent = {} }
    s.frost = fr
  end
  if fr.clear > 0 then
    fr.clear = fr.clear - 1
    transport.send_now({ t = "fz", l = {} })
    return
  end
  if not fr.on and perf.on("event_gate") or #freezing_names() == 0 then
    return
  end
  if not fr.cells then
    if now < fr.next then
      return
    end
    fr.cells, fr.at = cells_round(f), 0
    fr.next = now + rate.period("life", ROUND)
  end
  if not budget.can(PRICE, "frozen", SHARE) then
    return
  end
  local reads, searches = 0, 0
  while reads < READS do
    local cell = fr.cell
    if not cell then
      local c = fr.cells[fr.at + 1]
      if not c then
        fr.cells = nil
        break
      elseif searches >= SEARCHES then
        break
      end
      searches = searches + 1
      fr.at = fr.at + 1
      cell = search(surface, c[1], c[2])
    end
    reads = reads + read_on(cell, READS - reads)
    if cell.at > #cell.found then
      fr.cell = nil
      tell(fr, cell)
    else
      fr.cell = cell
    end
  end
  M.counts.reads = M.counts.reads + reads
  M.counts.most = math.max(M.counts.most, reads)
  budget.spend(math.ceil(PRICE * (reads / READS + searches / SEARCHES) / 2), "frozen")
end

-- A new handshake: the client starts anew.
function M.reset()
  storage.f3d.frost = nil
end

return M
