-- M4: Factorio 2.0's map search (the remote view's Search; FFF-400, FFF-426). 2.0.0's changelog: "a surface
-- wide search for recipe production, resources and train stations", and the map tags (the client has those).
-- Items in chests aren't looked for: FFF-400 left them out on purpose (every container's contents searched
-- would cost too much and flood the list).
--
-- `msearch` {q, s (the text, lower case), n? (prototype names whose names in the player's language contain
-- it: the client's locale; recipes, items, fluids, entities), si?}: one search at a time (a new ask replaces
-- the one still running), carried on from on_tick under the work budget, a square of REGION tiles at a time
-- in rings out from the map's middle (as the radars' scan: map.lua), until a whole ring holds nothing. In
-- each square with a chunk the force has charted:
--   - the force's crafting machines whose recipe matches (its name or a product's is in `n`, or the text,
--     spaces as hyphens, is in its name; a furnace's last recipe when it has none now);
--   - the force's train stops whose name holds the text;
--   - for a resource whose name or product matches (at most MAX_RESOURCES), how many of it lie in each
--     CELL-tile cell of the charted chunks (counted by the game, not read one by one: an ore field is
--     thousands of entities).
-- Answered once, when done, with `msearch` {q, si, p, res, st, more?}:
--   p: [[recipe, x, y, n, [bx, by, size, ...]], ...]: machines of one recipe in a group (each within
--      GROUP tiles of another), its middle (1/256 tile), how many, and each machine's middle in half tiles
--      and its width in tiles;
--   res: [[resource, x, y, n, [cy, cx, length, ...]], ...]: one patch (cells within the resource's
--      resource_patch_search_radius of each other), its middle, how many of it, and its cells as runs
--      along rows (in cells);
--   st: [[name, x, y], ...]: the train stops;
--   more: 1 when a list was cut short.
-- Reads only.

local transport = require("scripts.transport")
local puppet = require("scripts.puppet")
local world = require("scripts.world")
local budget = require("scripts.budget")

local M = {}

local CHUNK = 32
local REGION = 4 * CHUNK
-- A resource's cells, in tiles: 16 a chunk.
M.CELL = 8
local CELL = M.CELL
-- Machines of a recipe within this many tiles of each other are one result.
local GROUP = 32
local SHARE = 0.5
local MAX_TEXT = 60
local MAX_NAMES = 400
local MAX_RESOURCES = 4
local MAX_GROUPS = 60
local MAX_BOXES = 1000
local MAX_RUNS = 1200
local MAX_STOPS = 60
-- Prices (budget.lua's units). A find or count over an area walks every entity in it, whatever the filter:
-- about 120 ns an entity in 2.1.24 (a 36-square map of 8,000 entities searched for iron ore in 2.4 ms; the
-- owner's save's whole-surface find, 381,000 entities, 67 ms), so each pass over a charted square is priced
-- by the square's entity count (counted first, which is a pass too): PASS_ENTITIES a unit. A square's look
-- (its charted chunks, anything there at all), a count over a cell, and crafting machines read (their recipe).
local PRICE_SQUARE = 2
local PASS_ENTITIES = 120
local PRICE_CELL = 1
local ENTITIES_PER_UNIT = 8
-- What a square is taken to cost before it is looked at (budget.can).
local PRICE_GUESS = 12

local CRAFTERS = { "assembling-machine", "furnace", "rocket-silo", "train-stop" }

-- Set by map.lua (its chunk_charted: charted by the force, or near the bridge's character).
M.charted = nil

-- Square i of ring `ring` (as map.lua's radar scan).
local function ring_square(ring, i)
  if ring == 0 then
    return 0, 0
  end
  local side = 2 * ring
  local leg, at = math.floor(i / side), i % side
  if leg == 0 then
    return -ring + at, -ring
  elseif leg == 1 then
    return ring, -ring + at
  elseif leg == 2 then
    return ring - at, ring
  end
  return -ring, ring - at
end

local function plain(s)
  return (tostring(s or ""):lower():gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Prototype-only lookups (the same on every peer): a prototype's width, a recipe's products.
local widths = {}
local function width_of(e)
  local w = widths[e.name]
  if not w then
    local ok, v = pcall(function() return e.prototype.tile_width end)
    w = ok and tonumber(v) or 1
    widths[e.name] = w
  end
  return w
end

local function names_hit(job, list)
  for _, p in pairs(list or {}) do
    local n = type(p) == "table" and p.name or nil
    if n and job.names[n] then
      return true
    end
  end
  return false
end

-- Whether a recipe matches the job (cached for the job: its answer, not its price, depends on the cache).
local recipe_cache, cache_job = {}, nil
local function recipe_hit(job, name)
  if cache_job ~= job.key then
    recipe_cache, cache_job = {}, job.key
  end
  local hit = recipe_cache[name]
  if hit == nil then
    hit = job.names[name] == true or (job.dashed ~= "" and name:find(job.dashed, 1, true) ~= nil)
    if not hit then
      local ok, products = pcall(function() return prototypes.recipe[name].products end)
      hit = ok and names_hit(job, products) or false
    end
    recipe_cache[name] = hit
  end
  return hit
end

-- The recipe a machine makes now, or a furnace's last one ("" none).
local function recipe_of(e)
  local ok, r = pcall(e.get_recipe)
  if ok and r then
    return r.name
  end
  if e.type == "furnace" then
    local okp, prev = pcall(function() return e.previous_recipe end)
    if okp and prev and prev.name then
      return type(prev.name) == "string" and prev.name or prev.name.name
    end
  end
  return ""
end

-- The resources the text names: [{name, radius}], at most MAX_RESOURCES (job.more otherwise).
local function resources_for(job)
  local out = {}
  local ok, protos = pcall(prototypes.get_entity_filtered, { { filter = "type", type = "resource" } })
  if not ok then
    return out
  end
  local names = {}
  for name in pairs(protos) do
    names[#names + 1] = name
  end
  table.sort(names)
  for _, name in ipairs(names) do
    local proto = protos[name]
    local hit = job.names[name] == true or (job.dashed ~= "" and name:find(job.dashed, 1, true) ~= nil)
    if not hit then
      local okm, products = pcall(function() return proto.mineable_properties.products end)
      hit = okm and names_hit(job, products)
    end
    if hit then
      if #out >= MAX_RESOURCES then
        job.more = true
        break
      end
      local okr, r = pcall(function() return proto.resource_patch_search_radius end)
      out[#out + 1] = { name = name, radius = okr and tonumber(r) or 3 }
    end
  end
  return out
end

-- {q, s, n?, si?}: starts a search, in place of one still running.
function M.ask(cmd)
  local c = puppet.get()
  local q = math.floor(tonumber(cmd.q) or 0)
  local si = tonumber(cmd.si)
  local surface = si and game.get_surface(math.floor(si)) or (c and c.surface) or world.surface()
  local text = plain(cmd.s):sub(1, MAX_TEXT)
  local names = {}
  local n = 0
  if type(cmd.n) == "table" then
    for _, v in pairs(cmd.n) do
      if type(v) == "string" and n < MAX_NAMES then
        names[v] = true
        n = n + 1
      end
    end
  end
  local s = storage.f3d
  s.msearch_n = (s.msearch_n or 0) + 1
  if not (c and surface and surface.valid) or (text == "" and n == 0) then
    s.msearch = nil
    transport.send_now({ t = "msearch", q = q, si = surface and surface.index or 0, p = {}, res = {}, st = {} })
    return
  end
  local job = { key = s.msearch_n, q = q, si = surface.index, text = text, dashed = text:gsub("%s+", "-"), names = names,
    ring = 0, i = 0, empty = true, prod = {}, boxes = 0, stops = {}, cells = {} }
  job.res = resources_for(job)
  for _, r in ipairs(job.res) do
    job.cells[r.name] = {}
  end
  s.msearch = job
end

-- One square of the job's surface.
local function square(job, surface, force, rx, ry)
  local x0, y0 = rx * REGION, ry * REGION
  local area = { { x0, y0 }, { x0 + REGION, y0 + REGION } }
  local spent = PRICE_SQUARE
  local chunks = {}
  for cy = y0 / CHUNK, y0 / CHUNK + REGION / CHUNK - 1 do
    for cx = x0 / CHUNK, x0 / CHUNK + REGION / CHUNK - 1 do
      if M.charted(surface, force, cx, cy) then
        chunks[#chunks + 1] = { cx, cy }
      end
    end
  end
  if #chunks == 0 then
    -- Nothing charted: only whether anything is there (the ring's end), which the first entity answers.
    if surface.count_entities_filtered({ area = area, limit = 1 }) > 0 then
      job.empty = false
    end
    return spent
  end
  local n = surface.count_entities_filtered({ area = area })
  local pass = 1 + math.floor(n / PASS_ENTITIES)
  spent = spent + pass
  if n == 0 then
    return spent
  end
  job.empty = false
  local found = surface.find_entities_filtered({ area = area, type = CRAFTERS, force = force })
  spent = spent + pass + math.ceil(#found / ENTITIES_PER_UNIT)
  for _, e in pairs(found) do
    local p = e.valid and e.position
    -- Each once: what lies across the square's edge is the other square's.
    if p and p.x >= x0 and p.x < x0 + REGION and p.y >= y0 and p.y < y0 + REGION then
      if e.type == "train-stop" then
        local name = e.backer_name or ""
        if job.text ~= "" and name:lower():find(job.text, 1, true) and #job.stops < MAX_STOPS then
          job.stops[#job.stops + 1] = { name, world.fixed(p.x), world.fixed(p.y) }
        elseif job.text ~= "" and name:lower():find(job.text, 1, true) then
          job.more = true
        end
      else
        local recipe = recipe_of(e)
        if recipe ~= "" and recipe_hit(job, recipe) then
          if job.boxes >= MAX_BOXES then
            job.more = true
          else
            local list = job.prod[recipe]
            if not list then
              list = {}
              job.prod[recipe] = list
            end
            list[#list + 1] = math.floor(p.x * 2 + 0.5)
            list[#list + 1] = math.floor(p.y * 2 + 0.5)
            list[#list + 1] = width_of(e)
            job.boxes = job.boxes + 1
          end
        end
      end
    end
  end
  for _, res in ipairs(job.res) do
    spent = spent + pass
    if surface.count_entities_filtered({ area = area, name = res.name }) > 0 then
      local cells = job.cells[res.name]
      for _, ch in ipairs(chunks) do
        local cx0, cy0 = ch[1] * CHUNK, ch[2] * CHUNK
        spent = spent + 1 + math.floor(pass / 16)
        if surface.count_entities_filtered({ area = { { cx0, cy0 }, { cx0 + CHUNK, cy0 + CHUNK } }, name = res.name }) > 0 then
          for ky = 0, CHUNK / CELL - 1 do
            for kx = 0, CHUNK / CELL - 1 do
              local ax, ay = cx0 + kx * CELL, cy0 + ky * CELL
              -- A hair inside the cell, so an ore on its edge counts once.
              local k = surface.count_entities_filtered({ area = { { ax + 0.01, ay + 0.01 }, { ax + CELL - 0.01, ay + CELL - 0.01 } }, name = res.name })
              spent = spent + PRICE_CELL
              if k > 0 then
                cells[(ax / CELL) .. "," .. (ay / CELL)] = { ax / CELL, ay / CELL, k }
              end
            end
          end
        end
      end
    end
  end
  return spent
end

-- Positions in a grid of `size`, joined where they touch (8 ways, `reach` cells apart): lists of keys.
local function components(keys, reach)
  local seen, out = {}, {}
  local order = {}
  for k in pairs(keys) do
    order[#order + 1] = k
  end
  table.sort(order)
  for _, k in ipairs(order) do
    if not seen[k] then
      seen[k] = true
      local group, head = { k }, 1
      while head <= #group do
        local at = keys[group[head]]
        head = head + 1
        for dy = -reach, reach do
          for dx = -reach, reach do
            local nk = (at[1] + dx) .. "," .. (at[2] + dy)
            if keys[nk] and not seen[nk] then
              seen[nk] = true
              group[#group + 1] = nk
            end
          end
        end
      end
      out[#out + 1] = group
    end
  end
  return out
end

-- The production results: each recipe's machines in groups.
local function production(job)
  local out = {}
  local recipes = {}
  for r in pairs(job.prod) do
    recipes[#recipes + 1] = r
  end
  table.sort(recipes)
  for _, recipe in ipairs(recipes) do
    local list = job.prod[recipe]
    local buckets = {}
    for i = 1, #list, 3 do
      local bx, by = math.floor(list[i] / 2 / GROUP), math.floor(list[i + 1] / 2 / GROUP)
      local k = bx .. "," .. by
      local b = buckets[k]
      if not b then
        b = { bx, by, {} }
        buckets[k] = b
      end
      local m = b[3]
      m[#m + 1] = list[i]
      m[#m + 1] = list[i + 1]
      m[#m + 1] = list[i + 2]
    end
    for _, group in ipairs(components(buckets, 1)) do
      local boxes, sx, sy = {}, 0, 0
      for _, k in ipairs(group) do
        local m = buckets[k][3]
        for i = 1, #m, 3 do
          boxes[#boxes + 1] = m[i]
          boxes[#boxes + 1] = m[i + 1]
          boxes[#boxes + 1] = m[i + 2]
          sx, sy = sx + m[i], sy + m[i + 1]
        end
      end
      local n = math.floor(#boxes / 3)
      out[#out + 1] = { recipe, world.fixed(sx / n / 2), world.fixed(sy / n / 2), n, boxes }
    end
  end
  return out
end

-- The resource results: each resource's patches, their cells as runs along rows.
local function resources(job)
  local out = {}
  local runs = 0
  for _, res in ipairs(job.res) do
    local cells = job.cells[res.name]
    for _, group in ipairs(components(cells, math.max(1, math.ceil(res.radius / CELL)))) do
      local n, sx, sy = 0, 0, 0
      local rows = {}
      for _, k in ipairs(group) do
        local c = cells[k]
        n = n + c[3]
        sx, sy = sx + (c[1] + 0.5) * CELL * c[3], sy + (c[2] + 0.5) * CELL * c[3]
        local row = rows[c[2]]
        if not row then
          row = {}
          rows[c[2]] = row
        end
        row[#row + 1] = c[1]
      end
      local ys = {}
      for y in pairs(rows) do
        ys[#ys + 1] = y
      end
      table.sort(ys)
      local flat = {}
      for _, y in ipairs(ys) do
        local xs = rows[y]
        table.sort(xs)
        local i = 1
        while i <= #xs do
          local j = i
          while j < #xs and xs[j + 1] == xs[j] + 1 do
            j = j + 1
          end
          if runs < MAX_RUNS then
            flat[#flat + 1] = y
            flat[#flat + 1] = xs[i]
            flat[#flat + 1] = j - i + 1
            runs = runs + 1
          else
            job.more = true
          end
          i = j + 1
        end
      end
      out[#out + 1] = { res.name, world.fixed(sx / n), world.fixed(sy / n), n, flat }
    end
  end
  return out
end

-- The biggest groups first, at most MAX_GROUPS.
local function cut(job, list)
  table.sort(list, function(a, b)
    if a[4] ~= b[4] then
      return a[4] > b[4]
    end
    if a[1] ~= b[1] then
      return a[1] < b[1]
    end
    return a[2] < b[2]
  end)
  while #list > MAX_GROUPS do
    list[#list] = nil
    job.more = true
  end
  return list
end

local function answer(job)
  local msg = { t = "msearch", q = job.q, si = job.si, p = cut(job, production(job)), res = cut(job, resources(job)), st = job.stops }
  if job.more then
    msg.more = 1
  end
  transport.send_now(msg)
end

-- From map.lua's tick: the running search's squares while the budget allows, then its answer.
function M.tick(force)
  local s = storage.f3d
  local job = s and s.msearch
  if not job then
    return
  end
  local surface = game.get_surface(job.si)
  if not (surface and surface.valid) then
    s.msearch = nil
    transport.send_now({ t = "msearch", q = job.q, si = job.si, p = {}, res = {}, st = {} })
    return
  end
  while budget.can(PRICE_GUESS, "msearch", SHARE) do
    local rx, ry = ring_square(job.ring, job.i)
    budget.spend(square(job, surface, force, rx, ry), "msearch")
    job.i = job.i + 1
    if job.i >= math.max(1, 8 * job.ring) then
      if job.empty and job.ring > 0 then
        s.msearch = nil
        answer(job)
        return
      end
      job.ring, job.i, job.empty = job.ring + 1, 0, true
    end
  end
end

function M.queue()
  local s = storage.f3d
  return (s and s.msearch) and 1 or 0
end
budget.register_queue("msearch", M.queue)

return M
