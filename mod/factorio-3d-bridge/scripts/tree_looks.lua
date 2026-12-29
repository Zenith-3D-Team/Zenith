-- How each tree looks in the game: its picture, its colour, and how far it has lost its leaves and gone
-- grey. One packed number a tree, `tv`, in its record's extras, for a client whose hello says `tv`
-- (docs/PROTOCOL.md):
--   variation, from 0   bits 0-4
--   colour, from 0      bits 5-12
--   leaves lost, 0-15   bits 13-16   (tree_stage_index as a share of its most: 15 is bare)
--   greyed, 0-15        bits 17-20   (tree_gray_stage_index, the same way)
--
-- Trees change without an event, so a chunk's change count (world.lua revs) alone does not say whether the copy a client
-- kept of it, in memory or on its disk, still has its trees right. storage.f3d.tree_sums[surface][chunk] does: for each
-- of the chunk's eight BANDS of four rows of tiles a number for all its trees that aren't whole, as the client has
-- them at the chunk's count, kept beside the count and as long (none: all are whole). When what is sent has other sums
-- the count goes up, so an older copy no longer matches; tree_watch.lua looks whether the trees still have them. It
-- changes only in on_tick (a chunk read, a look) and as a tree goes (events), from what the game has: the same on
-- every peer.

local M = {}

local MOST = 2147483648 -- a sum's range
M.BANDS = 8
local BAND = 8192 / M.BANDS -- (1/256 tile)

-- name -> { first index, most colours } or false for a tree without colours (dead trees have one
-- look a picture and no leaves). From prototypes and what is the same for all trees of a name.
local kinds = {}

local function read_kind(entity)
  local n = entity.prototype.tree_color_count or 0
  if n < 1 then
    return false
  end
  -- Whether the game counts from 0 or 1 shows in the last index: the number of colours, or one less.
  return { entity.tree_color_index_max - n + 1, n }
end

local function kind_of(entity)
  local name = entity.name
  local kind = kinds[name]
  if kind == nil then
    local ok, got = pcall(read_kind, entity)
    kind = ok and got or false
    kinds[name] = kind
  end
  return kind
end

local function share(index, first, last)
  if index <= first or last <= first then
    return 0
  end
  return math.min(15, math.floor((index - first) * 15 / (last - first) + 0.5))
end

-- (Only what isn't whole costs the reads of the `_max`.)
local function read_state(entity, first)
  local stage, grey = entity.tree_stage_index, entity.tree_gray_stage_index
  local state = 0
  if stage > first then
    state = share(stage, first, entity.tree_stage_index_max)
  end
  if grey > first then
    state = state + 16 * share(grey, first, entity.tree_gray_stage_index_max)
  end
  return state
end

local function read_look(entity, first)
  return math.max(0, math.min(31, (entity.graphics_variation or 1) - 1))
    + 32 * math.max(0, math.min(255, entity.tree_color_index - first))
end

-- Leaves lost + 16 * greyed, 0 for a whole tree; nil for one without colours or that can't be read.
function M.state(entity)
  local kind = kind_of(entity)
  if not kind then
    return nil
  end
  local ok, state = pcall(read_state, entity, kind[1])
  return ok and state or nil
end

-- (The packed number. A tree's kind is found once: a forest chunk has a thousand, and each read of one costs.)
local function read_tv(entity, first)
  return read_look(entity, first) + 8192 * read_state(entity, first)
end

-- A record's `tv`, or nil.
function M.extra(entity)
  local s = storage.f3d
  if not (s and s.client and s.client.tv) then
    return nil
  end
  local kind = kind_of(entity)
  if not kind then
    return nil
  end
  local ok, tv = pcall(read_tv, entity, kind[1])
  return ok and tv or nil
end

-- Adds a tree that isn't whole to its band of `sums` ({} at first), by its place in 1/256 tile. Which tree comes first
-- doesn't matter. `way` -1: takes it out again.
function M.add(sums, state, fx, fy, way)
  local band = math.floor(fy % 8192 / BAND) + 1
  local part = state * ((fx * 31 + fy * 17) % 65521 + 1)
  local sum = ((sums[band] or 0) + (way == -1 and MOST - part or part)) % MOST
  sums[band] = sum ~= 0 and sum or nil
end

-- The sums the client's copy of the chunk has at the chunk's present count.
function M.told(s, si, k)
  local of = s.tree_sums and s.tree_sums[si]
  return of and of[k] or nil
end

-- The bands that differ, as bits from the northernmost; 0 when none does. Either may be nil: all whole.
function M.differing(a, b)
  local bits = 0
  for band = 1, M.BANDS do
    if (a and a[band] or 0) ~= (b and b[band] or 0) then
      bits = bits + 2 ^ (band - 1)
    end
  end
  return bits
end

function M.tell(s, si, k, sums)
  local whole = not (sums and next(sums))
  if whole and not M.told(s, si, k) then
    return
  end
  s.tree_sums = s.tree_sums or {}
  s.tree_sums[si] = s.tree_sums[si] or {}
  s.tree_sums[si][k] = not whole and sums or nil
end

-- (world.lua snapshot_step) A record of the chunk being read.
function M.note(job, rec)
  local tv = rec[6] and rec[6].tv
  if tv and tv >= 8192 then
    job.trees = job.trees or {}
    M.add(job.trees, math.floor(tv / 8192), rec[3], rec[4])
  end
end

-- (world.lua snapshot_step) The chunk is about to be sent: with other trees than an older copy at the same count has, its
-- count goes up. Only a job that began at the present count takes the new one: whatever raised it since may be
-- missing from what was read, and it is read again for that. `bump(si, k)` raises the count and returns it.
function M.sending(s, job, rev, bump)
  if not (s.client and s.client.tv) or M.differing(job.trees, M.told(s, job.si, job.k)) == 0 then
    return
  end
  local current = not job.touched and rev(job.si, job.k) == job.rev
  local new = bump(job.si, job.k)
  if current then
    job.rev = new
  end
  M.tell(s, job.si, job.k, job.trees)
end

-- (world.lua snapshot_step) The client was told its copy is right, but trees change without a count: tree_watch.lua is to
-- look at them once, whatever the air.
function M.ask(s, k)
  if s.client and s.client.tv then
    s.tree_ask = s.tree_ask or {}
    s.tree_ask[k] = s.tree_ask[k] or 1
  end
end

-- (world.lua drop_sub) The chunk leaves the client's square: tree_watch.lua's far round goes on from the one after it.
function M.dropping(s, k)
  if s.tree_far == k then
    s.tree_far = next(s.subs, k)
  end
end

-- A tree goes (tracker.lua's remove listeners, and what the bridge cuts itself): out of its chunk's sums, as the client
-- takes it out of its copy. A look at the chunk under way begins again.
function M.gone(entity)
  local s = storage.f3d
  if not (s and s.client and s.client.tv) or entity.type ~= "tree" then
    return
  end
  local p, si = entity.position, entity.surface.index
  local k = math.floor(p.x / 32) .. "," .. math.floor(p.y / 32)
  if s.tree_job and s.tree_job.k == k then
    s.tree_job = nil
    M.ask(s, k)
  end
  local sums = M.told(s, si, k)
  local state = sums and M.state(entity) or 0
  if state ~= 0 then
    M.add(sums, state, math.floor(p.x * 256 + 0.5), math.floor(p.y * 256 + 0.5), -1)
    M.tell(s, si, k, sums)
  end
end

-- A surface goes, or is made anew.
function M.forget(s, si)
  if s.tree_sums then
    s.tree_sums[si] = nil
  end
end

-- A new client, or another surface: tree_watch.lua begins its rounds again.
function M.reset()
  local s = storage.f3d
  if s then
    s.tree_job, s.tree_near, s.tree_far, s.tree_turn = nil, nil, nil, nil
    s.tree_ask, s.tree_rest, s.tree_next = nil, nil, nil
  end
end

return M
