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
local mp = require("scripts.mp")
local teams = require("scripts.map_teams")
local nests = require("scripts.nests")
local far_shore = require("scripts.far_shore")

local function lod034()
  return perf.F.opt_034_master == true and perf.F.lod_opt_034 == true
end

local M = {}

M.counts = {
  cache_hits = 0,
  cache_misses = 0,
  renewed = 0,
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
    "[Zenith] lod: hits=%d misses=%d renewed=%d canceled=%d resumes=%d inval=%d done=%d lat=%d/%d age=%d/%d",
    M.counts.cache_hits, M.counts.cache_misses, M.counts.renewed, M.counts.canceled, M.counts.resumes,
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

-- Narrow strips of land and rivers stay in the far cells (far_shore.lua); off: each cell the tile in its middle.
perf.OPTIONS.lod_shores = true
perf.ORDER[#perf.ORDER + 1] = "lod_shores"
-- A kept row past its minute stays while its chunk hasn't changed (still_good); off: such a chunk is read anew.
perf.OPTIONS.lod_keep_rows = true
perf.ORDER[#perf.ORDER + 1] = "lod_keep_rows"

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
local MAP_SCAN_BUSY = 256  -- one budget unit for exploration, even if bulk work has exhausted the tick
local LOD_CACHE_MAX = 4096
local LOD_CACHE_TTL = 3600
local LOD_KEEP = 36000  -- ticks after its reading for which a row may stay (lod_keep_rows)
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
-- Module-local per-chunk LOD snapshot/overlay cache and fine-chunk scratches (never persisted in `storage`).
local overlay_cache = {} -- "si,cx,cy,res" -> { rv, vis, tick, exp, tl_str, el_str, empty, body_suffix, seq }
local ov_order, ov_head, ov_tail, ov_cached = {}, 1, 0, 0
local fine_scratches = {} -- port -> { id, tl_str, ep, ef, prio, cov }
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

-- Keep only the completed chart near the player in the save. The 63x63 window
-- bounds even checkerboard terrain to 2016 runs per surface, with four surfaces
-- per client. The cache sits outside s.lod so a reconnect can use it.
local function remember_chart(si, force, rows)
  local s = storage.f3d
  local p = s.focus or { x = 0, y = 0 }
  local cx, cy = math.floor(p.x / CHUNK), math.floor(p.y / CHUNK)
  local cached = { x = cx, y = cy, force = force.name, tick = game.tick, rows = {} }
  for y = cy - 31, cy + 31 do
    local xs = rows[y] -- already sorted for lodm
    if xs then
      local runs = {}
      -- Jump past the rest of a long explored row before copying local runs.
      local lo, hi = 1, #xs + 1
      while lo < hi do
        local mid = math.floor((lo + hi) / 2)
        if xs[mid] < cx - 31 then lo = mid + 1 else hi = mid end
      end
      for i = lo, #xs do
        local x = xs[i]
        if x > cx + 31 then break end
        if #runs == 0 or x > runs[#runs] + 1 then
          runs[#runs + 1] = x
          runs[#runs + 1] = x
        else
          runs[#runs] = x
        end
      end
      if #runs > 0 then cached.rows[y] = runs end
    end
  end
  local charts = s.lod_chart_cache or {}
  s.lod_chart_cache = charts
  if not charts[si] then
    local oldest, count = nil, 0
    for index, chart in pairs(charts) do
      count = count + 1
      if not oldest or chart.tick < charts[oldest].tick then oldest = index end
    end
    if count >= 4 then charts[oldest] = nil end
  end
  charts[si] = cached
end

-- The reliable welcome carries a small verified chart before bulk terrain starts.
-- Never trust saved visibility alone. Mods can unchart without a deletion event.
-- A cold start probes the normal 21x21 view. On a hit we can cover a wider area
-- by testing only previously seen runs. The full lodm still discovers new ground.
function M.arrival_chart(surface, force, cx, cy)
  local charts = storage.f3d.lod_chart_cache
  local cache = charts and charts[surface.index]
  if cache and (cache.force ~= force.name or math.abs(cx - cache.x) > 16 or math.abs(cy - cache.y) > 16) then
    cache = nil
  end
  local radius = cache and 15 or 10
  local out = {}
  -- Always check the core. A headless visit can add chunks without a chart
  -- event, even when the last completed snapshot contained no visible runs.
  local pos = {}
  for y = cy - radius, cy + radius do
    local runs = cache and cache.rows[y]
    local i, first = 1, nil
    pos[2] = y
    for x = cx - radius, cx + radius + 1 do
      while runs and runs[i] and runs[i + 1] < x do i = i + 2 end
      local core = math.abs(y - cy) <= 10 and math.abs(x - cx) <= 10
      local candidate = runs and runs[i] and runs[i] <= x and x <= cx + radius
      pos[1] = x
      if (core or candidate) and surface.is_chunk_generated(pos) and map.chunk_charted(surface, force, x, y) then
        first = first or x
      elseif first then
        out[#out + 1] = y
        out[#out + 1] = first
        out[#out + 1] = x - first
        first = nil
      end
    end
  end
  return #out > 0 and out or nil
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

local function add_charted_chunk(rows, cx, cy)
  local row = rows[cy]
  if not row then
    row = {}
    rows[cy] = row
  end
  row[#row + 1] = cx
end

-- The chunks of each surface asked for, in `storage` (shared by the clients), so that a scan of them sliced over
-- ticks never hangs on a LuaChunkIterator: a peer that joins or loads part way has none, and nothing says a new one
-- lists the chunks in the old one's order once some came or went. Listed whole in one tick (about a microsecond a
-- chunk), then kept up from the chunk events, a client connected or not, until the last client leaves (session.lua
-- drop_client) or the surface is cleared: not again at a handshake, nor for a look at another surface and back.
-- storage.f3d_chunks[si] = { tick, k = { key of a run of 32 chunks along x }, b = { its bits }, at = { key -> index } }.
local RUN = 32
local KEY_Y = 65536
local KEY_HALF = 32768

local function note_chunk(list, cx, cy)
  local rx = math.floor(cx / RUN)
  local key = (cy + KEY_HALF) * KEY_Y + rx + KEY_HALF
  local i = list.at[key]
  if not i then
    i = #list.k + 1
    list.k[i], list.b[i], list.at[key] = key, 0, i
  end
  list.b[i] = bit32.bor(list.b[i], bit32.lshift(1, cx - rx * RUN))
end

local function forget_chunk(list, cx, cy)
  local rx = math.floor(cx / RUN)
  local i = list.at[(cy + KEY_HALF) * KEY_Y + rx + KEY_HALF]
  if i then
    list.b[i] = bit32.band(list.b[i], bit32.bnot(bit32.lshift(1, cx - rx * RUN)))
  end
end

-- The list of a surface, if it was made already.
local function listed(si)
  return storage.f3d_chunks and storage.f3d_chunks[si]
end

local function chunk_list(surface)
  local list = listed(surface.index)
  if not list then
    list = { tick = game.tick, k = {}, b = {}, at = {} }
    local n = 0
    for chunk in surface.get_chunks() do
      note_chunk(list, chunk.x, chunk.y)
      n = n + 1
    end
    storage.f3d_chunks = storage.f3d_chunks or {}
    storage.f3d_chunks[surface.index] = list
    budget.spend(math.ceil(n / MAP_SCAN_BUSY), "lod")
  end
  return list
end

-- (For others that go through a surface's chunks a few a tick, pollution.lua: the list, and where a run of it lies.
-- Bit i of its bits is the chunk cx + i, cy.)
M.chunk_list = chunk_list

function M.run_at(key)
  return (key % KEY_Y - KEY_HALF) * RUN, math.floor(key / KEY_Y) - KEY_HALF
end

-- Puts the charted ones of a run of the list into `rows`; returns how many were asked about.
local function chart_run(surface, force, rows, key, bits)
  local cx, cy = M.run_at(key)
  local n = 0
  while bits > 0 do
    if bits % 2 == 1 then
      n = n + 1
      if map.chunk_charted(surface, force, cx, cy) then
        add_charted_chunk(rows, cx, cy)
      end
    end
    bits = math.floor(bits / 2)
    cx = cx + 1
  end
  return n
end

-- Runs one step of `s.lod.map_job`, slicing the scan of the surface's chunks across ticks and sending `lodm`/`lodr`.
-- Every write to `storage` here (and what is spent) follows from `storage` and the game alone, on every peer alike.
local function map_step(l, force, share)
  local job = l.map_job
  if not job then
    return
  end
  local surface = game.get_surface(job.si)
  if not (surface and surface.valid) then
    l.map_job = nil
    return
  end
  -- Do not mix a previous force's partial rows or pages into a new chart.
  if job.force and job.force ~= force.name then
    if job.idx > 1 then
      -- The client already has part of this ID. Its next retry gets a new ID.
      l.map_job = nil
      return
    end
    job.rows, job.pages, job.rev_pages = nil, nil, nil
    job.idx, job.rev_idx = 1, 1
  end
  job.force = force.name
  if not job.pages then
    -- rows being nil (a new job, or invalidate_map_job) starts the scan over; so does another list than the one
    -- it was in (the surface was cleared), and a job from a save made before the list (no `lt`).
    local list = chunk_list(surface)
    if not job.rows or job.lt ~= list.tick then
      job.rows, job.at, job.lt = {}, 1, list.tick
    end
    -- Exploration controls the near field too. Always make bounded progress on a
    -- requested chart even when a busy factory leaves no budget for distant meshes.
    local limit = budget.can(1, "lod", share or lod_share()) and MAP_SCAN_PER_TICK or MAP_SCAN_BUSY
    local scanned = 0
    while job.at <= #list.k and scanned + RUN <= limit do
      scanned = scanned + chart_run(surface, force, job.rows, list.k[job.at], list.b[job.at])
      job.at = job.at + 1
    end
    budget.spend(math.max(1, math.ceil(scanned / 256)), "lod")
    if job.at <= #list.k then
      return
    end
    job.pages = build_lodm_pages_from_rows(job.rows)
    if storage.f3d.client.fc then remember_chart(job.si, force, job.rows) end
    job.rev_pages = build_lodr_pages(world.all_region_revs(job.si))
    job.rows = nil
    job.idx = 1
    job.rev_idx = 1
    l.map_dirty = nil
  end
  local sent = 0
  local parts = #job.pages
  -- lodm goes directly to the client. Allow one page per tick through a full
  -- bulk queue, leaving extra pages and region revisions under backpressure.
  while job.idx <= parts and sent < MAP_PAGES_PER_TICK do
    if sent > 0 and (transport.backlog() >= MAX_BACKLOG or not budget.can(1, "lod", share or lod_share())) then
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

-- A chunk with a shore is read closer (far_shore.lua) before its cells are sampled, SHORE_A_TICK tiles a tick for all
-- clients together, so a long coast makes no tick dear, however fast somebody goes along it and however many do. `shore`
-- in the client's state is the one it is at: whose chunk, and far_shore's job (`none`: no shore there). A change of the
-- ground takes it back (invalidate_chunk).
local SHORE_A_TICK = 240 -- about 0.2 ms
local SHORE_LEAST = 40 -- one client's part at least, about a line (which is always finished): more clients take turns
-- That job, done, for the sampling that M.tick calls next, and only that; false: no shore; nil: not known (what a peer
-- makes again after a load, not paid for: read whole there and then).
local shore_ready = nil
local cell_tiles = {} -- (sample_tiles_rle's own)

-- One client's part of a tick's SHORE_A_TICK.
local function shore_part(s)
  local n = mp.count()
  local turns = math.ceil(n * SHORE_LEAST / SHORE_A_TICK)
  return (game.tick + (s.mp_slot or 0)) % turns == 0 and math.floor(SHORE_A_TICK * turns / n) or 0
end

-- Goes on with the shore of a chunk about to be sampled, up to `most` tiles, and pays for it. Returns whether it is
-- done, and the tiles read.
local function shore_step(l, surface, si, cx, cy, res, share, most)
  if not perf.on("lod_shores") then
    l.shore = nil
    return true, 0
  end
  local job, x0, y0 = l.shore, cx * CHUNK, cy * CHUNK
  if not (job and job.si == si and job.cx == cx and job.cy == cy and job.res == res) then
    job = { si = si, cx = cx, cy = cy, res = res }
    l.shore = job
    if surface.is_chunk_generated({ cx, cy }) and far_shore.mixed(surface, x0, y0) then
      far_shore.begin(job)
    else
      job.none = true
    end
    budget.spend(1, "lod")
  end
  if job.none or job.done then
    return true, 0
  end
  if most <= 0 or not budget.can(1, "lod", share) then
    return false, 0
  end
  local ok, read = pcall(far_shore.step, surface, x0, y0, res, job, most)
  if not ok then
    l.shore = { si = si, cx = cx, cy = cy, res = res, none = true } -- (the chunk comes with the tiles in its cells' middles)
    transport.send_now({ t = "msg", text = "LOD error: " .. tostring(read) })
    return true, 0
  end
  budget.spend(math.ceil(read / budget.TILES_PER_UNIT), "lod")
  return job.done == true, read
end

-- What shore_step found, for the sampling that follows (`l.shore` goes with it).
local function shore_of(l)
  local job = l.shore
  return job and job.done and job or false
end

local function sample_tiles_rle(surface, x0, y0, n, res, dst)
  local half = math.floor(res / 2)
  local ids, at = cell_tiles, 0
  for cy_i = 0, n - 1 do
    local ty = y0 + cy_i * res + half
    for cx_i = 0, n - 1 do
      local tile = surface.get_tile(x0 + cx_i * res + half, ty)
      at = at + 1
      ids[at] = (tile and tile.valid) and registry.tile_id(tile.name) or 1
    end
  end
  if shore_ready then
    far_shore.apply(shore_ready, ids)
  elseif shore_ready == nil and perf.on("lod_shores") and far_shore.mixed(surface, x0, y0) then
    far_shore.keep(surface, x0, y0, res, ids)
  end
  local tl = dst or {}
  local k = 0
  local cur_id, cur_count = nil, 0
  for i = 1, n * n do
    local tid = ids[i]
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

-- Whether a row past its time may leave the queue of kept ones (with lod_keep_rows it may still be found good).
local function is_over(entry)
  local exp = entry.exp or (entry.tick or 0) + LOD_CACHE_TTL
  return game.tick >= exp + (perf.on("lod_keep_rows") and LOD_KEEP or 0)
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
        if not oe or is_over(oe) then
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

local remember_lod_meta

-- A row past its time whose chunk's count hasn't moved: still good if as many things stand there as when it was read (a
-- change no event told of shows in that), for LOD_KEEP ticks after the reading. It gets another while then; else it goes, so
-- that they are counted once.
local function still_good(tbl, key, m, cx, cy)
  if not perf.on("lod_keep_rows") then
    return false
  end
  local read = m.read or m.tick
  if m.count and game.tick - read < LOD_KEEP then
    local surface = game.get_surface(tonumber(key:match("^(%d+),")))
    if surface and surface.valid then
      area_box_scratch[1][1], area_box_scratch[1][2] = cx * CHUNK, cy * CHUNK
      area_box_scratch[2][1], area_box_scratch[2][2] = (cx + 1) * CHUNK, (cy + 1) * CHUNK
      area_filter_scratch.type = registry.excluded_types()
      if surface.count_entities_filtered(area_filter_scratch) == m.count then
        M.counts.renewed = M.counts.renewed + 1
        remember_lod_meta(key, m.rv, m.count, cx, cy, true)
        m.read = read
        local ov = overlay_cache[key]
        if ov and ov.rv == m.rv then
          put_overlay_cache(key, ov, cx, cy, true)
        end
        return true
      end
    end
  end
  if m.seq then
    tbl._o[m.seq] = nil
  end
  tbl[key] = nil
  tbl.n = math.max(0, (tbl.n or 1) - 1)
  return false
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
    if is_expired(m, cx, cy, true) and not still_good(tbl, key, m, cx, cy) then
      return nil
    end
    return m
  end
  if game.tick - m.tick < LOD_CACHE_TTL then
    return m
  end
  return nil
end

function remember_lod_meta(key, cur_rv, count, cx, cy, o34)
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
    existing.read = nil
  else
    local exp_steps = 0
    while tbl._h <= tbl._t and exp_steps < PRUNE_EXPIRE_SLICE do
      local oldk = tbl._o[tbl._h]
      if oldk == nil then
        tbl._h = tbl._h + 1
      else
        local om = tbl[oldk]
        if not om or is_over(om) then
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

-- What the far view may show of a chunk (map_teams.lua): the revision to give with it, and whether it has to be
-- made afresh, with what the client may not know of left out and what its force remembers put in (past every cache:
-- those are shared by the clients). In sight with no ghost of another team there: as it is. The same for a nest the
-- force has not seen yet (nests.lua), with one team too.
local function team_view(si, surface, cx, cy, rv)
  local unseen = nests.near(si, cx, cy) ~= nil
  if not teams.on() then
    return rv, unseen
  end
  if teams.sees(surface, cx, cy) then
    if teams.ghosts(surface, cx, cy) then
      return teams.looked(surface, cx, cy), true
    end
    return rv, unseen
  end
  return teams.looked(surface, cx, cy), unseen or teams.memory(surface, cx, cy) ~= nil or teams.holds(surface, cx, cy)
end

-- The entities found in such a chunk (a new list), as team_view says; what is remembered as { name, position }.
local function team_list(found, surface, cx, cy)
  local list = teams.without(found, teams.nest_filter())
  local entry = not teams.sees(surface, cx, cy) and teams.memory(surface, cx, cy)
  if entry then
    teams.each(entry, cx, cy, function(name, _, x, y)
      if proto_info(name) then
        list[#list + 1] = { name = name, position = { x = x, y = y } }
      end
    end)
  end
  return list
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
  local shown_rv, afresh = team_view(si, surface, cx, cy, cur_rv)
  if afresh then
    cache_on, one_search, meta_hit = false, true, false
  end
  -- The cache is read only where `storage` says the chunk is in it (`meta_hit`), and then the price is 1 either way:
  -- elsewhere every peer reads the chunk itself, so what is spent (it goes into `storage`) and sent never hangs on
  -- when a peer loaded.
  if cache_on then
    local hit = meta_hit and overlay_cache[key]
    if hit and hit.rv == cur_rv and hit.one == one_search and (not o34 or hit.vis == 1) and not is_expired(hit, cx, cy, o34) then
      M.counts.cache_hits = M.counts.cache_hits + 1
      send_lod_chunk_cached(si, cx, cy, res, shown_rv, hit, chunk_pollution(surface, cx, cy, o34))
      if not o34 then
        remember_lod_meta(key, cur_rv, nil, cx, cy, o34)
      end
      return 1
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
  local stand -- (how many things stand there: still_good)
  if one_search then
    local all_found = surface.find_entities_filtered(o34 and area_filter_scratch or { area = area, type = excluded, invert = true })
    if afresh then
      all_found = team_list(all_found, surface, cx, cy)
    end
    stand = #all_found
    if stand == 0 then
      local el_str = "0,0," .. cells
      if cache_on then
        put_overlay_cache(key, { rv = rv, vis = o34 and 1 or nil, tick = game.tick, tl_str = tl_str, el_str = el_str, empty = true, one = one_search }, cx, cy, o34)
        if not (o34 and meta_hit) then
          remember_lod_meta(key, rv, o34 and 0 or nil, cx, cy, o34)
        end
      end
      send_lod_chunk(si, cx, cy, res, shown_rv, tl_str, el_str, pol)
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
          remember_lod_meta(key, rv, o34 and 0 or nil, cx, cy, o34)
        end
      end
      send_lod_chunk(si, cx, cy, res, shown_rv, tl_str, el_str, pol)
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
      remember_lod_meta(key, rv, o34 and stand or nil, cx, cy, o34)
    end
  end
  send_lod_chunk(si, cx, cy, res, shown_rv, tl_str, el_str, pol)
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

-- `team`: the chunk is made afresh for this client (team_view).
local function run_fine_strip(dst, surface, x0, y0, n, res, step, strips, excluded, o34, team)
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
  if team then
    found = team_list(found, surface, x0 / CHUNK, y0 / CHUNK)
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
  local shown_rv, afresh = team_view(si, surface, cx, cy, cur_rv)
  job.team = afresh or nil
  local meta = not afresh and lod_meta_hit(key, cur_rv, cx, cy, true)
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
  if afresh then
    local entry = teams.memory(surface, cx, cy)
    total = math.max(1, total + (entry and #entry.l or 0))
  end
  if total == 0 then
    local tl, tn = sample_tiles_rle(surface, x0, y0, n, res, tl_scratch)
    local tl_str = table.concat(tl, ",", 1, tn)
    local el_str = "0,0," .. cells
    M.counts.cache_misses = M.counts.cache_misses + 1
    put_overlay_cache(key, { rv = cur_rv, vis = 1, tick = game.tick, tl_str = tl_str, el_str = el_str, empty = true }, cx, cy, true)
    remember_lod_meta(key, cur_rv, 0, cx, cy, true)
    send_lod_chunk(si, cx, cy, res, shown_rv, tl_str, el_str, chunk_pollution(surface, cx, cy, true))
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
  local shown_rv, afresh = team_view(si, surface, cx, cy, cur_rv)
  if afresh ~= (job.team == true) then
    job.dirty = true -- (came into sight, or went out of it, part way: from the start)
    return
  end
  local from = job.step -- the first strip still to read
  if job.step == 0 then
    local hit = job.cached and overlay_cache[key] or nil
    if hit and overlay_hit_valid(hit, cur_rv, cx, cy, surface, force) then
      M.counts.cache_hits = M.counts.cache_hits + 1
      send_lod_chunk_cached(si, cx, cy, res, shown_rv, hit, chunk_pollution(surface, cx, cy, true))
      record_latency(job.queued)
      l.job = nil
      return
    end
    local sc = alloc_fine_scratch(port, id, true)
    init_fine_buf(sc, surface, x0, y0, n, res, true)
    fine_scratches[port] = sc
    if not job.cached then
      job.step = 1
      return
    end
    -- `storage` says the chunk is in the cache, but this peer has loaded since and has it not: made whole now, as the
    -- others send theirs and end the job in this tick.
    from, job.step = 1, job.strips
  end
  local sc = fine_scratches[port]
  if not (sc and sc.id == id) then
    sc = alloc_fine_scratch(port, id, true)
    init_fine_buf(sc, surface, x0, y0, n, res, true)
    fine_scratches[port] = sc
    from = 1
    M.counts.resumes = M.counts.resumes + 1
  end
  if job.count == nil or job.count > 0 then
    for step = from, job.step do
      run_fine_strip(sc, surface, x0, y0, n, res, step, job.strips, excluded, true, afresh)
    end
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
  if not afresh then
    put_overlay_cache(key, { rv = cur_rv, vis = 1, tick = game.tick, tl_str = tl_str, el_str = el_str, empty = empty }, cx, cy, true)
    if not job.cached then
      remember_lod_meta(key, cur_rv, job.count, cx, cy, true)
    end
  end
  send_lod_chunk(si, cx, cy, res, shown_rv, tl_str, el_str, chunk_pollution(surface, cx, cy, true))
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
  local shown_rv, afresh = team_view(si, surface, cx, cy, cur_rv)
  if job.step < 0 then
    if not (map.chunk_charted(surface, force, cx, cy) and surface.is_chunk_generated({ cx, cy })) then
      send_lod_none(si, cx, cy, res)
      l.job = nil
      return
    end
  end
  if afresh then
    local sc = {}
    init_fine_buf(sc, surface, x0, y0, n, res)
    run_fine_strip(sc, surface, x0, y0, n, res, 1, 1, excluded, false, true)
    send_lod_chunk(si, cx, cy, res, shown_rv, sc.tl_str, finish_fine_buf(sc, n, res), chunk_pollution(surface, cx, cy))
    l.job = nil
    return
  end
  if job.step < 0 then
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
      send_lod_chunk(si, cx, cy, res, shown_rv, tl_str, el_str, chunk_pollution(surface, cx, cy))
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
      send_lod_chunk_cached(si, cx, cy, res, shown_rv, hit, chunk_pollution(surface, cx, cy))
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
    send_lod_chunk(si, cx, cy, res, shown_rv, sc.tl_str, el_str, chunk_pollution(surface, cx, cy))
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
    send_lod_chunk(si, cx, cy, res, shown_rv, sc.tl_str, el_str, chunk_pollution(surface, cx, cy))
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
  send_lod_chunk(si, cx, cy, res, shown_rv, job.tl_str, el_str, chunk_pollution(surface, cx, cy, o34))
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
      l.shore = nil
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
    local job = l.map_job
    if job and job.si == si then
      -- A retry may arrive before a large scan finishes. Keep its place
      -- and answer the latest request. Never mix IDs within a multipart reply.
      if not job.pages then
        job.q = q
        return
      elseif job.idx <= #job.pages then
        return
      end
    end
    l.map_dirty = nil
    l.map_job = { si = si, q = q, rows = nil, pages = nil, rev_pages = nil, idx = 1, rev_idx = 1 }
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
    -- A chunk whose shore is half read goes first if it is asked for again, or it would be read anew.
    local half = cache_on and l.shore or nil
    local half_key = half and half.si == si and half.res == res and (half.cx .. "," .. half.cy) or nil
    if not cache_on then
      l.shore = nil
    end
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
                local entry_new = cache_on and { cx, cy, qt } or { cx, cy }
                if k == half_key then
                  table.insert(queue, 1, entry_new)
                else
                  queue[#queue + 1] = entry_new
                end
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
    -- (Kept for the surface, whoever asks: a client has its rows longer than the bridge; shore_reach.)
    storage.f3d_lod_top = storage.f3d_lod_top or {}
    storage.f3d_lod_top[si] = math.max(storage.f3d_lod_top[si] or 0, res)
    if cache_on then
      update_oldest_age(l)
    end
    return
  end
end

-- Whether a fine chunk's next step samples its tiles on every peer. (Not where its row is kept: a peer that has loaded
-- since makes it again, but the others don't, so nobody pays.)
local function samples_next(job, surface, o34)
  if job.step >= 0 and not job.dirty then
    return job.step == 0 and not job.cached
  end
  if not (o34 or perf.on("lod_cache_resume")) then
    return true
  end
  local si, cx, cy = job.si, job.cx, job.cy
  local rv = world.rev(si, cx .. "," .. cy)
  if not lod_meta_hit(lod_key(si, cx, cy, job.res), rv, cx, cy, o34) then
    return true
  end
  -- (Out of the team's sight the kept row isn't used; with lod_opt_034 the chunk is counted first and sampled a step on.)
  return not o34 and select(2, team_view(si, surface, cx, cy, rv)) == true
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
  local shore_left = shore_part(s)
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
      local samples = samples_next(l.job, jsurf, o34)
      if samples then
        local ts = profile.start()
        local done, read = shore_step(l, jsurf, l.job.si, l.job.cx, l.job.cy, l.job.res, share, shore_left)
        profile.stop("lod.shore", ts)
        shore_left = shore_left - read
        if not done then
          break
        end
      end
      if not budget.can(price, "lod", share) then
        break
      end
      budget.spend(price, "lod")
      if samples then
        shore_ready = shore_of(l)
      end
      local tp = profile.start()
      local ok, err = pcall(fine_step, l, jsurf, force, o34)
      shore_ready = nil
      if not (l.job and l.job.step == 0) then
        l.shore = nil -- used (a chunk that was only counted is sampled in its next step)
      end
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
        if not meta_hit then
          local ts = profile.start()
          local done, read = shore_step(l, surface, l.want_si, entry[1], entry[2], res, share, shore_left)
          profile.stop("lod.shore", ts)
          shore_left = shore_left - read
          if not done then
            break
          end
        end
        if not budget.can(price, "lod", share) then
          break
        end
        if not meta_hit then
          shore_ready = shore_of(l)
        end
        l.head = l.head + 1 -- (it stays in the list: `#` of one with its front taken out says 0)
        local tp = profile.start()
        local ok, spent = pcall(sample_macro_chunk, surface, force, l.want_si, entry[1], entry[2], res, meta_hit)
        shore_ready, l.shore = nil, nil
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
  elseif l.map_job and l.map_job.si == si and l.map_job.idx == 1 then
    l.map_job.pages = nil
    l.map_job.rev_pages = nil
    l.map_job.rows = nil
  elseif l.map_job and l.map_job.si == si then
    l.map_dirty = true
  elseif l.map_si == si then
    l.map_dirty = true
  end
end

-- `far`: only the rows that reach so many tiles past the chunk's edge (far_shore.lua); nil: all.
local function invalidate_chunk(si, cx, cy, far)
  local tbl = storage.f3d_lod
  local changed = false
  for _, res in ipairs(RES_LIST) do
    local hit = not far or far < far_shore.reach(res)
    local key = lod_key(si, cx, cy, res)
    local ov = hit and overlay_cache[key]
    if ov then
      if ov.seq then
        ov_order[ov.seq] = nil
      end
      overlay_cache[key] = nil
      ov_cached = math.max(0, ov_cached - 1)
      changed = true
    end
    local m = hit and tbl and tbl[key]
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
  if l and l.job and l.job.si == si and l.job.cx == cx and l.job.cy == cy and (not far or far < far_shore.reach(l.job.res)) then
    l.job.dirty = true
    l.job.gen = nil
    changed = true
  end
  local shore = l and l.shore
  if shore and shore.si == si and shore.cx == cx and shore.cy == cy and (not far or far < far_shore.reach(shore.res)) then
    l.shore = nil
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
  if l and l.shore and l.shore.si == si then
    l.shore = nil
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
  local list = listed(si)
  if list and cx and cy then
    note_chunk(list, cx, cy)
  end
  if event.force and not teams.charts_for_us(event.force) then
    return
  end
  if cx and cy then
    -- A radar can chart a new chunk every tick. Merge additions even behind
    -- the scan instead of restarting it. Sorted runs fold duplicate x's.
    -- Deletions still invalidate the scan, and published pages stay immutable.
    local l = storage.f3d and storage.f3d.lod
    local job = l and l.map_job
    if job and job.si == si and not job.pages then
      if job.rows then
        local surface = game.get_surface(si)
        if surface and surface.valid and map.chunk_charted(surface, current_force(), cx, cy) then
          add_charted_chunk(job.rows, cx, cy)
        end
      end
    elseif l and l.map_si == si then
      l.map_dirty = true
    end
    bump_and_invalidate(si, cx, cy)
  end
end

function M.on_chunk_deleted(event)
  local si = event.surface_index
  local positions = event.positions
  if not (si and type(positions) == "table") then
    return
  end
  local charts = storage.f3d and storage.f3d.lod_chart_cache
  if charts then charts[si] = nil end
  local cache_on = perf.on("lod_cache_resume") or lod034()
  local rev_extra = perf.on("rev_extra_events")
  local list = listed(si)
  local seen = {}
  local seen_chunks = rev_extra and {} or nil
  local invalidated = false
  for _, pos in pairs(positions) do
    local cx = pos.x or pos[1]
    local cy = pos.y or pos[2]
    if cx and cy then
      if seen_chunks then
        local ck = cx .. "," .. cy
        if not seen_chunks[ck] then
          seen_chunks[ck] = true
          world.bump_chunk_rev(si, cx, cy)
        end
      end
      local rx, ry = math.floor(cx / REGION), math.floor(cy / REGION)
      local rk = rx .. "," .. ry
      if not seen[rk] then
        seen[rk] = true
        world.bump_region(si, rx, ry)
      end
      if list then
        forget_chunk(list, cx, cy)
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

-- A chunk's far cells depend on a few tiles past its edges too (far_shore.lua): when land became water there or water
-- land, or those tiles were only now made, its rows are made again and its region's count goes up, so that the client
-- asks for them. How far goes by the largest cells anyone asked for on that surface (storage.f3d_lod_top); on one where
-- nobody did, nothing is looked at.
-- What an event changed is worked out once, however many clients it is served to (`once`): the rows are shared, so the
-- first client's turn would leave none for the next to go by. A note is { cells = { { cx, cy, tiles from its edge }, ... },
-- homes = the regions whose count goes up for the changed tiles themselves ("rx,ry" -> true) }. It is made from the map
-- and storage in that event alone, so a peer that has just joined has the same.
local SHORE_REDO = 64    -- chunks one event has made again at most
local SHORE_TILES = 1024 -- tiles of one event looked at

local function shore_reach(si)
  local top = perf.on("lod_shores") and storage.f3d_lod_top and storage.f3d_lod_top[si]
  return top and far_shore.reach(top) or nil
end

local shore_event, shore_note
local function once(event, make)
  if shore_event ~= event then
    shore_note = make(event)
    shore_event = event
  end
  return shore_note
end

local function region_key(cx, cy)
  return math.floor(cx / REGION) .. "," .. math.floor(cy / REGION)
end

-- Whether a chunk is one whose cells may change with the ground beside it.
local function has_shore(surface, cx, cy)
  return surface.is_chunk_generated({ cx, cy }) and far_shore.mixed(surface, cx * CHUNK, cy * CHUNK)
end

-- Land and water changed places at (x, y): the neighbours within reach of it.
local function add_beside(note, seen, reach, x, y)
  local cx, cy = math.floor(x / CHUNK), math.floor(y / CHUNK)
  local lx, ly = x - cx * CHUNK, y - cy * CHUNK
  note.homes[region_key(cx, cy)] = true
  for dy = ly < reach and -1 or 0, ly >= CHUNK - reach and 1 or 0 do
    for dx = lx < reach and -1 or 0, lx >= CHUNK - reach and 1 or 0 do
      if dx ~= 0 or dy ~= 0 then
        local far = math.max(dx < 0 and lx or dx > 0 and CHUNK - 1 - lx or 0, dy < 0 and ly or dy > 0 and CHUNK - 1 - ly or 0)
        local k = (cx + dx) .. "," .. (cy + dy)
        local cell = seen[k]
        if cell then
          cell[3] = math.min(cell[3], far)
        elseif #note.cells < SHORE_REDO then
          cell = { cx + dx, cy + dy, far }
          seen[k] = cell
          note.cells[#note.cells + 1] = cell
        end
      end
    end
  end
end

local function only_shores(surface, note)
  local cells = {}
  for _, cell in ipairs(note.cells) do
    if has_shore(surface, cell[1], cell[2]) then
      cells[#cells + 1] = cell
    end
  end
  note.looked, note.cells = #note.cells, cells
  return note
end

-- For the client served: the noted chunks' rows go, and the count of each region that hasn't gone up yet does. (Not for a
-- chunk its force has not explored: it isn't in the far view, and counts once it is. Out of another team's sight it
-- counts: the ground is live everywhere, as in world.bump.)
local function redo_shores(si, note, told)
  local rows, surface = perf.on("lod_cache_resume") or lod034(), game.get_surface(si)
  for _, cell in ipairs(note.cells) do
    if rows then
      invalidate_chunk(si, cell[1], cell[2], cell[3])
    end
    local rk = region_key(cell[1], cell[2])
    if not told[rk] and not (surface and surface.valid and teams.unknown(surface, cell[1], cell[2])) then
      told[rk] = true
      world.bump_region(si, math.floor(cell[1] / REGION), math.floor(cell[2] / REGION))
    end
  end
end

local function copy_of(set)
  local out = {}
  for k in pairs(set) do
    out[k] = true
  end
  return out
end

local function note_tiles(event)
  local si = event.surface_index
  local surface = si and game.get_surface(si)
  local reach = si and shore_reach(si)
  if not (reach and surface and surface.valid and type(event.tiles) == "table") then
    return nil
  end
  local note, seen, looked = { cells = {}, homes = {} }, {}, 0
  for _, t in pairs(event.tiles) do
    local p = t.position
    if p and looked < SHORE_TILES then
      local x, y = math.floor(p.x or p[1]), math.floor(p.y or p[2])
      local lx, ly = x % CHUNK, y % CHUNK
      if lx < reach or ly < reach or lx >= CHUNK - reach or ly >= CHUNK - reach then
        looked = looked + 1
        local tile = surface.get_tile(x, y)
        local was = t.old_tile and t.old_tile.name -- (what a script laid says only what is there now)
        if tile and tile.valid and not (was and far_shore.kind(was) == far_shore.kind(tile.name)) then
          add_beside(note, seen, reach, x, y)
        end
      end
    end
  end
  return only_shores(surface, note)
end

-- (tracker.lua counts the changed tiles' own regions.)
local function shores_beside(event)
  local note = storage.f3d and type(event) == "table" and once(event, note_tiles)
  if note then
    redo_shores(event.surface_index, note, copy_of(note.homes))
  end
end

-- The ground of whole chunks is another ({ { cx, cy }, ... }), nobody says which tiles: the chunks beside them, those of
-- the same region only while a row of them is kept (that region's count goes up anyway, for these chunks' own sake).
local function note_chunks(surface, chunks)
  local si, tbl = surface.index, storage.f3d_lod
  local note, seen = { cells = {}, homes = {} }, {}
  for _, c in ipairs(chunks) do
    seen[c[1] .. "," .. c[2]] = true
    note.homes[region_key(c[1], c[2])] = true
  end
  for _, c in ipairs(chunks) do
    for dy = -1, 1 do
      for dx = -1, 1 do
        local cx, cy = c[1] + dx, c[2] + dy
        local k = cx .. "," .. cy
        if not seen[k] and #note.cells < SHORE_REDO then
          seen[k] = true
          local asked = not note.homes[region_key(cx, cy)]
          for _, res in ipairs(asked and {} or RES_LIST) do
            asked = asked or tbl ~= nil and tbl[lod_key(si, cx, cy, res)] ~= nil
          end
          if asked then
            note.cells[#note.cells + 1] = { cx, cy, 0 }
          end
        end
      end
    end
  end
  return only_shores(surface, note)
end

local function note_new(event)
  local surface, pos = event.surface, event.position
  return shore_reach(surface.index) and note_chunks(surface, { { pos.x or pos[1], pos.y or pos[2] } }) or nil
end

-- A chunk made beside others whose far row was sent while there was nothing here.
local function shores_beside_new(event)
  local note = once(event, note_new)
  if note then
    redo_shores(event.surface.index, note, {})
  end
end

-- Ground that changed with no event of the game's (world.lua look_unseen, blasts.lua), from on_tick for one client at a
-- time, each at its own look, so nothing is kept for the next one. Paid for here.
--   tiles: { { x, y, old name, new name }, ... }; chunks: { { cx, cy }, ... } where only that is known, with `event` when
--   it is called in one, for each client: then worked out once.
world.shores = {
  tiles = function(surface, tiles)
    local reach = shore_reach(surface.index)
    if not reach then
      return
    end
    local note, seen = { cells = {}, homes = {} }, {}
    for _, t in ipairs(tiles) do
      if far_shore.kind(t[3]) ~= far_shore.kind(t[4]) then
        add_beside(note, seen, reach, t[1], t[2])
      end
    end
    only_shores(surface, note)
    budget.spend(note.looked, "events")
    redo_shores(surface.index, note, copy_of(note.homes))
  end,
  chunks = function(surface, chunks, event)
    if #chunks == 0 or not shore_reach(surface.index) then
      return
    end
    local note
    if event then
      note = once(event, function() return note_chunks(surface, chunks) end)
    else
      note = note_chunks(surface, chunks)
      budget.spend(note.looked, "events")
    end
    redo_shores(surface.index, note, copy_of(note.homes))
  end,
}

local function on_tiles_invalidated(event)
  shores_beside(event)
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
    local s, pos = event and event.surface, event and event.position
    if not (s and s.valid and pos) then
      return
    end
    local list = listed(s.index)
    if list then
      note_chunk(list, pos.x or pos[1], pos.y or pos[2])
    end
    if perf.on("lod_cache_resume") or lod034() then
      invalidate_chunk(s.index, pos.x or pos[1], pos.y or pos[2])
      shores_beside_new(event)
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
  world.hull_listeners[#world.hull_listeners + 1] = function(si, cx, cy)
    if perf.on("lod_cache_resume") or lod034() then
      invalidate_chunk(si, cx, cy)
    end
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
        if event and event.surface_index then
          local si = event.surface_index
          local charts = storage.f3d and storage.f3d.lod_chart_cache
          if charts then charts[si] = nil end
          if storage.f3d_chunks then storage.f3d_chunks[si] = nil end
          invalidate_map_job(si)
          if perf.on("lod_cache_resume") or lod034() then invalidate_surface(si) end
        end
      end)
    end
  end
end

return M
