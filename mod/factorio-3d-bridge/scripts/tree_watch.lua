-- Trees change without an event: pollution takes their leaves and greys them, fire too. For a client whose
-- hello says `tv` this looks, a slice at a time, whether the trees of the chunks it has still are as it was told
-- (tree_looks.lua's sums of a chunk). Where they aren't it says so in one small message, `tv`: the bands of the chunk
-- that changed and the trees in them that aren't whole. The chunk's change count goes up with it, so no older copy of the
-- chunk is taken for right; the client keeps the message with its copy, as any other change.
--
-- Every subscribed chunk gets its turn: one look for the nearest (nine by nine), one for all the others, in rounds.
-- A chunk is read when its air hurts trees or some of its trees aren't whole, and then rests for AGAIN ticks; and
-- once, whatever its air and its rest, when the client drew it from a copy it had kept (`same`) or when it has burnt. While a chunk
-- burns it is left: the client chars and strips the trees under the fires itself, and is told of all its trees
-- when the fire is out, changed or not, since what it drew until then was its own reckoning.
--
-- A look costs the same however many trees there are, asks the work budget and the rate level first (rate.lua
-- `trees`, which puts several clients' looks on different ticks) and waits while the client is still being sent its
-- chunks. At most one chunk's trees go out every GAP ticks. Changes storage.f3d only from on_tick, by what is in
-- storage and in the game, so it is safe in multiplayer.

local transport = require("scripts.transport")
local world = require("scripts.world")
local tree_looks = require("scripts.tree_looks")
local budget = require("scripts.budget")
local rate = require("scripts.rate")
local teams = require("scripts.map_teams")
local tracker = require("scripts.tracker")

local M = {}

local CHUNK = 32
local EVERY = 15        -- ticks between looks at rate level 0
local LOOK_TREES = 64   -- about so many trees a look
local GAP = 120         -- ticks between two messages: at most 1,800 an hour
local AGAIN = 7200      -- ticks a chunk that was read rests (Factorio's trees sicken over many minutes)
local MESSAGE_TREES = 400
local NEAR = 81         -- chunks
local NEAR_SKIP, FAR_SKIP = 16, 48 -- chunks without anything to look at passed over in one look
local BUSY = 8          -- chunks still waiting to be sent: not now
local SHARE = 0.2       -- of the tick's budget
-- Trees read a budget unit (a record is two units, a dozen reads and its text; this is four reads).
local TREES_PER_UNIT = 3
local CHUNKS_PER_UNIT = 8 -- passed over: a read of the pollution, seldom a search for a fire
local PRICE = 3 + math.ceil(LOOK_TREES / TREES_PER_UNIT)
-- Factorio's default for map_settings.pollution.min_pollution_to_damage_trees.
local DEFAULT_DAMAGE = 60

-- The fires that burn on trees: those with a tree_dying_factor. From prototypes alone.
local fire_names
local function tree_fires()
  if not fire_names then
    fire_names = {}
    for name, p in pairs(prototypes.get_entity_filtered({ { filter = "type", type = "fire" } })) do
      local ok, factor = pcall(function() return p.tree_dying_factor end)
      if ok and factor and factor > 0 then
        fire_names[#fire_names + 1] = name
      end
    end
    table.sort(fire_names)
  end
  return fire_names
end

-- From how much pollution on a chunk's trees are read: nil on a surface without the kind that hurts trees.
local function damage_from(surface)
  local okt, kind = pcall(function() return surface.pollutant_type and surface.pollutant_type.name end)
  if okt and kind ~= nil and kind ~= "pollution" then
    return nil
  end
  local ok, v = pcall(function() return game.map_settings.pollution.min_pollution_to_damage_trees end)
  return ok and tonumber(v) or DEFAULT_DAMAGE
end

local function polluted(surface, c, from)
  if not from then
    return false
  end
  local ok, v = pcall(surface.get_pollution, { c[1] * CHUNK + 16, c[2] * CHUNK + 16 })
  return ok and (v or 0) >= from
end

local function area_of(c)
  return { { c[1] * CHUNK, c[2] * CHUNK }, { (c[1] + 1) * CHUNK, (c[2] + 1) * CHUNK } }
end

local function burning(s, surface, c)
  local names = tree_fires()
  if #names == 0 or not (s.shots and s.shots.grounded) then
    return false
  end
  return surface.count_entities_filtered({ area = area_of(c), name = names, limit = 1 }) > 0
end

-- Whether the client has the chunk. One waiting to be read, or being read, is right soon anyway.
local function has_chunk(s, surface, k)
  local c = s.subs[k]
  return c and not s.queued[k] and not (s.snap and s.snap.k == k) and not (s.unc and s.unc[k]) and teams.sees(surface, c[1], c[2])
end

-- Whether the chunk's trees are to be read now.
local function wanted(s, surface, k, damage)
  if not has_chunk(s, surface, k) then
    return false
  end
  local c = s.subs[k]
  if burning(s, surface, c) then
    s.tree_ask = s.tree_ask or {}
    s.tree_ask[k] = 2
    return false
  end
  if s.tree_ask and s.tree_ask[k] then
    return true
  end
  if s.tree_rest and (s.tree_rest[k] or 0) > game.tick then
    return false
  end
  return tree_looks.told(s, surface.index, k) ~= nil or polluted(surface, c, damage)
end

-- The next chunk of the near round, nil when there is none among the next few; and how many were passed.
local function next_near(s, surface, damage)
  local n = s.order and math.min(#s.order, NEAR) or 0
  local most = math.min(NEAR_SKIP, n)
  for i = 1, most do
    local at = (s.tree_near or 0) % n + 1
    s.tree_near = at
    if wanted(s, surface, s.order[at], damage) then
      return s.order[at], i
    end
  end
  return nil, most
end

-- What is noted of chunks the client no longer has, and rests that are over. (2: it burnt, and the client's own
-- reckoning of it still waits for the game's word.)
local function forget(s)
  for k, why in pairs(s.tree_ask or {}) do
    if why ~= 2 and not s.subs[k] then
      s.tree_ask[k] = nil
    end
  end
  for k, tick in pairs(s.tree_rest or {}) do
    if tick <= game.tick or not s.subs[k] then
      s.tree_rest[k] = nil
    end
  end
end

-- The next of all of them. s.tree_far is the one whose turn is next (tree_looks.dropping moves it on when that one leaves
-- the square, so a round goes on however the player moves; what comes into the square is at the end).
local function next_far(s, surface, damage)
  for i = 1, FAR_SKIP do
    local k = s.tree_far
    if not k or not s.subs[k] then
      k = next(s.subs)
    end
    if not k then
      return nil, i
    end
    s.tree_far = next(s.subs, k)
    if not s.tree_far then
      forget(s)
    end
    if wanted(s, surface, k, damage) then
      return k, i
    end
    if not s.tree_far then
      return nil, i
    end
  end
  return nil, FAR_SKIP
end

local function begin(s, surface)
  local damage = damage_from(surface)
  s.tree_turn = not s.tree_turn
  local k, passed, more = nil, 0, 0
  if s.tree_turn then
    k, passed = next_near(s, surface, damage)
  end
  if not k then
    k, more = next_far(s, surface, damage)
  end
  budget.spend(2 + math.ceil((passed + more) / CHUNKS_PER_UNIT), "trees")
  if not k then
    return nil
  end
  local c = s.subs[k]
  local n = surface.count_entities_filtered({ type = "tree", area = area_of(c) })
  local bands = tree_looks.BANDS -- read in one look: 8, 4, 2 or 1
  while bands > 1 and n * bands > LOOK_TREES * tree_looks.BANDS do
    bands = bands / 2
  end
  return { k = k, cx = c[1], cy = c[2], si = surface.index, bands = bands, at = 0, sums = {}, l = {},
    all = s.tree_ask and s.tree_ask[k] == 2 or nil }
end

-- The job's next bands; whether they were the last.
local function read_bands(surface, job)
  local h = CHUNK / tree_looks.BANDS
  local x0, y0 = job.cx * CHUNK, job.cy * CHUNK + job.at * h
  local y1 = y0 + job.bands * h
  local trees = surface.find_entities_filtered({ type = "tree", area = { { x0, y0 }, { x0 + CHUNK, y1 } } })
  local l = job.l
  for _, tree in pairs(trees) do
    local p = tree.position
    if p.x >= x0 and p.x < x0 + CHUNK and p.y >= y0 and p.y < y1 then
      local state = tree_looks.state(tree) or 0
      if state ~= 0 then
        local fx, fy = world.fixed(p.x), world.fixed(p.y)
        tree_looks.add(job.sums, state, fx, fy)
        l[#l + 1] = fx % 8192
        l[#l + 1] = fy % 8192
        l[#l + 1] = state
      end
    end
  end
  budget.spend(3 + math.ceil(#trees / TREES_PER_UNIT), "trees")
  job.at = job.at + job.bands
  return job.at >= tree_looks.BANDS
end

-- The trees of the bands in `bits` that aren't whole, a message for as many bands as MESSAGE_TREES allows.
local function send(job, bits)
  local of = {}
  for i = 1, #job.l, 3 do
    local band = math.floor(job.l[i + 1] / (8192 / tree_looks.BANDS)) + 1
    of[band] = of[band] or {}
    local l = of[band]
    l[#l + 1], l[#l + 2], l[#l + 3] = job.l[i], job.l[i + 1], job.l[i + 2]
  end
  local b, l = 0, {}
  for band = 1, tree_looks.BANDS do
    if bit32.btest(bits, 2 ^ (band - 1)) then
      local more = of[band] or {}
      if b ~= 0 and #l + #more > MESSAGE_TREES * 3 then
        transport.send_reliable({ t = "tv", cx = job.cx, cy = job.cy, b = b, l = l }, job.k)
        b, l = 0, {}
      end
      b = b + 2 ^ (band - 1)
      for i = 1, #more do
        l[#l + 1] = more[i]
      end
    end
  end
  transport.send_reliable({ t = "tv", cx = job.cx, cy = job.cy, b = b, l = l }, job.k)
end

local function finish(s, job)
  if s.tree_ask then
    s.tree_ask[job.k] = nil
  end
  s.tree_rest = s.tree_rest or {}
  s.tree_rest[job.k] = game.tick + AGAIN
  local bits = tree_looks.differing(job.sums, tree_looks.told(s, job.si, job.k))
  if bits ~= 0 then
    -- (What was sent of the chunk is as current as before, with this.)
    local sent, old = s.sent and s.sent[job.k], world.rev(job.si, job.k)
    local new = world.bump_chunk(job.si, job.k)
    if sent and sent.rv == old then
      sent.rv = new
    end
    tree_looks.tell(s, job.si, job.k, job.sums)
  end
  if bits ~= 0 or job.all then
    send(job, job.all and 2 ^ tree_looks.BANDS - 1 or bits)
    s.tree_next = game.tick + GAP
  end
end

function M.tick()
  local s = storage.f3d
  if not (s.client and s.client.tv) or not s.subs or not rate.due("trees", EVERY) then
    return
  end
  if world.queue_length() > BUSY or game.tick < (s.tree_next or 0) or not budget.can(PRICE, "trees", SHARE) then
    return
  end
  local surface = world.surface()
  local job = s.tree_job
  if job and (job.si ~= surface.index or not has_chunk(s, surface, job.k)) then
    job = nil
  end
  if not job then
    s.tree_job = begin(s, surface)
    return -- (its trees from the next look on)
  end
  if read_bands(surface, job) then
    s.tree_job = nil
    finish(s, job)
  end
end

tracker.remove_listeners[#tracker.remove_listeners + 1] = tree_looks.gone

return M
