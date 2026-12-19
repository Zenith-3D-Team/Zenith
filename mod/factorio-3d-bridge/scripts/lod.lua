-- Distant Horizon LOD sampler: charted-chunk overview (`lodm`), region revisions (`lodr`),
-- and multi-resolution chunk tile + entity summaries (`lod`), served strictly over charted and
-- already-generated chunks (never calls `request_to_generate_chunks`).
--
-- Determinism: all queue, cursor, and fine-chunk slice state lives in `storage.f3d.lod`, mutated
-- only from events, packet handlers, and `on_tick`. Module-local `proto_lod` is derived solely
-- from read-only `prototypes.entity`.

local transport = require("scripts.transport")
local registry = require("scripts.registry")
local world = require("scripts.world")
local map = require("scripts.map")
local puppet = require("scripts.puppet")
local budget = require("scripts.budget")
local tracker = require("scripts.tracker")
local perf = require("scripts.perf")
local profile = require("scripts.profile")
local rate = require("scripts.rate")

local function lod034()
  return perf.F.opt_034_master == true and perf.F.lod_opt_034 == true
end

local M = {}

M.counts = {
  cache_hits = 0,
  cache_misses = 0,
  invalidations = 0,
  resumes = 0,
  canceled = 0,
  oldest_age = 0,
  max_oldest_age = 0,
  last_latency = 0,
  max_latency = 0,
  completed = 0,
}

function M.report()
  return { string.format(
    "[Zenith] lod: hits=%d misses=%d canceled=%d resumes=%d inval=%d done=%d lat=%d/%d age=%d/%d",
    M.counts.cache_hits, M.counts.cache_misses, M.counts.canceled, M.counts.resumes,
    M.counts.invalidations, M.counts.completed, M.counts.last_latency, M.counts.max_latency,
    M.counts.oldest_age, M.counts.max_oldest_age) }
end

if perf.OPTIONS.lod_cache_resume == nil then
  perf.OPTIONS.lod_cache_resume = false
  local seen = false
  for i = 1, #perf.ORDER do
    if perf.ORDER[i] == "lod_cache_resume" then
      seen = true
      break
    end
  end
  if not seen then
    perf.ORDER[#perf.ORDER + 1] = "lod_cache_resume"
  end
end

local CHUNK = 32
local REGION = world.REGION or 16
local REGION_LIMIT = 4096
local MAX_REVS_ASK = 512
local MAX_WANT = 256
local MAX_WANT_SCAN = 2048
local PAGE_BYTES = 28000
local MAP_PAGES_PER_TICK = 4
local MAX_BACKLOG = 48
local LOD_SHARE_BUSY = 0.25
local LOD_SHARE_IDLE = 0.5
local MACRO_LIMIT = 8
local COUNT_CAP = 64
local MAP_SCAN_PER_TICK = 1024
local LOD_CACHE_MAX = 4096
local LOD_CACHE_TTL = 3600
local TTL_JITTER_MOD = 600
local PRUNE_EXPIRE_SLICE = 4
local FINE_STRIPS_PER_TICK = 2
local FINE_STRIPS_BUSY = 1
local FINE_CHUNKS_PER_TICK = 2
local FINE_CHUNKS_BUSY = 1
local MACRO_CHUNKS_PER_TICK = 16
local MACRO_CHUNKS_BUSY = 8
local WALK_HOLD_TICKS = 30

local VALID_RES = { [2] = true, [4] = true, [8] = true, [16] = true, [32] = true }
local RES_LIST = { 2, 4, 8, 16, 32 }

local GLOW_LAMP = {
  ["lamp"] = true,
}

local GLOW_STRONG = {
  ["reactor"] = true,
  ["fusion-reactor"] = true,
  ["rocket-silo"] = true,
}

local GLOW_SOFT = {
  ["furnace"] = true,
  ["lab"] = true,
  ["heating-tower"] = true,
  ["burner-generator"] = true,
}

local NATURE_TYPES = {
  ["tree"] = true,
  ["plant"] = true,
}

local LOW_TYPES = {
  ["resource"] = true,
  ["transport-belt"] = true,
  ["underground-belt"] = true,
  ["splitter"] = true,
  ["lane-splitter"] = true,
  ["loader"] = true,
  ["loader-1x1"] = true,
  ["linked-belt"] = true,
  ["straight-rail"] = true,
  ["half-diagonal-rail"] = true,
  ["curved-rail-a"] = true,
  ["curved-rail-b"] = true,
  ["legacy-straight-rail"] = true,
  ["legacy-curved-rail"] = true,
  ["elevated-straight-rail"] = true,
  ["elevated-half-diagonal-rail"] = true,
  ["elevated-curved-rail-a"] = true,
  ["elevated-curved-rail-b"] = true,
  ["rail-ramp"] = true,
  ["rail-support"] = true,
}

local PROP_TYPES = {
  ["rail-signal"] = true,
  ["rail-chain-signal"] = true,
  ["inserter"] = true,
  ["electric-pole"] = true,
  ["arithmetic-combinator"] = true,
  ["decider-combinator"] = true,
  ["selector-combinator"] = true,
  ["constant-combinator"] = true,
  ["power-switch"] = true,
  ["programmable-speaker"] = true,
  ["display-panel"] = true,
}

local BUILDING_TYPES = {
  ["assembling-machine"] = true, ["furnace"] = true, ["mining-drill"] = true, ["lab"] = true,
  ["boiler"] = true, ["generator"] = true, ["reactor"] = true, ["fusion-reactor"] = true,
  ["fusion-generator"] = true, ["solar-panel"] = true, ["accumulator"] = true, ["radar"] = true,
  ["roboport"] = true, ["rocket-silo"] = true, ["beacon"] = true, ["ammo-turret"] = true,
  ["electric-turret"] = true, ["fluid-turret"] = true, ["artillery-turret"] = true, ["wall"] = true,
  ["gate"] = true, ["container"] = true, ["logistic-container"] = true, ["storage-tank"] = true,
  ["pump"] = true, ["offshore-pump"] = true, ["pipe"] = true, ["pipe-to-ground"] = true,
  ["heat-pipe"] = true, ["heat-exchanger"] = true, ["lamp"] = true, ["train-stop"] = true,
  ["cargo-bay"] = true, ["cargo-landing-pad"] = true, ["space-platform-hub"] = true,
  ["asteroid-collector"] = true, ["thruster"] = true, ["crusher"] = true,
  ["agricultural-tower"] = true, ["lightning-attractor"] = true, ["heating-tower"] = true,
  ["burner-generator"] = true, ["market"] = true, ["unit-spawner"] = true, ["turret"] = true,
  ["simple-entity-with-owner"] = true, ["simple-entity-with-force"] = true,
}

-- Module-local prototype cache derived solely from read-only `prototypes.entity`.
local proto_lod = {}
local excluded_set
-- Non-serializable LuaChunkIterator for sliced map scans (never persisted in `storage`).
local map_iter = nil
local map_iter_key = nil
-- Chunks the rebuilt iterator has skipped so far toward `job.scanned` (module state, never read by storage writers).
local map_skipped = 0
-- Module-local per-chunk LOD snapshot/overlay cache and fine-chunk scratches (never persisted in `storage`).
local overlay_cache = {} -- "si,cx,cy,res" -> { rv, vis, tick, exp, tl_str, el_str, empty, body_suffix, seq }
local ov_order, ov_head, ov_tail, ov_cached = {}, 1, 0, 0
local fine_scratches = {} -- port -> { id, tl_str, ep, ef, prio, cov, cached }
local fine_buf_pool = {} -- port -> reusable { ep, ef, prio, cov } arrays
local surface_pollutant = {} -- surface_index -> pollutant_type name | false
local pol_pos = { 0, 0 }
local chunk_pos_scratch = { 0, 0 }
local area_box_scratch = { { 0, 0 }, { 0, 0 } }
local area_filter_scratch = { area = area_box_scratch, type = nil, invert = true }
local area_has_any_scratch = { area = area_box_scratch, type = nil, invert = true, limit = 1 }
local strip_box_scratch = { { 0, 0 }, { 0, 0 } }
local strip_filter_scratch = { area = strip_box_scratch, type = nil, invert = true }
local cell_box_scratch = { { 0, 0 }, { 0, 0 } }
local cell_filter_scratch = { area = cell_box_scratch, type = nil, invert = true, limit = MACRO_LIMIT }
local cell_count_filter_scratch = { area = cell_box_scratch, type = nil, invert = true, limit = COUNT_CAP }
local tl_scratch = {}
local el_scratch = {}
local macro_best_scratch = {}
local macro_cnt_scratch = {}
local hooked_events = {}

local function is_excluded(ptype)
  if not excluded_set then
    excluded_set = {}
    for _, t in ipairs(registry.excluded_types()) do
      excluded_set[t] = true
    end
  end
  return excluded_set[ptype] == true
end

local function not_on_map(proto)
  local ok, fl = pcall(function() return proto.flags end)
  return ok and type(fl) == "table" and fl["not-on-map"] == true
end

local function proto_half_extents(proto)
  local ok, box = pcall(function() return proto.collision_box end)
  if not (ok and box and box.left_top and box.right_bottom) then
    ok, box = pcall(function() return proto.selection_box end)
  end
  if ok and box and box.left_top and box.right_bottom then
    local x1 = tonumber(box.left_top.x or box.left_top[1])
    local y1 = tonumber(box.left_top.y or box.left_top[2])
    local x2 = tonumber(box.right_bottom.x or box.right_bottom[1])
    local y2 = tonumber(box.right_bottom.y or box.right_bottom[2])
    if x1 and y1 and x2 and y2 then
      local w, h = x2 - x1, y2 - y1
      if w > 0 and h > 0 then
        return math.max(0.25, w * 0.5), math.max(0.25, h * 0.5), math.max(0.25, w * h)
      end
    end
  end
  local oktw, tw = pcall(function() return proto.tile_width end)
  local okth, th = pcall(function() return proto.tile_height end)
  local w = (oktw and tonumber(tw)) or 1
  local h = (okth and tonumber(th)) or 1
  if w <= 0 then w = 1 end
  if h <= 0 then h = 1 end
  return math.max(0.25, w * 0.5), math.max(0.25, h * 0.5), math.max(0.25, w * h)
end

local function proto_info(name)
  local cached = proto_lod[name]
  if cached ~= nil then
    return cached or nil
  end
  local proto = prototypes.entity[name]
  if not proto then
    proto_lod[name] = false
    return nil
  end
  local ptype = proto.type
  if is_excluded(ptype) or ptype == "fish" then
    proto_lod[name] = false
    return nil
  end
  if not_on_map(proto) and not NATURE_TYPES[ptype] and ptype ~= "resource" and ptype ~= "simple-entity" and ptype ~= "cliff" then
    proto_lod[name] = false
    return nil
  end
  local id = registry.entity_id(name)
  local hw, hh, area = proto_half_extents(proto)
  local glow = 0
  if GLOW_LAMP[ptype] then
    glow = 3
  elseif GLOW_STRONG[ptype] then
    glow = 2
  elseif GLOW_SOFT[ptype] then
    glow = 1
  end
  local cat = 0
  if BUILDING_TYPES[ptype] then
    cat = 1
  elseif NATURE_TYPES[ptype] then
    cat = 2
  elseif LOW_TYPES[ptype] or PROP_TYPES[ptype] then
    cat = 3
  end
  local prio
  if ptype == "lamp" then
    prio = 220
  elseif cat == 1 then
    prio = 300 + math.min(80, area) + glow * 10
  elseif PROP_TYPES[ptype] then
    prio = 120
  elseif cat == 3 then
    prio = (ptype == "resource") and 50 or (200 + math.min(40, area))
  elseif cat == 2 then
    prio = 150
  elseif ptype == "entity-ghost" or ptype == "tile-ghost" then
    prio = 10
  else
    prio = 100
  end
  cached = { id = id, hw = hw, hh = hh, area = area, glow = glow, cat = cat, prio = prio }
  proto_lod[name] = cached
  return cached
end

local function small_int(v, default)
  if type(v) ~= "number" then
    v = tonumber(v)
  end
  if v and v == v and v > -2147483648 and v < 2147483648 then
    return math.floor(v)
  end
  return default
end

local function region_in(v)
  local n = small_int(v, nil)
  if n and n >= -REGION_LIMIT and n <= REGION_LIMIT then
    return n
  end
  return nil
end

local function resolve_surface(cmd)
  if type(cmd) ~= "table" then
    return nil
  end
  if cmd.si == nil then
    local s = world.surface()
    return s and s.valid and s or nil
  end
  local si = small_int(cmd.si, nil)
  if si == nil then
    local s = world.surface()
    return s and s.valid and s or nil
  end
  if si < 1 then
    return nil
  end
  local surface = game.get_surface(si)
  return surface and surface.valid and surface or nil
end

local function state()
  local s = storage.f3d
  s.lod = s.lod or {}
  return s.lod
end

local function current_force()
  local c = puppet.get()
  if c and c.force then
    return c.force
  end
  return game.forces.player
end

function M.reset()
  map_iter, map_iter_key = nil, nil
  local port = storage.f3d and storage.f3d.client and storage.f3d.client.port or 0
  fine_scratches[port] = nil
  fine_buf_pool[port] = nil
  surface_pollutant = {}
  M.counts.oldest_age = 0
  if storage.f3d then
    storage.f3d.lod = nil
  end
end

function M.queue_length()
  local l = storage.f3d and storage.f3d.lod
  if not l then
    return 0
  end
  local n = l.queue and (#l.queue - (l.head or 1) + 1) or 0
  if n < 0 then
    n = 0
  end
  if l.job then
    n = n + 1
  end
  if l.map_job then
    n = n + 1
  end
  return n
end

budget.register_queue("lod", M.queue_length)

local function lod_busy(s)
  return world.queue_length() > 0
    or (s and s.map_move_t and (game.tick - s.map_move_t) <= WALK_HOLD_TICKS)
    or rate.level() >= 1
end

local function lod_share(o34, s)
  if perf.on("call_pace") then
    local pl = math.max(rate.level(), budget.pressure())
    if pl >= 2 then
      return LOD_SHARE_BUSY * 0.5
    elseif pl >= 1 then
      return LOD_SHARE_BUSY
    end
  end
  if o34 then
    return lod_busy(s) and LOD_SHARE_BUSY or LOD_SHARE_IDLE
  end
  return world.queue_length() > 0 and LOD_SHARE_BUSY or LOD_SHARE_IDLE
end

-- Paginate `[rx, ry, rev, ...]` triples and emit as one or more `lodr` packets under PAGE_BYTES.
local function send_lodr_list(si, q, flat_triples)
  if #flat_triples == 0 then
    transport.send_text("lodr", ',"si":' .. si .. ',"q":' .. q .. ',"l":[]')
    return
  end
  local limit = PAGE_BYTES - 256
  local chunk, chars = {}, 0
  for i = 1, #flat_triples, 3 do
    local s1 = tostring(flat_triples[i])
    local s2 = tostring(flat_triples[i + 1])
    local s3 = tostring(flat_triples[i + 2])
    local add = #s1 + #s2 + #s3 + 3
    if #chunk > 0 and chars + add > limit then
      transport.send_text("lodr", ',"si":' .. si .. ',"q":' .. q .. ',"l":[' .. table.concat(chunk, ",") .. ']')
      chunk, chars = {}, 0
    end
    chunk[#chunk + 1] = s1
    chunk[#chunk + 1] = s2
    chunk[#chunk + 1] = s3
    chars = chars + add
  end
  if #chunk > 0 then
    transport.send_text("lodr", ',"si":' .. si .. ',"q":' .. q .. ',"l":[' .. table.concat(chunk, ",") .. ']')
  end
end

local function build_lodr_pages(all_revs)
  local items = {}
  for rk, rev in pairs(all_revs or {}) do
    if type(rev) == "number" and rev > 0 then
      local rxs, rys = string.match(rk, "^(%-?%d+),(%-?%d+)$")
      if rxs and rys then
        items[#items + 1] = { tonumber(rxs), tonumber(rys), math.floor(rev) }
      end
    end
  end
  table.sort(items, function(a, b)
    if a[2] ~= b[2] then
      return a[2] < b[2]
    end
    return a[1] < b[1]
  end)
  if #items == 0 then
    return { "" }
  end
  local limit = PAGE_BYTES - 256
  local pages, chunk, chars = {}, {}, 0
  for i = 1, #items do
    local it = items[i]
    local s1, s2, s3 = tostring(it[1]), tostring(it[2]), tostring(it[3])
    local add = #s1 + #s2 + #s3 + 3
    if #chunk > 0 and chars + add > limit then
      pages[#pages + 1] = table.concat(chunk, ",")
      chunk, chars = {}, 0
    end
    chunk[#chunk + 1] = s1
    chunk[#chunk + 1] = s2
    chunk[#chunk + 1] = s3
    chars = chars + add
  end
  if #chunk > 0 then
    pages[#pages + 1] = table.concat(chunk, ",")
  end
  return pages
end

local function build_lodm_pages_from_rows(rows)
  local cys = {}
  for cy in pairs(rows) do
    cys[#cys + 1] = cy
  end
  table.sort(cys)
  local limit = PAGE_BYTES - 256
  local pages, cur, cur_bytes = {}, {}, 0

  local function flush_page()
    if #cur > 0 then
      pages[#pages + 1] = table.concat(cur, ",")
      cur, cur_bytes = {}, 0
    end
  end

  local function push_row_str(row_str)
    local add = #row_str + (#cur > 0 and 1 or 0)
    if #cur > 0 and cur_bytes + add > limit then
      flush_page()
    end
    cur[#cur + 1] = row_str
    cur_bytes = cur_bytes + #row_str + (#cur > 1 and 1 or 0)
  end

  for _, cy in ipairs(cys) do
    local xs = rows[cy]
    table.sort(xs)
    local prefix = "[" .. cy
    local segs, seg_bytes = {}, #prefix + 1
    local run_start, run_count
    local i = 1
    while i <= #xs do
      local cx = xs[i]
      if run_start == nil then
        run_start, run_count = cx, 1
      elseif cx == run_start + run_count then
        run_count = run_count + 1
      elseif cx > run_start + run_count then
        local tok = "," .. run_start .. "," .. run_count
        if #segs > 0 and seg_bytes + #tok > limit then
          push_row_str(prefix .. table.concat(segs) .. "]")
          segs, seg_bytes = {}, #prefix + 1
        end
        segs[#segs + 1] = tok
        seg_bytes = seg_bytes + #tok
        run_start, run_count = cx, 1
      end
      i = i + 1
    end
    if run_start ~= nil then
      local tok = "," .. run_start .. "," .. run_count
      if #segs > 0 and seg_bytes + #tok > limit then
        push_row_str(prefix .. table.concat(segs) .. "]")
        segs, seg_bytes = {}, #prefix + 1
      end
      segs[#segs + 1] = tok
    end
    if #segs > 0 then
      push_row_str(prefix .. table.concat(segs) .. "]")
    end
  end
  flush_page()
  if #pages == 0 then
    pages[1] = ""
  end
  return pages
end

-- Runs one step of `s.lod.map_job`, slicing `get_chunks()` scans across ticks and sending `lodm`/`lodr`.
local function map_step(l, force, share)
  local job = l.map_job
  if not job then
    return
  end
  local surface = game.get_surface(job.si)
  if not (surface and surface.valid) then
    l.map_job = nil
    map_iter, map_iter_key = nil, nil
    return
  end
  if not job.pages then
    local key = job.si .. ":" .. job.q
    -- `storage` changes only on storage-held signals: rows being nil (a new job, or invalidate_map_job)
    -- starts the scan over. The iterator is module state a loading or joining peer lacks, so a missing
    -- one only rebuilds the iterator and skips the `job.scanned` chunks already in `job.rows`
    -- (get_chunks() lists the same chunks in the same order on every peer).
    if not job.rows then
      job.rows = {}
      job.scanned = 0
      map_iter = nil
    end
    if map_iter == nil or map_iter_key ~= key then
      map_iter = surface.get_chunks()
      map_iter_key = key
      map_skipped = 0
    end
    -- Skip the chunks `job.rows` already covers a slice a tick (MAP_SCAN_PER_TICK iterator calls at most),
    -- so a loaded save or a joining peer on a big map never makes one huge call burst. No storage write and
    -- no budget spend here: only the pacing differs between peers, never the result.
    local want = job.scanned or 0
    local skip_used = 0
    if map_skipped < want then
      local n = 0
      while map_skipped < want and n < MAP_SCAN_PER_TICK do
        n = n + 1
        map_skipped = map_skipped + 1
        if not map_iter() then
          map_skipped = want
          break
        end
      end
      skip_used = n
      if map_skipped < want then
        return
      end
    end
    if not budget.can(1, "lod", share or lod_share()) then
      return
    end
    local scanned = 0
    local done = false
    while scanned + skip_used < MAP_SCAN_PER_TICK do
      local chunk = map_iter()
      if not chunk then
        done = true
        break
      end
      scanned = scanned + 1
      local cx, cy = chunk.x, chunk.y
      if map.chunk_charted(surface, force, cx, cy) then
        local r = job.rows[cy]
        if not r then
          r = {}
          job.rows[cy] = r
        end
        r[#r + 1] = cx
      end
    end
    job.scanned = (job.scanned or 0) + scanned
    map_skipped = job.scanned
    budget.spend(math.max(1, math.ceil(scanned / 256)), "lod")
    if not done then
      return
    end
    map_iter, map_iter_key = nil, nil
    job.pages = build_lodm_pages_from_rows(job.rows)
    job.rev_pages = build_lodr_pages(world.all_region_revs(job.si))
    job.rows = nil
    job.idx = 1
    job.rev_idx = 1
    l.map_dirty = nil
  end
  local sent = 0
  local parts = #job.pages
  while job.idx <= parts and sent < MAP_PAGES_PER_TICK and transport.backlog() < MAX_BACKLOG do
    if sent > 0 and not budget.can(1, "lod", share or lod_share()) then
      return
    end
    if sent > 0 then
      budget.spend(1, "lod")
    end
    transport.send_text("lodm", ',"si":' .. job.si .. ',"q":' .. job.q .. ',"part":' .. job.idx
      .. ',"parts":' .. parts .. ',"w":[' .. job.pages[job.idx] .. ']')
    job.idx = job.idx + 1
    sent = sent + 1
  end
  if job.idx > parts then
    local rparts = #job.rev_pages
    while job.rev_idx <= rparts and transport.backlog() < MAX_BACKLOG do
      transport.send_text("lodr", ',"si":' .. job.si .. ',"q":' .. job.q .. ',"l":[' .. job.rev_pages[job.rev_idx] .. ']')
      job.rev_idx = job.rev_idx + 1
    end
    if job.rev_idx > rparts then
      l.map_job = nil
    end
  end
end

local function sample_tiles_rle(surface, x0, y0, n, res, dst)
  local half = math.floor(res / 2)
  local tl = dst or {}
  local k = 0
  local cur_id, cur_count = nil, 0
  for cy_i = 0, n - 1 do
    local ty = y0 + cy_i * res + half
    for cx_i = 0, n - 1 do
      local tx = x0 + cx_i * res + half
      local tile = surface.get_tile(tx, ty)
      local tid = (tile and tile.valid) and registry.tile_id(tile.name) or 1
      if tid == cur_id then
        cur_count = cur_count + 1
      else
        if cur_id ~= nil then
          k = k + 1
          tl[k] = cur_id
          k = k + 1
          tl[k] = cur_count
        end
        cur_id, cur_count = tid, 1
      end
    end
  end
  if cur_id ~= nil then
    k = k + 1
    tl[k] = cur_id
    k = k + 1
    tl[k] = cur_count
  end
  return tl, k
end

local function read_pollutant_name(surface)
  local k = surface.pollutant_type
  return k and k.name or false
end

local function read_bounding_box(entity)
  return entity.bounding_box
end

local function chunk_is_generated(surface, cx, cy, o34)
  if o34 then
    chunk_pos_scratch[1] = cx
    chunk_pos_scratch[2] = cy
    return surface.is_chunk_generated(chunk_pos_scratch)
  end
  return surface.is_chunk_generated({ cx, cy })
end

local function chunk_ttl(cx, cy, o34)
  if o34 then
    return LOD_CACHE_TTL + (cx * 31 + cy * 17) % TTL_JITTER_MOD
  end
  return LOD_CACHE_TTL
end

local function is_expired(entry, cx, cy, o34)
  local now = game.tick
  if o34 then
    local exp = entry.exp
    if exp ~= nil then
      return now >= exp
    end
    return now - (entry.tick or 0) >= chunk_ttl(cx, cy, true)
  end
  return now - (entry.tick or 0) >= LOD_CACHE_TTL
end

local function chunk_pollution(surface, cx, cy, o34)
  if not o34 then
    local okk, kind = pcall(function()
      local k = surface.pollutant_type
      return k and k.name
    end)
    if okk and kind ~= nil and kind ~= "pollution" then
      return nil
    end
    local okp, p = pcall(surface.get_pollution, { cx * CHUNK + 16, cy * CHUNK + 16 })
    if okp and p and p >= 0.5 then
      return math.floor(p + 0.5)
    end
    return nil
  end
  local si = surface.index
  local kind = surface_pollutant[si]
  if kind == nil then
    local okk, k = pcall(read_pollutant_name, surface)
    kind = (okk and k) or false
    surface_pollutant[si] = kind
  end
  if kind ~= false and kind ~= "pollution" then
    return nil
  end
  pol_pos[1] = cx * CHUNK + 16
  pol_pos[2] = cy * CHUNK + 16
  local okp, p = pcall(surface.get_pollution, pol_pos)
  if okp and p and p >= 0.5 then
    return math.floor(p + 0.5)
  end
  return nil
end

local function lod_key(si, cx, cy, res)
  return si .. "," .. cx .. "," .. cy .. "," .. res
end

local function put_overlay_cache(key, entry, cx, cy, o34)
  entry.body_suffix = entry.body_suffix or (',"tl":[' .. entry.tl_str .. '],"el":[' .. entry.el_str .. ']')
  if not o34 then
    if not overlay_cache[key] then
      while ov_cached >= LOD_CACHE_MAX and ov_head <= ov_tail do
        local oldk = ov_order[ov_head]
        ov_order[ov_head] = nil
        ov_head = ov_head + 1
        if oldk and overlay_cache[oldk] then
          overlay_cache[oldk] = nil
          ov_cached = ov_cached - 1
        end
      end
      if ov_cached >= LOD_CACHE_MAX then
        overlay_cache, ov_cached = {}, 0
        ov_order, ov_head, ov_tail = {}, 1, 0
      end
      ov_cached = ov_cached + 1
    end
    ov_tail = ov_tail + 1
    ov_order[ov_tail] = key
    overlay_cache[key] = entry
    return
  end
  entry.tl_str = nil
  entry.el_str = nil
  local now = game.tick
  entry.exp = now + chunk_ttl(cx, cy, true)
  local old = overlay_cache[key]
  if old then
    if old.seq then
      ov_order[old.seq] = nil
    end
  else
    local exp_steps = 0
    while ov_head <= ov_tail and exp_steps < PRUNE_EXPIRE_SLICE do
      local oldk = ov_order[ov_head]
      if oldk == nil then
        ov_head = ov_head + 1
      else
        local oe = overlay_cache[oldk]
        if not oe or (oe.exp ~= nil and now >= oe.exp) or (oe.exp == nil and now - (oe.tick or 0) >= LOD_CACHE_TTL) then
          ov_order[ov_head] = nil
          ov_head = ov_head + 1
          if oe then
            overlay_cache[oldk] = nil
            ov_cached = math.max(0, ov_cached - 1)
          end
          exp_steps = exp_steps + 1
        else
          break
        end
      end
    end
    while ov_cached >= LOD_CACHE_MAX and ov_head <= ov_tail do
      local oldk = ov_order[ov_head]
      ov_order[ov_head] = nil
      ov_head = ov_head + 1
      if oldk and overlay_cache[oldk] then
        overlay_cache[oldk] = nil
        ov_cached = math.max(0, ov_cached - 1)
      end
    end
    if ov_cached >= LOD_CACHE_MAX then
      overlay_cache, ov_cached = {}, 0
      ov_order, ov_head, ov_tail = {}, 1, 0
    end
    ov_cached = ov_cached + 1
  end
  if ov_head > ov_tail then
    ov_head, ov_tail = 1, 0
  end
  ov_tail = ov_tail + 1
  entry.seq = ov_tail
  ov_order[ov_tail] = key
  overlay_cache[key] = entry
end

local function prune_storage_lod(tbl)
  local now = game.tick
  local keep = 0
  tbl._o, tbl._h, tbl._t = nil, nil, nil
  for k, v in pairs(tbl) do
    if k ~= "n" then
      if type(v) == "table" and now - (v.tick or 0) < LOD_CACHE_TTL then
        keep = keep + 1
      else
        tbl[k] = nil
      end
    end
  end
  if keep > LOD_CACHE_MAX then
    local entries = {}
    for k, v in pairs(tbl) do
      if k ~= "n" and type(v) == "table" then
        entries[#entries + 1] = { k, v.tick or 0 }
      end
    end
    table.sort(entries, function(a, b)
      if a[2] ~= b[2] then
        return a[2] < b[2]
      end
      return a[1] < b[1]
    end)
    local drop = math.floor(#entries / 2)
    for i = 1, drop do
      tbl[entries[i][1]] = nil
      keep = keep - 1
    end
  end
  tbl.n = keep
end

local function lod_meta_hit(key, cur_rv, cx, cy, o34)
  local tbl = storage.f3d_lod
  local m = tbl and tbl[key]
  if not m or m.rv ~= cur_rv then
    return nil
  end
  if o34 then
    if m.vis ~= nil and m.vis ~= 1 then
      return nil
    end
    if is_expired(m, cx, cy, true) then
      return nil
    end
    return m
  end
  if game.tick - m.tick < LOD_CACHE_TTL then
    return m
  end
  return nil
end

local function remember_lod_meta(key, cur_rv, count, cx, cy, o34)
  local tbl = storage.f3d_lod
  if not tbl then
    tbl = o34 and { n = 0, _o = {}, _h = 1, _t = 0 } or { n = 0 }
    storage.f3d_lod = tbl
  elseif o34 and not tbl._o then
    tbl._o, tbl._h, tbl._t = {}, 1, 0
  end
  if not o34 then
    if not tbl[key] then
      tbl.n = (tbl.n or 0) + 1
      if tbl.n > LOD_CACHE_MAX then
        prune_storage_lod(tbl)
        tbl.n = (tbl.n or 0) + 1
      end
    end
    tbl[key] = { tick = game.tick, rv = cur_rv, count = count }
    return
  end
  local now = game.tick
  local exp = now + chunk_ttl(cx, cy, true)
  local existing = tbl[key]
  if existing then
    if existing.seq then
      tbl._o[existing.seq] = nil
    end
    existing.tick = now
    existing.rv = cur_rv
    existing.count = count
    existing.vis = 1
    existing.exp = exp
  else
    local exp_steps = 0
    while tbl._h <= tbl._t and exp_steps < PRUNE_EXPIRE_SLICE do
      local oldk = tbl._o[tbl._h]
      if oldk == nil then
        tbl._h = tbl._h + 1
      else
        local om = tbl[oldk]
        if not om or (om.exp ~= nil and now >= om.exp) or (om.exp == nil and now - (om.tick or 0) >= LOD_CACHE_TTL) then
          tbl._o[tbl._h] = nil
          tbl._h = tbl._h + 1
          if om then
            tbl[oldk] = nil
            tbl.n = math.max(0, (tbl.n or 1) - 1)
          end
          exp_steps = exp_steps + 1
        else
          break
        end
      end
    end
    while (tbl.n or 0) >= LOD_CACHE_MAX and tbl._h <= tbl._t do
      local oldk = tbl._o[tbl._h]
      tbl._o[tbl._h] = nil
      tbl._h = tbl._h + 1
      if oldk and tbl[oldk] then
        tbl[oldk] = nil
        tbl.n = math.max(0, (tbl.n or 1) - 1)
      end
    end
    if (tbl.n or 0) >= LOD_CACHE_MAX then
      local keep = 0
      for k, v in pairs(tbl) do
        if k ~= "n" and k ~= "_o" and k ~= "_h" and k ~= "_t" then
          if type(v) == "table" and ((v.exp ~= nil and now < v.exp) or (v.exp == nil and now - (v.tick or 0) < LOD_CACHE_TTL)) then
            keep = keep + 1
          else
            tbl[k] = nil
          end
        end
      end
      if keep >= LOD_CACHE_MAX then
        for k in pairs(tbl) do
          if k ~= "n" and k ~= "_o" and k ~= "_h" and k ~= "_t" then
            tbl[k] = nil
          end
        end
        keep = 0
        tbl._o, tbl._h, tbl._t = {}, 1, 0
      end
      tbl.n = keep
    end
    tbl.n = (tbl.n or 0) + 1
    existing = { tick = now, rv = cur_rv, count = count, vis = 1, exp = exp }
    tbl[key] = existing
  end
  if tbl._h > tbl._t then
    tbl._h, tbl._t = 1, 0
  end
  tbl._t = tbl._t + 1
  existing.seq = tbl._t
  tbl._o[tbl._t] = key
end

local function record_latency(queued_tick)
  M.counts.completed = M.counts.completed + 1
  if queued_tick then
    local lat = math.max(0, game.tick - queued_tick)
    M.counts.last_latency = lat
    if lat > M.counts.max_latency then
      M.counts.max_latency = lat
    end
  end
end

local function update_oldest_age(l)
  if not l then
    M.counts.oldest_age = 0
    return
  end
  local oldest = l.job and l.job.queued or nil
  local qhead = l.queue and l.head and l.queue[l.head]
  local qt = qhead and qhead[3]
  if qt then
    oldest = oldest and math.min(oldest, qt) or qt
  end
  if oldest then
    local age = math.max(0, game.tick - oldest)
    M.counts.oldest_age = age
    if age > M.counts.max_oldest_age then
      M.counts.max_oldest_age = age
    end
  else
    M.counts.oldest_age = 0
  end
end

local function send_lod_chunk(si, cx, cy, res, rv, tl_str, el_str, pol)
  local pol_field = (pol and pol >= 1) and (',"pol":' .. pol) or ""
  transport.send_text("lod", ',"si":' .. si .. ',"cx":' .. cx .. ',"cy":' .. cy .. ',"res":' .. res
    .. ',"rv":' .. rv .. pol_field .. ',"tl":[' .. tl_str .. '],"el":[' .. el_str .. ']')
end

local function send_lod_chunk_cached(si, cx, cy, res, rv, hit, pol)
  local pol_field = (pol and pol >= 1) and (',"pol":' .. pol) or ""
  transport.send_text("lod", ',"si":' .. si .. ',"cx":' .. cx .. ',"cy":' .. cy .. ',"res":' .. res
    .. ',"rv":' .. rv .. pol_field .. hit.body_suffix)
end

local function send_lod_none(si, cx, cy, res)
  transport.send_text("lod", ',"si":' .. si .. ',"cx":' .. cx .. ',"cy":' .. cy .. ',"res":' .. res .. ',"none":1')
end

local function sample_macro_chunk(surface, force, si, cx, cy, res, meta_hit)
  local o34 = lod034()
  if not (map.chunk_charted(surface, force, cx, cy) and chunk_is_generated(surface, cx, cy, o34)) then
    send_lod_none(si, cx, cy, res)
    return 1
  end
  local fg = perf.on("lod_cache_resume")
  local cache_on = fg or o34
  local key = lod_key(si, cx, cy, res)
  local cur_rv = world.rev(si, cx .. "," .. cy)
  local n = CHUNK / res
  local cells = n * n
  local one_search = perf.on("lod_one_search") and true or false
  if cache_on then
    local hit = overlay_cache[key]
    if hit and hit.rv == cur_rv and hit.one == one_search and (not o34 or hit.vis == 1) and not is_expired(hit, cx, cy, o34) then
      M.counts.cache_hits = M.counts.cache_hits + 1
      send_lod_chunk_cached(si, cx, cy, res, cur_rv, hit, chunk_pollution(surface, cx, cy, o34))
      if not (o34 and meta_hit) then
        remember_lod_meta(key, cur_rv, nil, cx, cy, o34)
      end
      if meta_hit then
        return 1
      end
      return 1 + math.ceil(cells / budget.TILES_PER_UNIT) + (hit.empty and 0 or cells)
    end
    M.counts.cache_misses = M.counts.cache_misses + 1
  end
  local x0, y0 = cx * CHUNK, cy * CHUNK
  local tl_str
  if o34 then
    local tl, tn = sample_tiles_rle(surface, x0, y0, n, res, tl_scratch)
    tl_str = table.concat(tl, ",", 1, tn)
  else
    tl_str = table.concat(sample_tiles_rle(surface, x0, y0, n, res), ",")
  end
  local rv = cur_rv
  local excluded = registry.excluded_types()
  local pol = chunk_pollution(surface, cx, cy, o34)
  local area
  if o34 then
    area_box_scratch[1][1] = x0
    area_box_scratch[1][2] = y0
    area_box_scratch[2][1] = x0 + CHUNK
    area_box_scratch[2][2] = y0 + CHUNK
    area_filter_scratch.type = excluded
  else
    area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } }
  end
  local cell_area_tiles = res * res
  local count_cap = res == 8 and 16 or (res == 16 and 32 or COUNT_CAP)
  local el = o34 and el_scratch or {}
  local el_n = 0
  local cur_pid, cur_flags, cur_count = nil, nil, 0
  if one_search then
    local all_found = surface.find_entities_filtered(o34 and area_filter_scratch or { area = area, type = excluded, invert = true })
    if #all_found == 0 then
      local el_str = "0,0," .. cells
      if cache_on then
        put_overlay_cache(key, { rv = rv, vis = o34 and 1 or nil, tick = game.tick, tl_str = tl_str, el_str = el_str, empty = true, one = one_search }, cx, cy, o34)
        if not (o34 and meta_hit) then
          remember_lod_meta(key, rv, nil, cx, cy, o34)
        end
      end
      send_lod_chunk(si, cx, cy, res, rv, tl_str, el_str, pol)
      return (cache_on and meta_hit) and 1 or (1 + math.ceil(cells / budget.TILES_PER_UNIT))
    end
    local cell_best, cell_cnt
    if o34 then
      cell_best, cell_cnt = macro_best_scratch, macro_cnt_scratch
      for idx = 1, cells do
        cell_best[idx] = nil
        cell_cnt[idx] = 0
      end
    else
      cell_best, cell_cnt = {}, {}
      for idx = 1, cells do
        cell_cnt[idx] = 0
      end
    end
    for _, e in pairs(all_found) do
      local pos = e.position
      local px, py = pos.x, pos.y
      local info = proto_info(e.name)
      if info then
        local i1 = math.max(0, math.floor((px - info.hw - x0) / res))
        local i2 = math.min(n - 1, math.floor((px + info.hw - x0 - 0.001) / res))
        local j1 = math.max(0, math.floor((py - info.hh - y0) / res))
        local j2 = math.min(n - 1, math.floor((py + info.hh - y0 - 0.001) / res))
        for j = j1, j2 do
          local row_off = j * n
          for i = i1, i2 do
            local idx = row_off + i + 1
            cell_cnt[idx] = cell_cnt[idx] + 1
            local best = cell_best[idx]
            if not best or info.prio > best.prio or (info.prio == best.prio and info.id < best.id) then
              cell_best[idx] = info
            end
          end
        end
      else
        local ci = math.floor((px - x0) / res)
        local cj = math.floor((py - y0) / res)
        if ci >= 0 and ci < n and cj >= 0 and cj < n then
          local idx = cj * n + ci + 1
          cell_cnt[idx] = cell_cnt[idx] + 1
        end
      end
    end
    for idx = 1, cells do
      local best = cell_best[idx]
      local pid, flags = 0, 0
      if best then
        local total = math.min(COUNT_CAP, cell_cnt[idx])
        local cov = math.min(1, best.area / cell_area_tiles)
        local density = math.max(1, math.min(15, math.floor(math.max(cov, math.min(1, total / count_cap)) * 14 + 1)))
        pid = best.id
        flags = density + best.glow * 16 + best.cat * 64
      end
      if pid == cur_pid and flags == cur_flags then
        cur_count = cur_count + 1
      else
        if cur_pid ~= nil then
          el_n = el_n + 1
          el[el_n] = cur_pid
          el_n = el_n + 1
          el[el_n] = cur_flags
          el_n = el_n + 1
          el[el_n] = cur_count
        end
        cur_pid, cur_flags, cur_count = pid, flags, 1
      end
    end
  else
    local has_any
    if o34 then
      area_has_any_scratch.type = excluded
      has_any = surface.count_entities_filtered(area_has_any_scratch)
    else
      has_any = surface.count_entities_filtered({ area = area, type = excluded, invert = true, limit = 1 })
    end
    if has_any == 0 then
      local el_str = "0,0," .. cells
      if cache_on then
        put_overlay_cache(key, { rv = rv, vis = o34 and 1 or nil, tick = game.tick, tl_str = tl_str, el_str = el_str, empty = true, one = one_search }, cx, cy, o34)
        if not (o34 and meta_hit) then
          remember_lod_meta(key, rv, nil, cx, cy, o34)
        end
      end
      send_lod_chunk(si, cx, cy, res, rv, tl_str, el_str, pol)
      return (cache_on and meta_hit) and 1 or (1 + math.ceil(cells / budget.TILES_PER_UNIT))
    end
    for cy_i = 0, n - 1 do
      local ay0 = y0 + cy_i * res
      for cx_i = 0, n - 1 do
        local ax0 = x0 + cx_i * res
        local found
        if o34 then
          cell_box_scratch[1][1] = ax0
          cell_box_scratch[1][2] = ay0
          cell_box_scratch[2][1] = ax0 + res
          cell_box_scratch[2][2] = ay0 + res
          cell_filter_scratch.type = excluded
          found = surface.find_entities_filtered(cell_filter_scratch)
        else
          local cell_box = { { ax0, ay0 }, { ax0 + res, ay0 + res } }
          found = surface.find_entities_filtered({ area = cell_box, type = excluded, invert = true, limit = MACRO_LIMIT })
        end
        local best
        for _, e in pairs(found) do
          local info = proto_info(e.name)
          if info and (not best or info.prio > best.prio or (info.prio == best.prio and info.id < best.id)) then
            best = info
          end
        end
        local pid, flags = 0, 0
        if best then
          local total = #found
          if total >= MACRO_LIMIT then
            if o34 then
              cell_count_filter_scratch.type = excluded
              total = surface.count_entities_filtered(cell_count_filter_scratch)
            else
              total = surface.count_entities_filtered({ area = { { ax0, ay0 }, { ax0 + res, ay0 + res } }, type = excluded, invert = true, limit = COUNT_CAP })
            end
          end
          local cov = math.min(1, best.area / cell_area_tiles)
          local density = math.max(1, math.min(15, math.floor(math.max(cov, math.min(1, total / count_cap)) * 14 + 1)))
          pid = best.id
          flags = density + best.glow * 16 + best.cat * 64
        end
        if pid == cur_pid and flags == cur_flags then
          cur_count = cur_count + 1
        else
          if cur_pid ~= nil then
            el_n = el_n + 1
            el[el_n] = cur_pid
            el_n = el_n + 1
            el[el_n] = cur_flags
            el_n = el_n + 1
            el[el_n] = cur_count
          end
          cur_pid, cur_flags, cur_count = pid, flags, 1
        end
      end
    end
  end
  if cur_pid ~= nil then
    el_n = el_n + 1
    el[el_n] = cur_pid
    el_n = el_n + 1
    el[el_n] = cur_flags
    el_n = el_n + 1
    el[el_n] = cur_count
  end
  local el_str = table.concat(el, ",", 1, el_n)
  if cache_on then
    put_overlay_cache(key, { rv = rv, vis = o34 and 1 or nil, tick = game.tick, tl_str = tl_str, el_str = el_str, empty = false, one = one_search }, cx, cy, o34)
    if not (o34 and meta_hit) then
      remember_lod_meta(key, rv, nil, cx, cy, o34)
    end
  end
  send_lod_chunk(si, cx, cy, res, rv, tl_str, el_str, pol)
  return (cache_on and meta_hit) and 1 or (1 + math.ceil(cells / budget.TILES_PER_UNIT) + cells)
end

local function strips_for(count, res)
  if count <= 120 then
    return 1
  elseif count <= 280 then
    return 2
  elseif count <= 640 then
    return 4
  elseif count <= 1400 or res == 4 then
    return 8
  end
  return 16
end

local function fine_price(job, o34)
  local cache_on = perf.on("lod_cache_resume") or o34
  if o34 and job.dirty then
    return 2
  end
  if cache_on and job.cached then
    return 1
  end
  if job.step < 0 then
    return 2
  elseif job.step == 0 then
    local n = CHUNK / job.res
    if o34 then
      return 1 + math.ceil((n * n) / budget.TILES_PER_UNIT)
    end
    return math.max(1, math.ceil((n * n) / budget.TILES_PER_UNIT))
  end
  if o34 then
    return 1 + math.ceil(math.max(1, job.count or 1) / math.max(1, job.strips))
  end
  return 1 + math.ceil((job.count or 1) / math.max(1, job.strips) / 16)
end

local function alloc_fine_scratch(port, id, o34)
  if o34 then
    local pool = fine_buf_pool[port]
    if pool then
      fine_buf_pool[port] = nil
      pool.id = id
      pool.tl_str = nil
      pool.cached = nil
      return pool
    end
  end
  return { id = id }
end

local function release_fine_scratch(port, o34)
  local sc = fine_scratches[port]
  fine_scratches[port] = nil
  if o34 and sc and sc.ep and not fine_buf_pool[port] then
    sc.id = nil
    sc.tl_str = nil
    sc.cached = nil
    fine_buf_pool[port] = sc
  end
end

local function init_fine_buf(dst, surface, x0, y0, n, res, o34)
  local cells = n * n
  if o34 then
    local tl, tn = sample_tiles_rle(surface, x0, y0, n, res, tl_scratch)
    dst.tl_str = table.concat(tl, ",", 1, tn)
    local ep, ef, prio, cov = dst.ep or {}, dst.ef or {}, dst.prio or {}, dst.cov or {}
    dst.ep, dst.ef, dst.prio, dst.cov = ep, ef, prio, cov
    for idx = 1, cells do
      ep[idx] = 0
      ef[idx] = 0
      prio[idx] = 0
      cov[idx] = 0
    end
    for idx = cells + 1, #ep do
      ep[idx] = nil
      ef[idx] = nil
      prio[idx] = nil
      cov[idx] = nil
    end
    return
  end
  dst.tl_str = table.concat(sample_tiles_rle(surface, x0, y0, n, res), ",")
  dst.ep, dst.ef, dst.prio, dst.cov = {}, {}, {}, {}
  for idx = 1, cells do
    dst.ep[idx] = 0
    dst.ef[idx] = 0
    dst.prio[idx] = 0
    dst.cov[idx] = 0
  end
end

local function run_fine_strip(dst, surface, x0, y0, n, res, step, strips, excluded, o34)
  local h = CHUNK / strips
  local ya = y0 + (step - 1) * h
  local yb = ya + h
  local found
  if o34 then
    strip_box_scratch[1][1] = x0
    strip_box_scratch[1][2] = ya
    strip_box_scratch[2][1] = x0 + CHUNK
    strip_box_scratch[2][2] = yb
    strip_filter_scratch.type = excluded
    found = surface.find_entities_filtered(strip_filter_scratch)
  else
    found = surface.find_entities_filtered({
      area = { { x0, ya }, { x0 + CHUNK, yb } },
      type = excluded,
      invert = true,
    })
  end
  local x_end, y_end = x0 + CHUNK, y0 + CHUNK
  for _, e in pairs(found) do
    local pos = e.position
    local px, py = pos.x, pos.y
    if (py >= ya and py < yb) or (step == 1 and py < y0) or (step == strips and py >= y_end) then
      local info = proto_info(e.name)
      if info then
        local bx1, by1 = px - info.hw, py - info.hh
        local bx2, by2 = px + info.hw, py + info.hh
        if bx2 > x0 and bx1 < x_end and by2 > y0 and by1 < y_end then
          local i1 = math.max(0, math.floor((bx1 - x0) / res))
          local i2 = math.min(n - 1, math.floor((bx2 - x0 - 0.001) / res))
          local j1 = math.max(0, math.floor((by1 - y0) / res))
          local j2 = math.min(n - 1, math.floor((by2 - y0 - 0.001) / res))
          for j = j1, j2 do
            local cy0 = y0 + j * res
            local oy = math.max(0, math.min(by2, cy0 + res) - math.max(by1, cy0))
            local row_off = j * n
            for i = i1, i2 do
              local cx0 = x0 + i * res
              local ox = math.max(0, math.min(bx2, cx0 + res) - math.max(bx1, cx0))
              local ov = ox * oy
              if ov <= 0 then
                ov = 0.25
              end
              local idx = row_off + i + 1
              dst.cov[idx] = dst.cov[idx] + ov
              local cur_p = dst.prio[idx]
              if info.prio > cur_p or (info.prio == cur_p and (dst.ep[idx] == 0 or info.id < dst.ep[idx])) then
                dst.prio[idx] = info.prio
                dst.ep[idx] = info.id
                dst.ef[idx] = info.glow * 16 + info.cat * 64
              end
            end
          end
        end
      end
    end
  end
end

local function finish_fine_buf(dst, n, res, o34)
  local cells = n * n
  local cell_area_tiles = res * res
  local el = o34 and el_scratch or {}
  local k = 0
  local cur_pid, cur_flags, cur_count = nil, nil, 0
  for idx = 1, cells do
    local pid = dst.ep[idx]
    local flags = 0
    if pid ~= 0 then
      local density = math.max(1, math.min(15, math.floor(math.min(1, dst.cov[idx] / cell_area_tiles) * 14 + 1)))
      flags = density + dst.ef[idx]
    end
    if pid == cur_pid and flags == cur_flags then
      cur_count = cur_count + 1
    else
      if cur_pid ~= nil then
        k = k + 1
        el[k] = cur_pid
        k = k + 1
        el[k] = cur_flags
        k = k + 1
        el[k] = cur_count
      end
      cur_pid, cur_flags, cur_count = pid, flags, 1
    end
  end
  if cur_pid ~= nil then
    k = k + 1
    el[k] = cur_pid
    k = k + 1
    el[k] = cur_flags
    k = k + 1
    el[k] = cur_count
  end
  return table.concat(el, ",", 1, k)
end

local function overlay_hit_valid(hit, cur_rv, cx, cy, surface, force)
  return hit ~= nil and hit.rv == cur_rv and hit.vis == 1
    and map.chunk_charted(surface, force, cx, cy)
    and not is_expired(hit, cx, cy, true)
end

local function fine_step_count_034(l, surface, force, job)
  local si, cx, cy, res = job.si, job.cx, job.cy, job.res
  local n = CHUNK / res
  local cells = n * n
  local x0, y0 = cx * CHUNK, cy * CHUNK
  local excluded = registry.excluded_types()
  local key = lod_key(si, cx, cy, res)
  local cur_rv = world.rev(si, cx .. "," .. cy)
  if not (map.chunk_charted(surface, force, cx, cy) and chunk_is_generated(surface, cx, cy, true)) then
    send_lod_none(si, cx, cy, res)
    record_latency(job.queued)
    l.job = nil
    return
  end
  job.gen = true
  local meta = lod_meta_hit(key, cur_rv, cx, cy, true)
  if meta then
    job.cached = true
    job.count = meta.count
    job.strips = (not job.count or job.count == 0) and 1 or strips_for(job.count, res)
    job.step = 0
    return
  end
  area_box_scratch[1][1] = x0
  area_box_scratch[1][2] = y0
  area_box_scratch[2][1] = x0 + CHUNK
  area_box_scratch[2][2] = y0 + CHUNK
  area_filter_scratch.type = excluded
  local total = surface.count_entities_filtered(area_filter_scratch)
  if total == 0 then
    local tl, tn = sample_tiles_rle(surface, x0, y0, n, res, tl_scratch)
    local tl_str = table.concat(tl, ",", 1, tn)
    local el_str = "0,0," .. cells
    M.counts.cache_misses = M.counts.cache_misses + 1
    put_overlay_cache(key, { rv = cur_rv, vis = 1, tick = game.tick, tl_str = tl_str, el_str = el_str, empty = true }, cx, cy, true)
    remember_lod_meta(key, cur_rv, 0, cx, cy, true)
    send_lod_chunk(si, cx, cy, res, cur_rv, tl_str, el_str, chunk_pollution(surface, cx, cy, true))
    record_latency(job.queued)
    l.job = nil
    return
  end
  job.count = total
  job.strips = strips_for(total, res)
  job.step = 0
end

local function fine_step_work_034(l, surface, force, job, port)
  local si, cx, cy, res = job.si, job.cx, job.cy, job.res
  local n = CHUNK / res
  local cells = n * n
  local x0, y0 = cx * CHUNK, cy * CHUNK
  local excluded = registry.excluded_types()
  local key = lod_key(si, cx, cy, res)
  local cur_rv = world.rev(si, cx .. "," .. cy)
  local id = key .. "@" .. (job.started or 0)
  if job.step == 0 then
    local hit = job.cached and overlay_cache[key] or nil
    if hit and overlay_hit_valid(hit, cur_rv, cx, cy, surface, force) then
      if not map.chunk_charted(surface, force, cx, cy) then
        send_lod_none(si, cx, cy, res)
      else
        M.counts.cache_hits = M.counts.cache_hits + 1
        send_lod_chunk_cached(si, cx, cy, res, cur_rv, hit, chunk_pollution(surface, cx, cy, true))
      end
      record_latency(job.queued)
      l.job = nil
      return
    else
      local sc = alloc_fine_scratch(port, id, true)
      init_fine_buf(sc, surface, x0, y0, n, res, true)
      fine_scratches[port] = sc
    end
    job.step = 1
    return
  end
  local sc = fine_scratches[port]
  if not (sc and sc.id == id) then
    local hit = job.cached and overlay_cache[key] or nil
    if hit and overlay_hit_valid(hit, cur_rv, cx, cy, surface, force) then
      sc = { id = id, cached = hit }
    else
      sc = alloc_fine_scratch(port, id, true)
      init_fine_buf(sc, surface, x0, y0, n, res, true)
      if job.count == nil or job.count > 0 then
        for prev = 1, job.step - 1 do
          run_fine_strip(sc, surface, x0, y0, n, res, prev, job.strips, excluded, true)
        end
      end
      M.counts.resumes = M.counts.resumes + 1
    end
    fine_scratches[port] = sc
  end
  if sc.cached then
    local hit = sc.cached
    release_fine_scratch(port, true)
    if not map.chunk_charted(surface, force, cx, cy) then
      send_lod_none(si, cx, cy, res)
      record_latency(job.queued)
      l.job = nil
      return
    end
    M.counts.cache_hits = M.counts.cache_hits + 1
    send_lod_chunk_cached(si, cx, cy, res, cur_rv, hit, chunk_pollution(surface, cx, cy, true))
    record_latency(job.queued)
    l.job = nil
    return
  end
  if job.count == nil or job.count > 0 then
    run_fine_strip(sc, surface, x0, y0, n, res, job.step, job.strips, excluded, true)
  end
  if job.step < job.strips then
    job.step = job.step + 1
    return
  end
  local tl_str = sc.tl_str
  local empty = job.count == 0
  local el_str = empty and ("0,0," .. cells) or finish_fine_buf(sc, n, res, true)
  release_fine_scratch(port, true)
  M.counts.cache_misses = M.counts.cache_misses + 1
  put_overlay_cache(key, { rv = cur_rv, vis = 1, tick = game.tick, tl_str = tl_str, el_str = el_str, empty = empty }, cx, cy, true)
  if not job.cached then
    remember_lod_meta(key, cur_rv, job.count, cx, cy, true)
  end
  send_lod_chunk(si, cx, cy, res, cur_rv, tl_str, el_str, chunk_pollution(surface, cx, cy, true))
  record_latency(job.queued)
  l.job = nil
end

local function fine_step(l, surface, force, o34)
  local fg = perf.on("lod_cache_resume")
  local cache_on = fg or o34
  local job = l.job
  local port = storage.f3d.client and storage.f3d.client.port or 0
  if cache_on and job.dirty then
    job.dirty = nil
    job.step = -1
    job.cached = nil
    job.gen = nil
    job.started = game.tick
    job.tl_str, job.ep, job.ef, job.prio, job.cov = nil, nil, nil, nil, nil
    release_fine_scratch(port, o34)
  end
  if o34 then
    if job.step < 0 then
      return fine_step_count_034(l, surface, force, job)
    end
    if not job.gen then
      if not chunk_is_generated(surface, job.cx, job.cy, true) then
        send_lod_none(job.si, job.cx, job.cy, job.res)
        record_latency(job.queued)
        l.job = nil
        return
      end
      job.gen = true
    end
    if not job.ep then
      return fine_step_work_034(l, surface, force, job, port)
    end
  end
  local si, cx, cy, res = job.si, job.cx, job.cy, job.res
  local n = CHUNK / res
  local cells = n * n
  local x0, y0 = cx * CHUNK, cy * CHUNK
  local excluded = registry.excluded_types()
  local key = lod_key(si, cx, cy, res)
  local cur_rv = world.rev(si, cx .. "," .. cy)
  local id = key .. "@" .. (job.started or 0)
  if job.step < 0 then
    if not (map.chunk_charted(surface, force, cx, cy) and surface.is_chunk_generated({ cx, cy })) then
      send_lod_none(si, cx, cy, res)
      l.job = nil
      return
    end
    if fg then
      local meta = lod_meta_hit(key, cur_rv)
      if meta then
        job.cached = true
        job.count = meta.count or 0
        job.strips = 1
        job.step = 0
        return
      end
    end
    local area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } }
    if surface.count_entities_filtered({ area = area, type = excluded, invert = true, limit = 1 }) == 0 then
      local tl_str = table.concat(sample_tiles_rle(surface, x0, y0, n, res), ",")
      local el_str = "0,0," .. cells
      if fg then
        M.counts.cache_misses = M.counts.cache_misses + 1
        put_overlay_cache(key, { rv = cur_rv, tick = game.tick, tl_str = tl_str, el_str = el_str, empty = true })
        remember_lod_meta(key, cur_rv, 0)
      end
      send_lod_chunk(si, cx, cy, res, cur_rv, tl_str, el_str, chunk_pollution(surface, cx, cy))
      if fg then
        record_latency(job.queued)
      end
      l.job = nil
      return
    end
    local total = surface.count_entities_filtered({ area = area, type = excluded, invert = true })
    job.count = total
    job.strips = strips_for(total, res)
    job.step = 0
    return
  end
  if not surface.is_chunk_generated({ cx, cy }) then
    send_lod_none(si, cx, cy, res)
    l.job = nil
    return
  end
  if fg and job.cached then
    local hit = overlay_cache[key]
    if hit and hit.rv == cur_rv and game.tick - hit.tick < LOD_CACHE_TTL then
      M.counts.cache_hits = M.counts.cache_hits + 1
      send_lod_chunk_cached(si, cx, cy, res, cur_rv, hit, chunk_pollution(surface, cx, cy))
      remember_lod_meta(key, cur_rv, job.count)
      record_latency(job.queued)
      l.job = nil
      return
    end
    M.counts.cache_misses = M.counts.cache_misses + 1
    local sc = { id = id }
    init_fine_buf(sc, surface, x0, y0, n, res)
    local strips = strips_for(job.count or 0, res)
    for step = 1, strips do
      run_fine_strip(sc, surface, x0, y0, n, res, step, strips, excluded)
    end
    local el_str = finish_fine_buf(sc, n, res)
    put_overlay_cache(key, { rv = cur_rv, tick = game.tick, tl_str = sc.tl_str, el_str = el_str, empty = false })
    remember_lod_meta(key, cur_rv, job.count)
    send_lod_chunk(si, cx, cy, res, cur_rv, sc.tl_str, el_str, chunk_pollution(surface, cx, cy))
    record_latency(job.queued)
    l.job = nil
    return
  end
  if fg and not job.ep then
    if job.step == 0 then
      local sc = { id = id }
      init_fine_buf(sc, surface, x0, y0, n, res)
      fine_scratches[port] = sc
      job.step = 1
      return
    end
    local sc = fine_scratches[port]
    if not (sc and sc.id == id) then
      sc = { id = id }
      init_fine_buf(sc, surface, x0, y0, n, res)
      for prev = 1, job.step - 1 do
        run_fine_strip(sc, surface, x0, y0, n, res, prev, job.strips, excluded)
      end
      fine_scratches[port] = sc
      M.counts.resumes = M.counts.resumes + 1
    end
    run_fine_strip(sc, surface, x0, y0, n, res, job.step, job.strips, excluded)
    if job.step < job.strips then
      job.step = job.step + 1
      return
    end
    fine_scratches[port] = nil
    local el_str = finish_fine_buf(sc, n, res)
    M.counts.cache_misses = M.counts.cache_misses + 1
    put_overlay_cache(key, { rv = cur_rv, tick = game.tick, tl_str = sc.tl_str, el_str = el_str, empty = false })
    remember_lod_meta(key, cur_rv, job.count)
    send_lod_chunk(si, cx, cy, res, cur_rv, sc.tl_str, el_str, chunk_pollution(surface, cx, cy))
    record_latency(job.queued)
    l.job = nil
    return
  end
  if job.step > 0 and not job.cov then
    job.step = 0
  end
  if job.step == 0 then
    init_fine_buf(job, surface, x0, y0, n, res)
    job.step = 1
    return
  end
  run_fine_strip(job, surface, x0, y0, n, res, job.step, job.strips, excluded)
  if job.step < job.strips then
    job.step = job.step + 1
    return
  end
  local el_str = finish_fine_buf(job, n, res, o34)
  if cache_on then
    put_overlay_cache(key, { rv = cur_rv, vis = o34 and 1 or nil, tick = game.tick, tl_str = job.tl_str, el_str = el_str, empty = false }, cx, cy, o34)
    remember_lod_meta(key, cur_rv, job.count, cx, cy, o34)
    record_latency(job.queued)
  end
  send_lod_chunk(si, cx, cy, res, cur_rv, job.tl_str, el_str, chunk_pollution(surface, cx, cy, o34))
  l.job = nil
end

function M.handle(cmd)
  if type(cmd) ~= "table" or not storage.f3d.client then
    return
  end
  local act = cmd.act
  if type(act) ~= "string" then
    return
  end
  if act == "stop" then
    local l = storage.f3d.lod
    if l then
      local o34 = lod034()
      if o34 then
        local rem = l.queue and math.max(0, #l.queue - (l.head or 1) + 1) or 0
        if l.job then
          rem = rem + 1
          local port = storage.f3d.client and storage.f3d.client.port or 0
          release_fine_scratch(port, true)
        end
        if rem > 0 then
          M.counts.canceled = M.counts.canceled + rem
        end
      end
      l.queue = nil
      l.head = nil
      l.job = nil
      if o34 then
        update_oldest_age(l)
      end
    end
    return
  end
  local surface = resolve_surface(cmd)
  if not surface then
    return
  end
  local si = surface.index
  local q = small_int(cmd.q, 0)
  if act == "map" then
    local l = state()
    l.map_si = si
    l.map_q = q
    l.map_dirty = nil
    map_iter, map_iter_key = nil, nil
    l.map_job = { si = si, q = q, rows = nil, scanned = 0, pages = nil, rev_pages = nil, idx = 1, rev_idx = 1 }
    return
  end
  if act == "revs" then
    local rg = cmd.rg
    local diff = {}
    if type(rg) == "table" then
      local count = math.min(#rg, MAX_REVS_ASK)
      for i = 1, count do
        local entry = rg[i]
        if type(entry) == "table" then
          local rx = region_in(entry[1])
          local ry = region_in(entry[2])
          local crev = small_int(entry[3], nil)
          if rx and ry and crev ~= nil then
            local srev = world.region_rev(si, rx, ry)
            if srev ~= crev then
              diff[#diff + 1] = rx
              diff[#diff + 1] = ry
              diff[#diff + 1] = srev
            end
          end
        end
      end
    end
    send_lodr_list(si, q, diff)
    return
  end
  if act == "want" then
    local res = small_int(cmd.res, 8)
    if not VALID_RES[res] then
      res = 8
    end
    local fg = perf.on("lod_cache_resume")
    local o34 = lod034()
    local cache_on = fg or o34
    local l = state()
    local keep_job = cache_on and l.job and not l.job.dirty and l.job.si == si and l.job.res == res
    local keep_key = keep_job and (l.job.cx .. "," .. l.job.cy) or nil
    local keep_found = false
    local old_queued
    if o34 and l.queue and l.head then
      if l.want_si == si and l.want_res == res then
        old_queued = {}
        for i = l.head, #l.queue do
          local qe = l.queue[i]
          if qe then
            old_queued[qe[1] .. "," .. qe[2]] = qe[3] or game.tick
          end
        end
      else
        local rem = #l.queue - l.head + 1
        if rem > 0 then
          M.counts.canceled = M.counts.canceled + rem
        end
      end
    end
    local queue = {}
    local seen = {}
    if type(cmd.c) == "table" then
      local limit = math.min(#cmd.c, MAX_WANT_SCAN)
      for i = 1, limit do
        if #queue >= MAX_WANT then
          break
        end
        local entry = cmd.c[i]
        if type(entry) == "table" then
          local cx = world.chunk_in(entry[1])
          local cy = world.chunk_in(entry[2])
          if cx and cy then
            local k = cx .. "," .. cy
            if not seen[k] then
              seen[k] = true
              if keep_key and k == keep_key then
                keep_found = true
              else
                local qt = old_queued and old_queued[k] or game.tick
                queue[#queue + 1] = cache_on and { cx, cy, qt } or { cx, cy }
              end
            end
          end
        end
      end
    end
    if o34 and old_queued then
      local dropped = 0
      for k in pairs(old_queued) do
        if not seen[k] then
          dropped = dropped + 1
        end
      end
      if dropped > 0 then
        M.counts.canceled = M.counts.canceled + dropped
      end
    end
    l.queue = queue
    l.head = 1
    if keep_found then
      M.counts.resumes = M.counts.resumes + 1
    else
      if o34 and l.job then
        M.counts.canceled = M.counts.canceled + 1
        local port = storage.f3d.client and storage.f3d.client.port or 0
        release_fine_scratch(port, true)
      end
      l.job = nil
    end
    l.want_si = si
    l.want_res = res
    if cache_on then
      update_oldest_age(l)
    end
    return
  end
end

function M.tick()
  local s = storage.f3d
  if not s or not s.client then
    return
  end
  local l = s.lod
  if not l then
    return
  end
  local o34 = lod034()
  local fg = perf.on("lod_cache_resume")
  local cache_on = fg or o34
  local busy = o34 and lod_busy(s) or false
  local share = lod_share(o34, s)
  local force = current_force()
  if l.map_job then
    local tp = profile.start()
    local ok, err = pcall(map_step, l, force, share)
    profile.stop("lod.map", tp)
    if not ok then
      l.map_job = nil
      transport.send_now({ t = "msg", text = "LOD map error: " .. tostring(err) })
    end
  end
  local fine_strips_done = 0
  local fine_chunks_done = 0
  local macro_chunks_done = 0
  local fine_strip_cap = busy and FINE_STRIPS_BUSY or FINE_STRIPS_PER_TICK
  local fine_chunk_cap = busy and FINE_CHUNKS_BUSY or FINE_CHUNKS_PER_TICK
  local macro_chunk_cap = busy and MACRO_CHUNKS_BUSY or MACRO_CHUNKS_PER_TICK
  local pace_on = perf.on("call_pace")
  local pace_lvl = pace_on and math.max(rate.level(), budget.pressure()) or 0
  while transport.backlog() < MAX_BACKLOG do
    if l.job then
      local jsurf = game.get_surface(l.job.si)
      if not (jsurf and jsurf.valid) then
        if o34 then
          M.counts.canceled = M.counts.canceled + 1
          local port = s.client and s.client.port or 0
          release_fine_scratch(port, true)
        end
        l.job = nil
        break
      end
      local was_step = l.job.step
      local p_strip_cap = pace_lvl >= 1 and 1 or FINE_STRIPS_PER_TICK
      if pace_on and fine_strips_done >= p_strip_cap then
        break
      end
      if o34 then
        if fine_strips_done >= fine_strip_cap then
          break
        end
        if was_step < 0 and fine_chunks_done >= fine_chunk_cap then
          break
        end
      end
      local price = fine_price(l.job, o34)
      if not budget.can(price, "lod", share) then
        break
      end
      budget.spend(price, "lod")
      local tp = profile.start()
      local ok, err = pcall(fine_step, l, jsurf, force, o34)
      profile.stop("lod.fine", tp)
      if not ok then
        if o34 then
          local port = s.client and s.client.port or 0
          release_fine_scratch(port, true)
        end
        l.job = nil
        transport.send_now({ t = "msg", text = "LOD error: " .. tostring(err) })
        break
      end
      if o34 or pace_on then
        fine_strips_done = fine_strips_done + 1
        if o34 and not l.job then
          fine_chunks_done = fine_chunks_done + 1
        end
      end
    else
      if pace_lvl >= 2 and budget.left() <= 0 then
        break
      end
      local entry = l.queue and l.queue[l.head]
      if not entry then
        l.queue, l.head = nil, nil
        break
      end
      local surface = l.want_si and game.get_surface(l.want_si)
      if not (surface and surface.valid) then
        if o34 and l.queue and l.head then
          local rem = math.max(0, #l.queue - l.head + 1)
          if rem > 0 then
            M.counts.canceled = M.counts.canceled + rem
          end
        end
        l.queue, l.head = nil, nil
        break
      end
      local res = l.want_res or 8
      if res >= 8 then
        if o34 and macro_chunks_done >= macro_chunk_cap then
          break
        end
        local n = CHUNK / res
        local meta_hit = false
        if cache_on then
          local cur_rv = world.rev(l.want_si, entry[1] .. "," .. entry[2])
          if o34 then
            if map.chunk_charted(surface, force, entry[1], entry[2]) and chunk_is_generated(surface, entry[1], entry[2], true) then
              meta_hit = lod_meta_hit(lod_key(l.want_si, entry[1], entry[2], res), cur_rv, entry[1], entry[2], true) ~= nil
            end
          else
            meta_hit = lod_meta_hit(lod_key(l.want_si, entry[1], entry[2], res), cur_rv) ~= nil
          end
        end
        local price = meta_hit and 1 or (2 + n * n)
        if not budget.can(price, "lod", share) then
          break
        end
        l.queue[l.head] = nil
        l.head = l.head + 1
        local tp = profile.start()
        local ok, spent = pcall(sample_macro_chunk, surface, force, l.want_si, entry[1], entry[2], res, meta_hit)
        profile.stop("lod.macro", tp)
        if not ok then
          l.queue, l.head = nil, nil
          transport.send_now({ t = "msg", text = "LOD error: " .. tostring(spent) })
          break
        end
        if cache_on then
          record_latency(entry[3])
        end
        budget.spend(spent, "lod")
        if o34 then
          macro_chunks_done = macro_chunks_done + 1
        end
      else
        if o34 and fine_chunks_done >= fine_chunk_cap then
          break
        end
        l.queue[l.head] = nil
        l.head = l.head + 1
        l.job = cache_on and {
          si = l.want_si, cx = entry[1], cy = entry[2], res = res, step = -1,
          started = game.tick, queued = entry[3] or game.tick,
        } or { si = l.want_si, cx = entry[1], cy = entry[2], res = res, step = -1 }
      end
    end
  end
  if cache_on then
    update_oldest_age(l)
  end
end

local function invalidate_map_job(si)
  local l = storage.f3d and storage.f3d.lod
  if not l then
    return
  end
  if l.map_job and l.map_job.si == si and not l.map_job.pages then
    l.map_job.rows = nil
    map_iter, map_iter_key = nil, nil
  elseif l.map_job and l.map_job.si == si and l.map_job.idx == 1 then
    l.map_job.pages = nil
    l.map_job.rev_pages = nil
    l.map_job.rows = nil
    map_iter, map_iter_key = nil, nil
  elseif l.map_job and l.map_job.si == si then
    l.map_dirty = true
  elseif l.map_si == si then
    l.map_dirty = true
  end
end

local function invalidate_chunk(si, cx, cy)
  local tbl = storage.f3d_lod
  local changed = false
  for _, res in ipairs(RES_LIST) do
    local key = lod_key(si, cx, cy, res)
    local ov = overlay_cache[key]
    if ov then
      if ov.seq then
        ov_order[ov.seq] = nil
      end
      overlay_cache[key] = nil
      ov_cached = math.max(0, ov_cached - 1)
      changed = true
    end
    local m = tbl and tbl[key]
    if m then
      if type(m) == "table" and m.seq and tbl._o then
        tbl._o[m.seq] = nil
      end
      tbl[key] = nil
      if tbl.n and tbl.n > 0 then
        tbl.n = tbl.n - 1
      end
      changed = true
    end
  end
  local l = storage.f3d and storage.f3d.lod
  if l and l.job and l.job.si == si and l.job.cx == cx and l.job.cy == cy then
    l.job.dirty = true
    l.job.gen = nil
    changed = true
  end
  if changed then
    M.counts.invalidations = M.counts.invalidations + 1
  end
end

local function invalidate_surface(si)
  surface_pollutant[si] = nil
  local prefix = si .. ","
  local plen = #prefix
  for k, ov in pairs(overlay_cache) do
    if k:sub(1, plen) == prefix then
      if ov and ov.seq then
        ov_order[ov.seq] = nil
      end
      overlay_cache[k] = nil
      ov_cached = math.max(0, ov_cached - 1)
    end
  end
  local tbl = storage.f3d_lod
  if tbl then
    for k, m in pairs(tbl) do
      if k ~= "n" and k ~= "_o" and k ~= "_h" and k ~= "_t" and k:sub(1, plen) == prefix then
        if type(m) == "table" and m.seq and tbl._o then
          tbl._o[m.seq] = nil
        end
        tbl[k] = nil
        if tbl.n and tbl.n > 0 then
          tbl.n = tbl.n - 1
        end
      end
    end
  end
  local l = storage.f3d and storage.f3d.lod
  if l and l.job and l.job.si == si then
    l.job.dirty = true
    l.job.gen = nil
  end
end

local function entity_touched(entity)
  local o34 = lod034()
  if not ((perf.on("lod_cache_resume") or o34) and entity and entity.valid) then
    return
  end
  local si = entity.surface.index
  local p = entity.position
  local x1, y1, x2, y2 = p.x, p.y, p.x, p.y
  local okb, box
  if o34 then
    okb, box = pcall(read_bounding_box, entity)
  else
    okb, box = pcall(function() return entity.bounding_box end)
  end
  if okb and box and box.left_top and box.right_bottom then
    x1 = math.min(x1, tonumber(box.left_top.x or box.left_top[1]) or x1)
    y1 = math.min(y1, tonumber(box.left_top.y or box.left_top[2]) or y1)
    x2 = math.max(x2, tonumber(box.right_bottom.x or box.right_bottom[1]) or x2)
    y2 = math.max(y2, tonumber(box.right_bottom.y or box.right_bottom[2]) or y2)
  end
  local info = proto_info(entity.name)
  if info then
    x1 = math.min(x1, p.x - info.hw)
    y1 = math.min(y1, p.y - info.hh)
    x2 = math.max(x2, p.x + info.hw)
    y2 = math.max(y2, p.y + info.hh)
  end
  local cx1, cy1 = math.floor(x1 / CHUNK), math.floor(y1 / CHUNK)
  local cx2 = math.max(cx1, math.floor((x2 - 0.001) / CHUNK))
  local cy2 = math.max(cy1, math.floor((y2 - 0.001) / CHUNK))
  for cy = cy1, cy2 do
    for cx = cx1, cx2 do
      invalidate_chunk(si, cx, cy)
    end
  end
end
tracker.listeners[#tracker.listeners + 1] = entity_touched

local function bump_and_invalidate(si, cx, cy)
  if world.bump_region(si, math.floor(cx / REGION), math.floor(cy / REGION)) == false then
    return
  end
  invalidate_map_job(si)
  if perf.on("lod_cache_resume") or lod034() then
    invalidate_chunk(si, cx, cy)
  end
end

function M.on_chunk_charted(event)
  local si = event.surface_index
  local pos = event.position
  if not (si and pos) then
    return
  end
  local cx = pos.x or pos[1]
  local cy = pos.y or pos[2]
  if cx and cy then
    bump_and_invalidate(si, cx, cy)
  end
end

function M.on_chunk_deleted(event)
  local si = event.surface_index
  local positions = event.positions
  if not (si and type(positions) == "table") then
    return
  end
  local cache_on = perf.on("lod_cache_resume") or lod034()
  local seen = {}
  local invalidated = false
  for _, pos in pairs(positions) do
    local cx = pos.x or pos[1]
    local cy = pos.y or pos[2]
    if cx and cy then
      local rx, ry = math.floor(cx / REGION), math.floor(cy / REGION)
      local rk = rx .. "," .. ry
      if not seen[rk] then
        seen[rk] = true
        world.bump_region(si, rx, ry)
      end
      if not invalidated then
        invalidated = true
        invalidate_map_job(si)
      end
      if cache_on then
        invalidate_chunk(si, cx, cy)
      end
    end
  end
end

local function hook_event(id, fn)
  if not id then
    return
  end
  local cur = script.get_event_handler(id)
  if cur and cur == hooked_events[id] then
    return
  end
  local before = cur
  local function wrapper(event)
    if before then
      before(event)
    end
    fn(event)
  end
  hooked_events[id] = wrapper
  script.on_event(id, wrapper)
end

local function on_tiles_invalidated(event)
  if not (perf.on("lod_cache_resume") or lod034()) then
    return
  end
  local si = event and event.surface_index
  if not (si and type(event.tiles) == "table") then
    return
  end
  local seen = {}
  for _, t in pairs(event.tiles) do
    local p = t.position
    if p then
      local cx = math.floor((p.x or p[1]) / CHUNK)
      local cy = math.floor((p.y or p[2]) / CHUNK)
      local k = cx .. "," .. cy
      if not seen[k] then
        seen[k] = true
        invalidate_chunk(si, cx, cy)
      end
    end
  end
end

function M.register()
  hook_event(defines.events.on_chunk_charted, M.on_chunk_charted)
  hook_event(defines.events.on_chunk_deleted, M.on_chunk_deleted)
  hook_event(defines.events.on_chunk_generated, function(event)
    if not (perf.on("lod_cache_resume") or lod034()) then
      return
    end
    local s, pos = event and event.surface, event and event.position
    if s and s.valid and pos then
      invalidate_chunk(s.index, pos.x or pos[1], pos.y or pos[2])
    end
  end)
  for _, id in ipairs({
    defines.events.on_player_built_tile,
    defines.events.on_robot_built_tile,
    defines.events.on_space_platform_built_tile,
    defines.events.on_player_mined_tile,
    defines.events.on_robot_mined_tile,
    defines.events.on_space_platform_mined_tile,
    defines.events.script_raised_set_tiles,
  }) do
    hook_event(id, on_tiles_invalidated)
  end
  local ok_up, id_up = pcall(function() return defines.events.on_entity_upgraded end)
  if ok_up and id_up then
    hook_event(id_up, function(event)
      if event and event.entity then
        entity_touched(event.entity)
      end
    end)
  end
  for _, ev_name in ipairs({ "on_surface_deleted", "on_surface_cleared" }) do
    local ok_ev, ev_id = pcall(function() return defines.events[ev_name] end)
    if ok_ev and ev_id then
      hook_event(ev_id, function(event)
        if (perf.on("lod_cache_resume") or lod034()) and event and event.surface_index then
          invalidate_surface(event.surface_index)
        end
      end)
    end
  end
end

return M
