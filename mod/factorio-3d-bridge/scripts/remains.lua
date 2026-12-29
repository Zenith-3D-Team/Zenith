-- Tree stumps and dead enemies: what lies on the ground of a chunk, for a client that comes later than it fell (a
-- stump comes this way in view too: the client can't tell where Factorio leaves one).
--
-- They are corpses, which chunk snapshots leave out, and they lie by the thousand after a war, so they go in a message of
-- their own, `crp`: a chunk's, at most CAP of them, after its snapshot, and again when they changed. They go without an
-- event (Factorio takes them away after 15 minutes, or when something is built over them): the chunk's turn in the
-- slow look (world.lua look_unseen) sees it. No registrations.
--
-- A full chunk is some 1,500 reads of the game, so a look is a job in slices (step): the chunk's remains are found in one
-- call, then read SLICE at a time, SLICES a tick at most and one chunk at a time, from a share of the work budget of its own:
-- at most about 400 reads a tick for each client. The message is written as text (as `dec` is), and a chunk just told
-- waits AGAIN ticks and one more for each of its rows before it is looked at again: a wood burning down is told once in one to five
-- seconds, not at each tree.
--
-- For a client whose hello says `cx`, with the map setting f3d-corpses-streamed on (turned off: what was told is taken back).
-- A chunk that leaves the client's square is forgotten on both sides: the client lets its remains go, and is told them again
-- as the chunk comes back.
-- storage.f3d.crp: what each chunk's last `crp` held, as one number ("cx,cy" -> sum; 0: told that nothing lies there;
-- UNSURE: lost on the way or left behind, to be told again whatever it is; nil: never told of anything); crp_due: the chunks to
-- look at and when; crp_q: the same by time (queue below); crp_wait: not before; crp_job: the look under way; crp_on: whether
-- they are sent at all. Written from events and on_tick only.

local registry = require("scripts.registry")
local transport = require("scripts.transport")
local budget = require("scripts.budget")

local M = {}

M.CAP = 256            -- a chunk's at most: about a quarter of a dense forest's stumps
local FIELDS = 6
local UNSURE = -1
local FIND_PRICE = 3   -- work units the search costs (most chunks hold nothing)
local PER_UNIT = 4     -- remains read for one work unit (six reads each; a chunk's tiles are ten a unit, two reads each)
local SLICE = 32       -- remains a slice
local SLICES = 2       -- slices a tick at most
local SHARE = 0.2      -- of the tick's budget
local STUMP_WAIT = 15  -- ticks from a tree's going to the look at its chunk
local ENEMY_WAIT = 300 -- from an enemy's death: the client laid its own already where it saw it
local AGAIN = 60
local TAKEN_BACK = 16  -- chunks told empty a tick once the setting is off
local CHUNK = 32

local function wanted(s)
  if not (s.client and s.client.cx) then
    return false
  end
  local ok, v = pcall(function() return settings.global["f3d-corpses-streamed"].value end)
  return not ok or v ~= false
end

local function read_variation(e)
  return e.graphics_variation
end

-- An empty list says why it is one (`off`): 0 nothing lies there, 1 the setting is off.
local function tell(cx, cy, flat, off)
  local mark = #flat == 0 and ',"off":' .. (off and 1 or 0) or ""
  transport.send_reliable_text("crp", ',"cx":' .. cx .. ',"cy":' .. cy .. ',"l":[' .. table.concat(flat, ",") .. "]" .. mark)
end

-- The chunks of crp_due in the order their time comes (those of one tick in the order they were asked in: nearest first while
-- chunks stream), so that finding the next one costs the same for ten thousand as for one. crp_due alone says what is due;
-- here a chunk may stand more than once, and what no longer fits crp_due is passed over.
--   n: chunks in crp_due; ready[h to t]: those whose time has come by tick `upto`; at[tick]: those of a later one.
local function put(q, k, at)
  if at <= q.upto then
    q.t = q.t + 1
    q.ready[q.t] = k
  else
    local list = q.at[at]
    if not list then
      list = {}
      q.at[at] = list
    end
    list[#list + 1] = k
  end
end

local function queue(s)
  local q = s.crp_q
  if not q then
    q = { n = 0, ready = {}, h = 1, t = 0, at = {}, upto = game.tick }
    s.crp_q = q
    s.crp_due = s.crp_due or {}
    for k, at in pairs(s.crp_due) do -- (a save from before the queue)
      q.n = q.n + 1
      put(q, k, at)
    end
  end
  return q
end

local function set_due(s, k, at)
  local q = queue(s)
  if not s.crp_due[k] then
    q.n = q.n + 1
  end
  s.crp_due[k] = at
  put(q, k, at)
end

local function clear_due(s, k)
  if s.crp_due and s.crp_due[k] then
    local q = queue(s)
    s.crp_due[k] = nil
    q.n = q.n - 1
    if q.n == 0 then
      s.crp_due, s.crp_q = nil, nil -- (and with them what is left of chunks no longer due)
    end
  end
end

-- The first chunk whose time has come, nil for none.
local function next_due(s)
  if not s.crp_due then
    return nil
  end
  local q, tick = queue(s), game.tick
  while q.upto < tick do
    q.upto = q.upto + 1
    for _, k in ipairs(q.at[q.upto] or {}) do
      if s.crp_due[k] == q.upto then
        put(q, k, q.upto)
      end
    end
    q.at[q.upto] = nil
  end
  while q.h <= q.t do
    local k = q.ready[q.h]
    local at = s.crp_due[k]
    if at and at <= tick then
      return k
    end
    q.ready[q.h] = nil
    q.h = q.h + 1
  end
  q.h, q.t = 1, 0
  return nil
end

-- A chunk is to be looked at, from tick `at` on (nil: now), later when it was told a moment ago.
function M.ask(k, at)
  local s = storage.f3d
  if not (s.client and s.client.cx) then
    return
  end
  at = at or game.tick
  local wait = s.crp_wait and s.crp_wait[k]
  if wait then
    at = math.max(at, wait)
  end
  local due = s.crp_due and s.crp_due[k]
  if not due or at < due then
    set_due(s, k, at)
  end
end

-- (world.lua drop_sub) The chunk leaves the client's square: forgotten here as there, but that something was told of it is
-- still known, so that a list still under way as it left is set right on its return, should nothing lie there any more.
function M.dropping(s, k)
  clear_due(s, k)
  if s.crp_wait then
    s.crp_wait[k] = nil
  end
  if s.crp_job and s.crp_job.k == k then
    s.crp_job = nil
  end
  if s.crp and s.crp[k] then
    s.crp[k] = s.crp[k] ~= 0 and UNSURE or nil
  end
end

-- Messages were lost, nobody knows which: what any chunk was told may not have arrived.
function M.unsure()
  local crp = storage.f3d.crp
  for k in pairs(crp or {}) do
    crp[k] = UNSURE
  end
end

-- Messages were lost, and the chunk is sent again: its remains too, whatever they are.
function M.lost(k)
  local s = storage.f3d
  if s.crp and s.crp[k] then
    s.crp[k] = UNSURE
    if s.crp_wait then
      s.crp_wait[k] = nil
    end
    if s.subs[k] then -- (one out of the square is told as it comes back)
      M.ask(k)
    end
  end
end

-- An entity is about to go (tracker.lua): one that leaves remains has its chunk looked at soon.
function M.going(entity)
  local s = storage.f3d
  if not (s.client and s.client.cx and entity and entity.valid) then
    return
  end
  local kind = registry.leaves_corpse(entity.name)
  if not kind or entity.surface.index ~= s.surface_index then
    return
  end
  local p = entity.position
  local k = math.floor(p.x / CHUNK) .. "," .. math.floor(p.y / CHUNK)
  if s.subs[k] then
    M.ask(k, game.tick + (kind == "tree" and STUMP_WAIT or ENEMY_WAIT))
  end
end

-- Something was built: Factorio took away what lay under it, with no event. Its chunks, if the client was told of any there.
function M.built(entity)
  local s = storage.f3d
  if not s.crp or next(s.crp) == nil or entity.surface.index ~= s.surface_index then
    return
  end
  local lt, rb = entity.bounding_box.left_top, entity.bounding_box.right_bottom
  for cy = math.floor(lt.y / CHUNK), math.floor(rb.y / CHUNK) do
    for cx = math.floor(lt.x / CHUNK), math.floor(rb.x / CHUNK) do
      local k = cx .. "," .. cy
      if (s.crp[k] or 0) ~= 0 and s.subs[k] then
        M.ask(k, game.tick + STUMP_WAIT)
      end
    end
  end
end

local function done(s, job)
  local sum = #job.flat > 0 and job.sum or 0
  local told = s.crp and s.crp[job.k]
  if (told or 0) == sum then
    return
  end
  s.crp = s.crp or {}
  s.crp[job.k] = sum
  s.crp_wait = s.crp_wait or {}
  s.crp_wait[job.k] = game.tick + AGAIN + math.floor(#job.flat / FIELDS)
  -- (Something fell while it was being read and asked for the next look already: that one waits like any other.)
  local due = s.crp_due and s.crp_due[job.k]
  if due and due < s.crp_wait[job.k] then
    set_due(s, job.k, s.crp_wait[job.k])
  end
  tell(job.cx, job.cy, job.flat)
end

-- One slice of the look under way; false when it is over.
local function step(s, job)
  local x0, y0 = job.cx * CHUNK, job.cy * CHUNK
  local flat, sum = job.flat, job.sum
  local n, last = #flat, math.min(job.i + SLICE, #job.found)
  for i = job.i + 1, last do
    local e = job.found[i]
    if e.valid then -- (one of an earlier tick may be gone)
      local p = e.position
      local x, y = math.floor(p.x * 256 + 0.5), math.floor(p.y * 256 + 0.5)
      -- (One whose box reaches in from beside belongs to the chunk its place is in.)
      if x >= x0 * 256 and x < (x0 + CHUNK) * 256 and y >= y0 * 256 and y < (y0 + CHUNK) * 256 then
        local name = e.name
        local id = registry.entity_id(name)
        local ok, v = pcall(read_variation, e)
        flat[n + 1], flat[n + 2], flat[n + 3], flat[n + 4] = id, registry.corpse_of(name), x, y
        flat[n + 5], flat[n + 6] = e.direction or 0, ok and tonumber(v) or 0
        n = n + FIELDS
        sum = (sum + id * 7919 + (x - x0 * 256) * 613 + (y - y0 * 256) * 97 + 1) % 2147483647
      end
    end
  end
  job.sum, job.i = sum, last
  if last < #job.found then
    return true
  end
  done(s, job)
  return false
end

-- Begins a look at chunk `c`: the job, or nil when nothing lies there or the client's force doesn't see it.
local function begin(surface, s, k, c, sees)
  local x0, y0 = c[1] * CHUNK, c[2] * CHUNK
  local names = registry.corpse_names()
  local found = #names > 0 and surface.find_entities_filtered({ area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } },
    type = "corpse", name = names, limit = M.CAP }) or {}
  budget.spend(FIND_PRICE, "remains")
  if not sees(surface, c[1], c[2]) then
    -- (Ground not explored is sent whole once it is, whatever lies there; a mark here would tell that something does.)
    if #found > 0 and not (s.unc and s.unc[k]) then
      s.tv = s.tv or {}
      s.tv[k] = true -- (map_teams.lua: the chunk is sent again once it is in sight, and this asked again)
    end
    return nil
  end
  local job = { k = k, cx = c[1], cy = c[2], si = surface.index, i = 0, found = found, flat = {}, sum = 0 }
  if #found == 0 then
    done(s, job)
    return nil
  end
  return job
end

local SLICE_PRICE = math.ceil(SLICE / PER_UNIT)

-- The setting or the client's wish changed: all asked for, or all taken back.
local function switched(s, now)
  if now then
    s.crp_on = true
    for _, k in ipairs(s.order or {}) do
      if s.subs[k] then
        M.ask(k)
      end
    end
    return
  end
  s.crp_job, s.crp_due, s.crp_q, s.crp_wait = nil, nil, nil, nil
  local n = 0
  for k, sum in pairs(s.crp or {}) do
    if n >= TAKEN_BACK then
      return -- (the rest next tick)
    end
    s.crp[k] = nil
    n = n + 1
    if sum ~= 0 then
      local cx, cy = string.match(k, "^(%-?%d+),(%-?%d+)$")
      tell(cx, cy, {}, true)
    end
  end
  s.crp, s.crp_on = nil, nil
end

-- From world.tick, after the chunks. `sees(surface, cx, cy)`: whether the client's force sees the chunk now.
function M.tick(surface, sees)
  local s = storage.f3d
  local now = wanted(s)
  if now ~= (s.crp_on == true) then
    switched(s, now)
  end
  if not now or not (s.crp_job or s.crp_due) then
    return
  end
  for _ = 1, SLICES do
    local job = s.crp_job
    if job and (job.si ~= surface.index or not s.subs[job.k]) then
      job, s.crp_job = nil, nil
    end
    if job then
      if not budget.can(SLICE_PRICE, "remains", SHARE) then
        return
      end
      budget.spend(SLICE_PRICE, "remains")
      if not step(s, job) then
        s.crp_job = nil
      end
    else
      local k = next_due(s)
      if not k or not budget.can(FIND_PRICE, "remains", SHARE) then
        return
      end
      clear_due(s, k)
      if s.crp_wait then
        s.crp_wait[k] = nil
      end
      local c = s.subs[k]
      if c then
        s.crp_job = begin(surface, s, k, c, sees)
      end
    end
  end
end

-- The client starts anew: nothing told.
function M.forget(s)
  s.crp, s.crp_due, s.crp_q, s.crp_wait, s.crp_job, s.crp_on = nil, nil, nil, nil, nil, nil
end

return M
