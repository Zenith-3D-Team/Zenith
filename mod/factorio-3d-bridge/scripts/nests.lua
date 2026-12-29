-- Nests and worms a force has not seen yet (docs/decisions/NESTS-NOT-SEEN.md). Biters settle on ground you have
-- explored but do not see just then; Factorio's map shows the new nest once its chunk is charted again. So each one
-- built out of a force's sight is put on that force's list and its clients are not told of it. It comes off, and is
-- sent like something just built, once the force sees its chunk or Factorio charts it. With one team too.
--
-- storage.f3d_nests[force name] = { u = {[unit number] = entity}, n = how many, q = {{si, cx, cy, l = {unit number,
-- ...}}, ...} (chunks with some), c = {[surface index] = {[chunk] = its place in q}}, at = the chunk last looked at }.
-- A list starts empty, so what was built before is all shown. A force has one once it has had a client.
--
-- Multiplayer: what goes on a list or off it is decided from the game as it is, in code every peer runs.

local perf = require("scripts.perf")

local M = {}

-- What was done, since loading (tests).
M.counts = { hidden = 0, shown = 0 }

local CHUNK = 32
local HALF = 32768         -- chunk coordinates' offset in a key made of one number
local MOST = 8192          -- nests kept for a force: any more are shown at once
local LOOKS_PER_TICK = 8   -- chunks looked at a tick, at most
local ROUND = 15           -- ticks in which all are looked at, while there are few enough
local TYPES = { ["unit-spawner"] = true, turret = true }

-- From map_teams.lua (M.init): force_of(state), a client's force; sees(surface, cx, cy), whether the client's force
-- sees the chunk now; nobodys(entity), whether it is no player's: not the client's force's nor another team's. From
-- session.lua: first_state(), serve(state, fn, ...). From tracker.lua: built(entity), tells the client of it.
local ctx = {}

function M.init(opts)
  for k, v in pairs(opts) do
    ctx[k] = v
  end
end

local function key(cx, cy)
  return (cx + HALF) * 65536 + cy + HALF
end

local function chunk_of(p)
  return math.floor(p.x / CHUNK), math.floor(p.y / CHUNK)
end

-- fn(state) for each client.
local function each_state(fn)
  fn(ctx.first_state())
  for _, state in pairs(storage.f3d_extra or {}) do
    fn(state)
  end
end

---------------------------------------------------------------------------------------------
-- What the client is not told of

local own = { tick = -1 } -- the client's force's name, read once a tick

-- The client's force's list, nil with nothing on it.
local function hiding()
  local all, s = storage.f3d_nests, storage.f3d
  if not all then
    return nil
  end
  if own.tick ~= game.tick or own.state ~= s then
    own.tick, own.state, own.name = game.tick, s, ctx.force_of(s).name
  end
  local b = all[own.name]
  return b and b.n > 0 and perf.on("nests_seen") and b or nil
end

-- Whether the client's force has not seen this (valid) entity yet.
function M.hides(e)
  local b = hiding()
  return b ~= nil and b.u[e.unit_number] ~= nil
end

-- For a loop over many entities: nil with nothing hidden, else hidden(entity).
function M.filter()
  local b = hiding()
  if not b then
    return nil
  end
  local units = b.u
  return function(e)
    return units[e.unit_number] ~= nil
  end
end

-- For what is made a chunk at a time: the hidden ones by unit number when some stand in the chunk or beside it (a nest
-- reaches over the edge), else nil. Costs no call to the game.
function M.near(si, cx, cy)
  local b = hiding()
  local on = b and b.c[si]
  if on then
    for y = cy - 1, cy + 1 do
      for x = cx - 1, cx + 1 do
        if on[key(x, y)] then
          return b.u
        end
      end
    end
  end
  return nil
end

---------------------------------------------------------------------------------------------
-- On the list and off it

-- (Served as a client of the force `name`.) Puts a nest on its list, unless the force sees the chunk.
local function note(entity, name)
  local b = storage.f3d_nests[name]
  local surface = entity.surface
  local cx, cy = chunk_of(entity.position)
  if b.n >= MOST or not ctx.nobodys(entity) or ctx.sees(surface, cx, cy) then
    return
  end
  local si, unit = surface.index, entity.unit_number
  b.c[si] = b.c[si] or {}
  local k = key(cx, cy)
  local at = b.c[si][k]
  if not at then
    at = #b.q + 1
    b.q[at], b.c[si][k] = { si, cx, cy, l = {} }, at
  end
  local list = b.q[at].l
  list[#list + 1] = unit
  b.u[unit], b.n = entity, b.n + 1
  M.counts.hidden = M.counts.hidden + 1
end

-- Takes a chunk (its place in b.q) off the list. Its nests, those still standing.
local function take(b, at)
  local rec, out = b.q[at], {}
  local on, last = b.c[rec[1]], b.q[#b.q]
  b.q[at] = last
  b.c[last[1]][key(last[2], last[3])] = at
  b.q[#b.q] = nil
  on[key(rec[2], rec[3])] = nil
  if next(on) == nil then
    b.c[rec[1]] = nil
  end
  for _, unit in ipairs(rec.l) do
    local e = b.u[unit]
    b.u[unit], b.n = nil, b.n - 1
    if e and e.valid then
      out[#out + 1] = e
    end
  end
  return out
end

-- Shows a chunk's nests to each client of the force.
local function show(b, name, at)
  local list = take(b, at)
  M.counts.shown = M.counts.shown + #list
  each_state(function(state)
    if ctx.force_of(state).name == name then
      for _, e in ipairs(list) do
        ctx.serve(state, ctx.built, e)
      end
    end
  end)
end

-- (tracker.lua, for each client in turn) Something was built with an event: whether this client is not told of it.
function M.built(entity)
  local all = storage.f3d_nests
  if not (all and entity and entity.valid and TYPES[entity.type] and entity.unit_number and perf.on("nests_seen")) then
    return false
  end
  if storage.f3d == ctx.first_state() then -- (the first client's turn: once for every force)
    local states = {}
    each_state(function(state)
      states[ctx.force_of(state).name] = state
    end)
    for name in pairs(all) do
      if not game.forces[name] then
        all[name] = nil
      else
        -- (A force whose clients have all left goes on not knowing what it has not seen.)
        ctx.serve(states[name] or { team_force = name }, note, entity, name)
      end
    end
  end
  return M.hides(entity)
end

-- Whether any force has something on its list.
function M.any()
  for _, b in pairs(storage.f3d_nests or {}) do
    if b.n > 0 then
      return true
    end
  end
  return false
end

-- Factorio charted a chunk that is on the client's chart.
function M.charted(si, cx, cy)
  local b = hiding()
  local at = b and b.c[si] and b.c[si][key(cx, cy)]
  if at then
    show(b, own.name, at)
  end
end

-- Whether the client has something to be shown in a chunk (for what costs more to find out).
function M.holds(si, cx, cy)
  local b = hiding()
  return b ~= nil and b.c[si] ~= nil and b.c[si][key(cx, cy)] ~= nil
end

-- A force with no client now charted a chunk: nothing to tell, only off its list.
function M.charted_away(name, si, cx, cy)
  local b = storage.f3d_nests and storage.f3d_nests[name]
  local at = b and b.c[si] and b.c[si][key(cx, cy)]
  if not at or storage.f3d ~= ctx.first_state() then
    return
  end
  local here = false
  each_state(function(state)
    here = here or ctx.force_of(state).name == name
  end)
  if not here then
    take(b, at)
  end
end

-- The ground `reach` chunks round a character, which it reveals.
function M.round(si, p, reach)
  local b = hiding()
  if not (b and b.c[si]) then
    return
  end
  local cx, cy = chunk_of(p)
  for y = cy - reach, cy + reach do
    for x = cx - reach, cx + reach do
      M.charted(si, x, y)
    end
  end
end

-- One chunk looked at again: gone from the list once seen, or with nothing left standing there.
local function look(b, name, at)
  local rec = b.q[at]
  local surface = game.get_surface(rec[1])
  if surface and surface.valid then
    local stands = false
    for _, unit in ipairs(rec.l) do
      local e = b.u[unit] -- (on two chunks' lists when moved and raised as built again: taken off with the first)
      stands = stands or (e ~= nil and e.valid)
    end
    if stands and not ctx.sees(surface, rec[2], rec[3]) then
      return false
    end
  end
  show(b, name, at)
  return true
end

-- Every tick for each client: the chunks on the list looked at in turn (a radar, a roboport, a friend's sight).
function M.tick()
  local on = perf.on("nests_seen")
  local name = ctx.force_of(storage.f3d).name
  local all = storage.f3d_nests
  if on and not (all and all[name]) then
    storage.f3d_nests = all or {}
    storage.f3d_nests[name] = { u = {}, n = 0, q = {}, c = {}, at = 0 }
    return
  end
  local b = all and all[name]
  local n, tick = b and #b.q or 0, game.tick
  if n == 0 or b.tick == tick then -- (another client of the force had its turn this tick)
    return
  end
  b.tick = tick
  if not on then
    for at = n, math.max(1, n - LOOKS_PER_TICK + 1), -1 do
      show(b, name, at)
    end
    return
  end
  for _ = 1, math.min(LOOKS_PER_TICK, math.floor((tick + 1) * n / ROUND) - math.floor(tick * n / ROUND)) do
    if #b.q == 0 then
      return
    end
    b.at = b.at % #b.q + 1
    if look(b, name, b.at) then
      b.at = b.at - 1 -- (another has taken its place)
    end
  end
end

---------------------------------------------------------------------------------------------
-- Chunks, surfaces and forces that go

function M.forget_chunk(si, cx, cy)
  for _, b in pairs(storage.f3d_nests or {}) do
    local at = b.c[si] and b.c[si][key(cx, cy)]
    if at then
      take(b, at)
    end
  end
end

function M.forget_surface(si)
  for _, b in pairs(storage.f3d_nests or {}) do
    for at = #b.q, 1, -1 do
      if b.q[at][1] == si then
        take(b, at)
      end
    end
  end
end

function M.forget_force(name)
  if storage.f3d_nests then
    storage.f3d_nests[name] = nil
  end
end

-- Everything forgotten (a new game's storage).
function M.reset()
  own = { tick = -1 }
end

return M
