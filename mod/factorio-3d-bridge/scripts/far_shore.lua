-- Which land and water the far cells of a chunk show (lod.lua's `lod` rows). A cell of 2 to 32 tiles has the tile in
-- its middle, so a strip of land you can walk along or a river two tiles wide was there in some cells and gone in the
-- next. Along the line through the middles of each row and each column of cells every narrow strip is looked at: one
-- that lies between two middles gets the cell with most of it. A strip that crosses the cells crosses those lines, so
-- it stays whole, straight or slanting, wherever it lies on the cells' grid (the client's own rule for chunks it has
-- loaded reads every tile: client/native/belt_sim/src/far_shore.h; the test is the same, slice 99_far_shore).
--
-- Only chunks with both land and water are read closer (one count by the game says which): 2 x n lines of 32 tiles and
-- a few past the chunk, and of those only the lines that cross more than one shore (a count or two each). The answer comes from the map alone, so
-- every client gets the same, and so does what it costs (M.step), never from what was kept in this Lua state.

local registry = require("scripts.registry")

local M = {}

local CHUNK = 32
local LAND, WATER, OTHER = 0, 1, 2
local LONG = 4 -- lines a strip must go on for: a rock or a puddle alone is none

-- Tile name -> LAND, WATER or OTHER (empty space, nothing), from the prototypes.
local kinds = {}

local function kind_of(name)
  local kind = kinds[name]
  if kind == nil then
    local ok, layers = pcall(function()
      return prototypes.tile[name].collision_mask.layers
    end)
    layers = ok and type(layers) == "table" and layers or {}
    if layers.empty_space or layers.out_of_map then
      kind = OTHER
    elseif layers.water_tile and not layers.lava_tile then
      kind = WATER
    else
      kind = LAND
    end
    kinds[name] = kind
  end
  return kind
end

-- LAND, WATER or OTHER by a tile's name.
M.kind = kind_of

-- The names of all water tiles and of all that are neither, from the prototypes (lava and empty space carry the
-- `water_tile` layer too, so a count by layer would take every lava field and platform edge for a shore).
local water_names, other_names

local function names()
  if not water_names then
    water_names, other_names = {}, {}
    for name in pairs(prototypes.tile) do
      local kind = M.kind(name)
      if kind == WATER then
        water_names[#water_names + 1] = name
      elseif kind == OTHER then
        other_names[#other_names + 1] = name
      end
    end
  end
  return water_names, other_names
end

-- How many tiles of these names an area has, by the game.
local corner1, corner2 = { 0, 0 }, { 0, 0 }
local counted = { area = { corner1, corner2 } }

local function count_in(surface, list, xa, ya, xb, yb)
  corner1[1], corner1[2], corner2[1], corner2[2] = xa, ya, xb, yb
  counted.name = list
  return surface.count_tiles_filtered(counted)
end

-- Whether a chunk has both water and land.
function M.mixed(surface, x0, y0)
  local water, other = names()
  if #water == 0 then
    return false
  end
  local n = count_in(surface, water, x0, y0, x0 + CHUNK, y0 + CHUNK)
  if n == 0 or n >= CHUNK * CHUNK then
    return false
  end
  return #other == 0 or n + count_in(surface, other, x0, y0, x0 + CHUNK, y0 + CHUNK) < CHUNK * CHUNK
end

-- How many tiles past a chunk its cells of `res` may depend on.
function M.reach(res)
  return math.min(CHUNK, res + 3)
end

-- The kinds of the tiles one call looked at, place -> `known` + kind: one table for all calls (a thousand entries made
-- anew for each chunk were most of its garbage), what is under `known` is an earlier call's. Never read by another.
local places, known = {}, 0

-- A chunk's shore is looked at in pieces, a few lines a tick (lod.lua): a ragged coast in cells of 2 is a thousand tiles, more
-- than a millisecond. What was found so far is in `job`, which the caller keeps in storage: `at` the next piece, `w` the
-- cells a strip wants (row by row from 1) and which kind, `t` the tile's name each gets; `done` once `t` is right.
local COUNTED = 6 -- a line counted by the game costs as much as so many tiles read

function M.begin(job)
  job.at, job.w, job.t, job.done = 0, {}, {}, nil
end

-- Goes on until `most` tiles are read or the job is done, a line at least. How many tiles it was, by the map alone.
function M.step(surface, x0, y0, res, job, most)
  local n, half, widest = CHUNK / res, math.floor(res / 2), res + 3
  local want, tile_for, work = job.w, job.t, 0
  known = known + 4
  local now = known

  local function look(x, y)
    local k = (y - y0 + 512) * 1024 + (x - x0 + 512)
    local at = places[k]
    if at and at >= now then
      return at - now
    end
    work = work + 1
    local tile = surface.get_tile(x, y)
    local kind = OTHER
    if tile and tile.valid then
      local name = tile.name
      kind = kinds[name] or kind_of(name)
    end
    places[k] = now + kind
    return kind
  end

  -- Along a row (`turned`: down a column): `a` the place in it, `b` which one.
  local function at(a, b, turned)
    if turned then
      return look(b, a)
    end
    return look(a, b)
  end

  -- Whether line `b` can have a strip, as far as one that touches the chunk reaches. Not where all of it is water or none,
  -- nor where all its water lies together at one end, as across any coast: then nothing has the other kind at both its
  -- ends, and none of its tiles is read.
  local water = names()
  local function strips(b, turned)
    local from = (turned and y0 or x0) - widest - 1
    local to = from + CHUNK + 2 * widest + 2
    local function count(a1, a2)
      work = work + COUNTED
      if turned then
        return count_in(surface, water, b, a1, b + 1, a2)
      end
      return count_in(surface, water, a1, b, a2, b + 1)
    end
    local all = count(from, to)
    if all == 0 or all >= to - from then
      return false
    end
    local first = at(from, b, turned) == WATER and from or to - all
    return count(first, first + all) < all
  end

  -- The run of `what` through `a` in line `b`, if the other kind bounds it at both ends within `widest`.
  local function run(a, b, what, turned)
    local from, to = a, a
    while to - from < widest and at(from - 1, b, turned) == what do
      from = from - 1
    end
    while to - from < widest and at(to + 1, b, turned) == what do
      to = to + 1
    end
    if to - from < widest and at(from - 1, b, turned) == 1 - what and at(to + 1, b, turned) == 1 - what then
      return from, to
    end
    return nil
  end

  -- Whether the strip that run is part of stays narrow over LONG lines.
  local function goes_on(from, to, b, what, turned)
    local lines = 1
    for way = 1, -1, -2 do
      local lo, hi = from, to
      local line = b + way
      while lines < LONG do
        local a = lo - 1
        while a <= hi + 1 and at(a, line, turned) ~= what do
          a = a + 1
        end
        if a > hi + 1 then
          break
        end
        local l, h = run(a, line, what, turned)
        if not l then
          break
        end
        lo, hi = l, h
        lines = lines + 1
        line = line + way
      end
    end
    return lines >= LONG
  end

  -- Line `j` of the rows, then of the columns.
  local function line(j, turned)
    local a0, b0 = x0, y0
    if turned then
      a0, b0 = y0, x0
    end
    local b = b0 + j * res + half
    local a = strips(b, turned) and a0 or a0 + CHUNK
    while a < a0 + CHUNK do
      local what = at(a, b, turned)
      local from, to
      if what ~= OTHER then
        from, to = run(a, b, what, turned)
      end
      if not from then
        a = a + 1
        while a < a0 + CHUNK and at(a, b, turned) == what do
          a = a + 1
        end
      else
        local best, most_of, shown = nil, 0, false
        for c = math.floor((from - a0) / res), math.floor((to - a0) / res) do
          local start = a0 + c * res
          if from <= start + half and start + half <= to then
            shown = true
            break
          end
          local tiles = math.min(to, start + res - 1) - math.max(from, start) + 1
          if tiles > most_of then
            best, most_of = c, tiles
          end
        end
        if not shown and best >= 0 and best < n then
          local idx = turned and best * n + j + 1 or j * n + best + 1
          if want[idx] ~= LAND and want[idx] ~= what and goes_on(from, to, b, what, turned) then
            want[idx] = what
            local first = math.max(from, a0 + best * res)
            tile_for[idx] = surface.get_tile(turned and b or first, turned and first or b).name
          end
        end
        a = to + 1
      end
    end
  end

  -- Where a narrow strip of land and a narrow river both want a cell the land has it.
  local function on_narrow_land(idx)
    local x = x0 + ((idx - 1) % n) * res + half
    local y = y0 + math.floor((idx - 1) / n) * res + half
    if look(x, y) ~= LAND then
      return false
    end
    local from, to = run(x, y, LAND, false)
    if from and goes_on(from, to, y, LAND, false) then
      return true
    end
    from, to = run(y, x, LAND, true)
    return from ~= nil and goes_on(from, to, x, LAND, true)
  end

  repeat
    local i = job.at
    if i < 2 * n then
      line(i % n, i >= n)
    elseif want[i - 2 * n + 1] == WATER and on_narrow_land(i - 2 * n + 1) then
      tile_for[i - 2 * n + 1] = nil
    end
    job.at = i + 1
    if job.at >= 2 * n and next(want) == nil or job.at >= 2 * n + n * n then
      job.at, job.w, job.done = nil, nil, true
    end
  until job.done or work >= most
  return work
end

-- What a job that is done found, into `ids`: the cells' tiles, row by row from 1 (n x n), the ones in their middles.
function M.apply(job, ids)
  for idx, name in pairs(job.t) do
    ids[idx] = registry.tile_id(name)
  end
end

-- All of it at once.
function M.keep(surface, x0, y0, res, ids)
  local job = {}
  M.begin(job)
  M.step(surface, x0, y0, res, job, math.huge)
  M.apply(job, ids)
  return ids
end

return M
