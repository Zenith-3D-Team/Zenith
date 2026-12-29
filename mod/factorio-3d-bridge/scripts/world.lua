-- Chunk subscriptions and snapshots: the static part of the world (tiles, buildings, trees,
-- ore). The client subscribes to the chunks around its camera; each one is read and sent once,
-- then kept current by the deltas in tracker.lua and refreshed now and then to heal any loss.

local registry = require("scripts.registry")
local transport = require("scripts.transport")
local budget = require("scripts.budget")
local rate = require("scripts.rate")
local alt_mode = require("scripts.alt_mode")
local photo = require("scripts.photo")
local perf = require("scripts.perf")
local corpses = require("scripts.corpses")
local remains = require("scripts.remains")
local world_chunk = require("scripts.world_chunk")
local tree_looks = require("scripts.tree_looks")
local teams = require("scripts.map_teams")
local nests = require("scripts.nests")
local profile = require("scripts.profile")

local M = {}

M.counts = {
  revs_bumps = 0,
  lod_bumps = 0,
  lod_bump_skips = 0,
  region_bump_skips = 0,
  gui_noop_skips = 0,
  dec_wait_skips = 0,
  count_checks = 0,
}

local last_perf_tbl
local function sync_perf_if_needed()
  local raw = storage and storage.f3d_perf
  if raw ~= last_perf_tbl or (perf.F and perf.F.chunk_text == nil) then
    last_perf_tbl = raw
    if perf.sync then
      perf.sync()
    end
  end
end

local function map034()
  local F = perf.F
  if not F then
    return false
  end
  if F.chunk_text == nil and perf.sync then
    perf.sync()
  end
  return F.opt_034_master == true and F.map_inval_034 == true
end

local function note_count(key_name, delta)
  local fn = profile.note_count
  if fn then
    fn(key_name, delta)
  end
end

local LOD_EXEMPT_NOT_ON_MAP = {
  tree = true,
  plant = true,
  resource = true,
  ["simple-entity"] = true,
  cliff = true,
}
local lod_proto_cache = {}
local function read_proto_flags(proto)
  return proto.flags
end
local function entity_affects_lod(entity)
  if not (entity and entity.valid) then
    return true
  end
  local name = entity.name
  local cached = lod_proto_cache[name]
  if cached ~= nil then
    return cached
  end
  local ptype = entity.type
  if ptype == "fish" or not registry.is_static(ptype) then
    lod_proto_cache[name] = false
    return false
  end
  local proto = entity.prototype
  if proto then
    local ok, flags = pcall(read_proto_flags, proto)
    if ok and type(flags) == "table" and flags["not-on-map"] == true and not LOD_EXEMPT_NOT_ON_MAP[ptype] then
      lod_proto_cache[name] = false
      return false
    end
  end
  lod_proto_cache[name] = true
  return true
end

local CHUNK = 32
local SEEN, DARK = 1, 2 -- a snapshot job's `team` (map_teams.lua): its chunk in sight or not; nil with one force
M.REGION = 16
local ENTITIES_PER_MESSAGE = 120
local BIN_ENTITIES_PER_MESSAGE = 400
local MAX_SUBSCRIPTIONS = 10201 -- a 101x101 chunk square, 3232x3232 tiles (the client's view distance 50)
local MAX_BACKLOG = 128       -- don't read more chunks while this many messages wait to be sent
local ROOM_STARTS = 8         -- chunks started a tick while the work budget has room (I18; f3d-chunks-per-tick the least)
local REFRESH_INTERVAL = 300  -- ticks between re-sending one subscribed chunk
local COUNT_NEAR = 121        -- the nearest this many subscribed chunks (11x11) are counted in turn
local NEAR_CHUNK_RING = 2     -- chunks within this Chebyshev distance of sub_o sort/stream ahead of outer work
local NEAR_CHUNK_FLOOR = 150  -- minimum budget floor (units) for near chunk snapshots under near_rate
local DECORATIVES_PER_MESSAGE = 1000 -- 4 numbers each
local MAX_DECORATIVES = 8000       -- per chunk; a lush Nauvis chunk has a few hundred
local DECORATIVE_INTERVAL = 30     -- ticks between resending chunks whose decoratives changed
local DECORATIVE_DEBOUNCE = 15     -- ticks after the last decorative change in a chunk before sending

-- Positions are sent as integers in 1/256 tile, the engine's own resolution.
function M.fixed(v)
  return math.floor(v * 256 + 0.5)
end

-- Numbers from a packet that the tick goes on using. tonumber("1e999") is inf, so a packet can
-- carry it as a string; the tick isn't under pcall, so an inf or NaN reaching the game's API
-- there would stop the game. Factorio's maps end a million tiles from the centre.
M.MAP_LIMIT = 1000000
local CHUNK_LIMIT = M.MAP_LIMIT / 32 + 1

-- A position in 1/256 tile from a packet: finite and on the map (clamped to its edge), or nil.
function M.fixed_in(v)
  v = tonumber(v)
  if not v or v ~= v then
    return nil
  end
  local lim = M.MAP_LIMIT * 256
  return math.max(-lim, math.min(lim, v))
end

-- A chunk coordinate from a packet: a whole number on the map, or nil.
function M.chunk_in(v)
  v = tonumber(v)
  if v and v == v and v >= -CHUNK_LIMIT and v <= CHUNK_LIMIT then
    return math.floor(v)
  end
  return nil
end

-- The area {x1, y1, x2, y2} (1/256 tile) of a planner or copy, or nil with why: at most MAX_AREA
-- squared tiles in all. Without the cap a client's area could be the whole map, and the marking,
-- the history's list of what changed and the blueprint read every entity on the surface in one
-- tick. A drag across the whole of the client's furthest remote view is a few hundred a side; the
-- cap is on the area, not each side, so a long thin drag made while panning (a rail line) still goes.
M.MAX_AREA = 2048
function M.area_in(cmd)
  local x1, y1 = M.fixed_in(cmd.x1) or 0, M.fixed_in(cmd.y1) or 0
  local x2, y2 = M.fixed_in(cmd.x2) or 0, M.fixed_in(cmd.y2) or 0
  x1, y1, x2, y2 = x1 / 256, y1 / 256, x2 / 256, y2 / 256
  if math.abs(x2 - x1) * math.abs(y2 - y1) > M.MAX_AREA * M.MAX_AREA then
    return nil, "That area is too big (at most " .. M.MAX_AREA .. " by " .. M.MAX_AREA .. " tiles)"
  end
  return { { math.min(x1, x2), math.min(y1, y2) }, { math.max(x1, x2), math.max(y1, y2) } }
end

local function key(cx, cy)
  return cx .. "," .. cy
end

-- Surfaces by index, so that M.surface (some 25 calls a tick) is not handed a new LuaSurface each time: the
-- collector's work follows the objects made and dropped. A deleted surface is no longer valid and is asked
-- again. Module-local: every peer works out the same answers.
local surfaces = {}
local function surface_at(index)
  local surface = surfaces[index]
  if not (surface and surface.valid) then
    surface = game.get_surface(index)
    surfaces[index] = surface
  end
  return surface
end

-- The surface the client's world shows: the one the remote view looks at (`view`), else the
-- character's.
function M.surface()
  local s = storage.f3d
  if s.view_si then
    local viewed = surface_at(s.view_si)
    if viewed and viewed.valid then
      return viewed
    end
  end
  if s.puppet and s.puppet.valid then
    local index = s.puppet.surface_index
    return index and surface_at(index) or s.puppet.surface
  end
  -- No character for a while: given back for the few ticks a save takes (save_back.lua), or dead until it
  -- respawns (puppet.on_died). Still the surface the client shows, or away from Nauvis the belts were dropped
  -- and Nauvis's chunks sent.
  if (s.handed or s.death) and s.surface_index then
    local shown = surface_at(s.surface_index)
    if shown and shown.valid then
      return shown
    end
  end
  return game.get_surface(settings.global["f3d-surface"].value) or game.get_surface(1)
end

-- Each chunk's change count (storage.f3d.revs[surface index][key]), raised by every build, mine,
-- rotation, death, tile change and generation in it, subscribed or not, from events only (so the
-- same on every peer). A snapshot carries its chunk's count (`rv`) and entity count (`n`); a client
-- that kept a chunk lists it when it subscribes again (`sub` h), and a chunk whose counts still
-- match is answered with `same` instead of being read and sent (the client draws its own copy).
-- A count is raised to the tick of the change (next_rev, still always larger): the client keeps its
-- copies on disk (chunk_disk_cache.gd) across sessions, and two plays of one save (loaded, changed,
-- left unsaved, loaded again and changed otherwise) counted 1, 2, 3 alike, so a copy of the other
-- play matched and was drawn (a mined pole standing on as a tall stick by an inserter, inserter-stick).
-- `f3d-rev-ticks` off (map setting): counted by one, as before.
local function next_rev(old)
  old = old or 0
  if not settings.global["f3d-rev-ticks"].value then
    return old + 1
  end
  local t = game.tick
  if t >= 1073741824 then -- map.lua's chart stamps hold counts below 2^30
    return old + 1
  end
  return math.max(old + 1, t)
end

local get_first_state = nil
local get_in_each_client = nil

function M.set_session(first_state_fn, in_each_client_fn)
  get_first_state = first_state_fn
  get_in_each_client = in_each_client_fn
end

local function shared_revs_on()
  return storage ~= nil and perf.on("shared_revs") == true
end

local function merge_revs_into(dst, src)
  if type(src) ~= "table" then
    return
  end
  for si, tbl in pairs(src) do
    if type(tbl) == "table" then
      local dt = dst[si]
      if not dt then
        dt = {}
        dst[si] = dt
      end
      for k, rev in pairs(tbl) do
        if type(rev) == "number" and rev > (dt[k] or 0) then
          dt[k] = rev
        end
      end
    end
  end
end

local function merge_floor_into(dst, src)
  if type(src) ~= "table" then
    return
  end
  for si, rev in pairs(src) do
    if type(rev) == "number" and rev > (dst[si] or 0) then
      dst[si] = rev
    end
  end
end

local function merge_dec_sig_into(dst, src)
  if type(src) ~= "table" then
    return
  end
  for si, tbl in pairs(src) do
    if type(tbl) == "table" then
      local dt = dst[si]
      if not dt then
        dt = {}
        dst[si] = dt
      end
      for k, sig in pairs(tbl) do
        if type(sig) == "table" and type(sig.dn) == "number" and type(sig.dh) == "number" then
          local srv = type(sig.rv) == "number" and sig.rv or 0
          local prev = dt[k]
          local prv = prev and (type(prev.rv) == "number" and prev.rv or 0) or -1
          if srv > prv then
            dt[k] = { dn = sig.dn, dh = sig.dh, rv = srv }
          end
        end
      end
    end
  end
end

local function sorted_extra_ports()
  local ports = {}
  if storage and storage.f3d_extra then
    for port in pairs(storage.f3d_extra) do
      ports[#ports + 1] = port
    end
    table.sort(ports, function(a, b)
      if type(a) == type(b) then
        return a < b
      end
      return tostring(a) < tostring(b)
    end)
  end
  return ports
end

-- Seed shared `storage.f3d_revs` (and `storage.f3d_revs_floor` / `storage.f3d_dec_sig`) from
-- existing per-client state (taking max so existing saves never regress when migrating or
-- toggling `/f3d-perf shared_revs on`).
function M.seed_shared_revs(src_revs, src_floor)
  if not storage then
    return
  end
  storage.f3d_revs = storage.f3d_revs or {}
  local dst = storage.f3d_revs
  if src_revs ~= nil or src_floor ~= nil then
    if type(src_revs) == "table" then
      merge_revs_into(dst, src_revs)
    end
    if type(src_floor) == "table" then
      storage.f3d_revs_floor = storage.f3d_revs_floor or {}
      merge_floor_into(storage.f3d_revs_floor, src_floor)
    end
    return
  end
  local fs = get_first_state and get_first_state() or storage.f3d
  if fs then
    if fs.revs then
      merge_revs_into(dst, fs.revs)
    end
    if fs.revs_floor then
      storage.f3d_revs_floor = storage.f3d_revs_floor or {}
      merge_floor_into(storage.f3d_revs_floor, fs.revs_floor)
    end
    if fs.dec_sig then
      storage.f3d_dec_sig = storage.f3d_dec_sig or {}
      merge_dec_sig_into(storage.f3d_dec_sig, fs.dec_sig)
    end
  end
  if storage.f3d_extra then
    local ports = sorted_extra_ports()
    for i = 1, #ports do
      local st = storage.f3d_extra[ports[i]]
      if type(st) == "table" then
        if st.revs then
          merge_revs_into(dst, st.revs)
        end
        if st.revs_floor then
          storage.f3d_revs_floor = storage.f3d_revs_floor or {}
          merge_floor_into(storage.f3d_revs_floor, st.revs_floor)
        end
        if st.dec_sig then
          storage.f3d_dec_sig = storage.f3d_dec_sig or {}
          merge_dec_sig_into(storage.f3d_dec_sig, st.dec_sig)
        end
      end
    end
  end
end

-- Merge shared `storage.f3d_revs` / `storage.f3d_revs_floor` / `storage.f3d_dec_sig` back into
-- every client state (`max(existing, shared)`) when `/f3d-perf shared_revs` transitions on -> off
-- (including `/f3d-perf launch reset`), so revisions never regress after toggling off.
function M.sync_shared_to_clients()
  if not storage then
    return
  end
  storage.f3d_rev_dedup = nil
  local shared_revs = storage.f3d_revs
  local shared_floor = storage.f3d_revs_floor
  local shared_dec = storage.f3d_dec_sig
  if type(shared_revs) ~= "table" and type(shared_floor) ~= "table" and type(shared_dec) ~= "table" then
    return
  end
  local function apply_to(st)
    if type(st) ~= "table" then
      return
    end
    if type(shared_revs) == "table" and next(shared_revs) ~= nil then
      st.revs = st.revs or {}
      merge_revs_into(st.revs, shared_revs)
    end
    if type(shared_floor) == "table" and next(shared_floor) ~= nil then
      st.revs_floor = st.revs_floor or {}
      merge_floor_into(st.revs_floor, shared_floor)
    end
    if type(shared_dec) == "table" and next(shared_dec) ~= nil then
      st.dec_sig = st.dec_sig or {}
      merge_dec_sig_into(st.dec_sig, shared_dec)
    end
  end
  local fs = get_first_state and get_first_state() or storage.f3d
  apply_to(fs)
  if storage.f3d_extra then
    local ports = sorted_extra_ports()
    for i = 1, #ports do
      apply_to(storage.f3d_extra[ports[i]])
    end
  end
end

local DEC_HASH_MOD = 2147483647  -- 2^31 - 1; stays exact within 53-bit Lua doubles under * 31

local function compute_dec_sig(found, x0, y0)
  if type(found) ~= "table" then
    return 0, 0
  end
  local entries = {}
  local n = 0
  for _, d in pairs(found) do
    local dec = d and d.decorative
    local pos = d and d.position
    if dec and pos then
      local id = registry.decorative_id(dec.name)
      local lx = math.floor(pos.x) - x0
      local ly = math.floor(pos.y) - y0
      if id > 0 and lx >= 0 and lx < CHUNK and ly >= 0 and ly < CHUNK then
        local amt = math.floor(tonumber(d.amount) or 0) % 256
        n = n + 1
        entries[n] = (((lx * 32 + ly) * 65536 + (id % 65536)) * 256) + amt
        if n >= MAX_DECORATIVES then
          break
        end
      end
    end
  end
  if n == 0 then
    return 0, 0
  end
  table.sort(entries)
  local h = 17
  for i = 1, n do
    h = (h * 31 + (entries[i] % DEC_HASH_MOD)) % DEC_HASH_MOD
  end
  return n, h
end

local function get_dec_sig(si, k)
  if not storage then
    return nil
  end
  local root = shared_revs_on() and storage.f3d_dec_sig or (storage.f3d and storage.f3d.dec_sig)
  local t = root and root[si]
  return t and t[k] or nil
end

local function set_dec_sig(si, k, dn, dh, rv)
  if not storage then
    return
  end
  local root
  if shared_revs_on() then
    storage.f3d_dec_sig = storage.f3d_dec_sig or {}
    root = storage.f3d_dec_sig
  else
    local s = storage.f3d
    if not s then
      return
    end
    s.dec_sig = s.dec_sig or {}
    root = s.dec_sig
  end
  local t = root[si]
  if not t then
    t = {}
    root[si] = t
  end
  t[k] = { dn = dn, dh = dh, rv = rv or 0 }
end

-- Deduplicates `force_shared` bumps from per-client loops (`watched_cliff`, `watch_wires`,
-- `refresh_cliffs`, `refresh_turrets`, etc.) per `(game.tick, tag, si, k)` in `storage` so
-- overlapping clients bump shared `storage.f3d_revs` once per tick while remaining identical on
-- every MP peer.
local function rev_dedup_take(tag, si, k)
  if not storage then
    return true
  end
  local tick = game and game.tick or 0
  local d = storage.f3d_rev_dedup
  if not d or d.t ~= tick then
    d = { t = tick, seen = {} }
    storage.f3d_rev_dedup = d
  end
  local dk = tag .. ":" .. si .. ":" .. k
  if d.seen[dk] then
    return false
  end
  d.seen[dk] = true
  return true
end

local function should_mutate_shared_rev(force_shared, st_override)
  if force_shared or not (get_in_each_client and get_in_each_client()) then
    return true
  end
  local fs = get_first_state and get_first_state() or nil
  local cur = st_override or storage.f3d
  return fs == nil or cur == fs
end

local function surface_rev_floor(si, st_override)
  if shared_revs_on() then
    local fl = storage.f3d_revs_floor
    return fl and fl[si] or 0
  end
  local s = st_override or storage.f3d
  local fl = s and s.revs_floor
  return fl and fl[si] or 0
end

local function rev_table(si)
  if shared_revs_on() then
    storage.f3d_revs = storage.f3d_revs or {}
    local t = storage.f3d_revs[si]
    if not t then
      t = {}
      storage.f3d_revs[si] = t
    end
    return t
  end
  local s = storage.f3d
  s.revs = s.revs or {}
  local t = s.revs[si]
  if not t then
    t = {}
    s.revs[si] = t
  end
  return t
end

local function lod_rev_table(si)
  local s = storage.f3d
  s.lod_revs = s.lod_revs or {}
  local t = s.lod_revs[si]
  if not t then
    t = {}
    s.lod_revs[si] = t
  end
  return t
end

function M.rev(si, k)
  local v
  if shared_revs_on() then
    local t = storage.f3d_revs and storage.f3d_revs[si]
    v = t and t[k] or 0
  else
    local t = storage.f3d.revs and storage.f3d.revs[si]
    v = t and t[k] or 0
  end
  local fl = surface_rev_floor(si)
  return v > fl and v or fl
end

function M.region_rev(si, rx, ry)
  local t = storage.f3d.lod_revs and storage.f3d.lod_revs[si]
  return t and t[key(rx, ry)] or 0
end

function M.all_region_revs(si)
  local t = storage.f3d.lod_revs and storage.f3d.lod_revs[si]
  return t or {}
end

local skip_region_si, skip_region_rx, skip_region_ry, skip_region_tick
local gui_noop_si, gui_noop_cx, gui_noop_cy, gui_noop_tick

function M.skip_next_region_bump(si, rx, ry)
  if not map034() then
    return
  end
  skip_region_si, skip_region_rx, skip_region_ry = si, rx, ry
  skip_region_tick = game and game.tick or 0
end

function M.clear_skip_region_bump()
  skip_region_si, skip_region_rx, skip_region_ry, skip_region_tick = nil, nil, nil, nil
end

function M.set_gui_noop(si, cx, cy)
  if not map034() then
    return
  end
  gui_noop_si, gui_noop_cx, gui_noop_cy = si, cx, cy
  gui_noop_tick = game and game.tick or 0
end

function M.clear_gui_noop()
  gui_noop_si, gui_noop_cx, gui_noop_cy, gui_noop_tick = nil, nil, nil, nil
end

function M.bump_region(si, rx, ry)
  local tick = game and game.tick or 0
  if map034() and skip_region_si == si and skip_region_rx == rx and skip_region_ry == ry
      and skip_region_tick == tick then
    M.clear_skip_region_bump()
    M.counts.region_bump_skips = M.counts.region_bump_skips + 1
    note_count("world_region_bump_skip")
    return false
  end
  M.clear_skip_region_bump()
  local rt = lod_rev_table(si)
  local rk = key(rx, ry)
  rt[rk] = next_rev(rt[rk])
  M.counts.lod_bumps = M.counts.lod_bumps + 1
  note_count("world_lod_bump")
  return true
end

local MAX_EXTRA_ENQUEUE = 64
local enqueue
local extra_enq_tick = -1
local extra_enq_used = {}

local function get_extra_enq_budget()
  local tk = (game and game.tick) or -1
  if tk ~= extra_enq_tick then
    extra_enq_tick = tk
    extra_enq_used = {}
  end
  return extra_enq_used
end

local function enqueue_for_state(st, si, k, budget_state, client_key)
  if type(st) ~= "table" or st.surface_index ~= si or not (st.subs and st.subs[k]) then
    return
  end
  if st.snap and st.snap.k == k then
    st.snap.touched = true
    return
  end
  if st.queued and st.queued[k] then
    return
  end
  local used = budget_state[client_key] or 0
  if used >= MAX_EXTRA_ENQUEUE then
    return
  end
  budget_state[client_key] = used + 1
  local prev = storage.f3d
  storage.f3d = st
  local ok, err = pcall(enqueue, k)
  storage.f3d = prev
  if not ok then
    error(err, 0)
  end
end

local function enqueue_subscribed_chunk(si, k, budget_state)
  if not (perf.on("rev_extra_events") and storage) then
    return
  end
  local fs = get_first_state and get_first_state() or storage.f3d
  enqueue_for_state(fs, si, k, budget_state, 0)
  if storage.f3d_extra then
    local ports = sorted_extra_ports()
    for i = 1, #ports do
      local port = ports[i]
      enqueue_for_state(storage.f3d_extra[port], si, k, budget_state, port)
    end
  end
end

-- (map_teams.lua) What `state`'s force remembers of a chunk changed: its far view of the region is out of date.
function M.region_remembered(state, si, cx, cy)
  state.lod_revs = state.lod_revs or {}
  local rt = state.lod_revs[si] or {}
  state.lod_revs[si] = rt
  local rk = key(math.floor(cx / M.REGION), math.floor(cy / M.REGION))
  rt[rk] = next_rev(rt[rk])
end

-- Whether a change would tell of other teams: of a thing of theirs, or of who knows what, somewhere out of sight. The
-- region's count (`lodr`) leaves it out; it goes up once the force has looked there (region_remembered). Trees, ore and
-- nests are live everywhere (`open`, the ground, too), so theirs count.
-- (Ground nobody of the force has explored has no part in the far view yet: chart_gate.)
local function out_of_sight(si, position, entity, open)
  local surface = game.get_surface(si)
  if surface and surface.valid and teams.unknown_at(surface, position) then
    return true
  end
  if open or not teams.on() then
    return false
  end
  if entity and entity.valid and entity_affects_lod(entity) then
    return teams.hides(entity)
  end
  return surface ~= nil and surface.valid and teams.dark(surface, position)
end

-- Raises the counts of the chunk at `position` and of neighbours within 2 tiles (a belt's or pipe's
-- look follows the ones next to it, which may be across the edge).
function M.bump(si, position, entity, open, force_shared, unsynced)
  local o34 = map034()
  local x, y = position.x or position[1], position.y or position[2]
  local cx, cy = math.floor(x / CHUNK), math.floor(y / CHUNK)
  if o34 and entity == nil and gui_noop_si == si and gui_noop_cx == cx and gui_noop_cy == cy
      and gui_noop_tick == (game and game.tick or 0) then
    M.clear_gui_noop()
    M.counts.gui_noop_skips = M.counts.gui_noop_skips + 1
    note_count("world_gui_noop_skip")
    return
  end
  local bump_lod = not (o34 and entity and not entity_affects_lod(entity)) and not out_of_sight(si, position, entity, open)
  local use_shared = shared_revs_on()
  local mutate_rev = (not use_shared) or should_mutate_shared_rev(force_shared)
  local dedup_tag = (use_shared and type(force_shared) == "string") and force_shared or nil
  local t = mutate_rev and rev_table(si) or nil
  local fl = t and surface_rev_floor(si) or 0
  local rt = bump_lod and lod_rev_table(si) or nil
  local lx, ly = x - cx * CHUNK, y - cy * CHUNK
  local x0 = lx < 2 and -1 or 0
  local x1 = lx > CHUNK - 2 and 1 or 0
  local y0 = ly < 2 and -1 or 0
  local y1 = ly > CHUNK - 2 and 1 or 0
  local counted = storage.f3d.counted
  local sent = (unsynced and storage.f3d.sent) or nil
  local count_bo = storage.f3d.count_bo
  local subs = storage.f3d.subs
  local on_surf = si == storage.f3d.surface_index
  if not on_surf then
    counted = nil
    sent = nil
  end
  local multi = x0 ~= 0 or x1 ~= 0 or y0 ~= 0 or y1 ~= 0
  local seen_regions = (bump_lod and (not o34 or multi)) and {} or nil
  if not bump_lod then
    M.counts.lod_bump_skips = M.counts.lod_bump_skips + 1
    note_count("world_lod_bump_skip")
  end
  local extra_enq_budget = (unsynced and perf.on("rev_extra_events")) and get_extra_enq_budget() or nil
  for dy = y0, y1 do
    for dx = x0, x1 do
      local ncx, ncy = cx + dx, cy + dy
      local k = key(ncx, ncy)
      if t and (not dedup_tag or rev_dedup_take(dedup_tag, si, k)) then
        local cur = t[k] or 0
        if fl > cur then
          cur = fl
        end
        t[k] = next_rev(cur)
        M.counts.revs_bumps = M.counts.revs_bumps + 1
        note_count("world_revs_bump")
      end
      if bump_lod then
        local rk = key(math.floor(ncx / M.REGION), math.floor(ncy / M.REGION))
        if not seen_regions or not seen_regions[rk] then
          if seen_regions then
            seen_regions[rk] = true
          end
          rt[rk] = next_rev(rt[rk])
          M.counts.lod_bumps = M.counts.lod_bumps + 1
          note_count("world_lod_bump")
        end
      end
      if counted then
        counted[k] = nil -- an event changed it: the client was told, so count_check starts again from here
      end
      if sent then
        sent[k] = nil -- rev-only bump: client has not seen a delta, so never recertify via `kept`
      end
      if on_surf and count_bo then
        count_bo[k] = nil
      end
      if not o34 and on_surf and subs and subs[k] then
        storage.f3d.count_qstreak = nil
        storage.f3d.count_iv = nil
        storage.f3d.count_next = nil
      end
      if extra_enq_budget then
        enqueue_subscribed_chunk(si, k, extra_enq_budget)
      end
    end
  end
end

local MAX_BUMP_CHUNKS = 4096

-- Bumps a single chunk's revision without touching `lod_revs` (for `on_chunk_deleted`, where
-- `lod.lua` already bumps region revisions once per region, and for silent decorative drift).
function M.bump_chunk_rev(si, cx, cy, force_shared)
  if not (si and cx and cy) then
    return
  end
  local k = key(cx, cy)
  local use_shared = shared_revs_on()
  local mutate_rev = (not use_shared) or should_mutate_shared_rev(force_shared)
  local dedup_tag = (use_shared and type(force_shared) == "string") and force_shared or nil
  if mutate_rev and (not dedup_tag or rev_dedup_take(dedup_tag, si, k)) then
    local t = rev_table(si)
    local cur = t[k] or 0
    local fl = surface_rev_floor(si)
    if fl > cur then
      cur = fl
    end
    t[k] = next_rev(cur)
    M.counts.revs_bumps = M.counts.revs_bumps + 1
    note_count("world_revs_bump")
  end
  local s = storage.f3d
  if s and si == s.surface_index then
    if s.counted then
      s.counted[k] = nil
    end
    if s.sent then
      s.sent[k] = nil
    end
    if s.count_bo then
      s.count_bo[k] = nil
    end
    if not map034() and s.subs and s.subs[k] then
      s.count_qstreak = nil
      s.count_iv = nil
      s.count_next = nil
    end
    if s.snap and s.snap.cx == cx and s.snap.cy == cy then
      s.snap.touched = true
    end
  end
end

-- Invalidates every chunk revision on surface `si` (`on_surface_cleared`, `on_surface_deleted`,
-- `on_surface_imported`): raises a per-surface floor above every prior revision (including 0) and
-- drops stale per-chunk entries for `si`.
function M.invalidate_surface_revs(si, s_override)
  if not (si and storage) then
    return
  end
  local st = s_override or storage.f3d
  local use_shared = shared_revs_on()
  if (not use_shared) or should_mutate_shared_rev(false, st) then
    local revs_root, floor_root
    if use_shared then
      storage.f3d_revs = storage.f3d_revs or {}
      storage.f3d_revs_floor = storage.f3d_revs_floor or {}
      revs_root = storage.f3d_revs
      floor_root = storage.f3d_revs_floor
    else
      if not st then
        return
      end
      st.revs = st.revs or {}
      st.revs_floor = st.revs_floor or {}
      revs_root = st.revs
      floor_root = st.revs_floor
    end
    local max_r = floor_root[si] or 0
    local old_t = revs_root[si]
    if type(old_t) == "table" then
      for _, v in pairs(old_t) do
        if type(v) == "number" and v > max_r then
          max_r = v
        end
      end
    end
    floor_root[si] = next_rev(max_r)
    revs_root[si] = nil
    if use_shared and storage.f3d_dec_sig then
      storage.f3d_dec_sig[si] = nil
    elseif not use_shared and st and st.dec_sig then
      st.dec_sig[si] = nil
    end
    M.counts.revs_bumps = M.counts.revs_bumps + 1
    note_count("world_revs_bump")
  end
  if st and st.surface_index == si then
    if st.counted then
      st.counted = {}
    end
    if st.sent then
      st.sent = {}
    end
    st.count_bo, st.count_qstreak, st.count_iv, st.count_next = nil, nil, nil, nil
    if st.snap then
      st.snap.touched = true
    end
  end
end

local function bump_chunk_list(si, chunks)
  local o34 = map034()
  local mutate_rev = (not shared_revs_on()) or should_mutate_shared_rev(false)
  local t = mutate_rev and rev_table(si) or nil
  local fl = t and surface_rev_floor(si) or 0
  local rt = lod_rev_table(si)
  local seen_regions = {}
  local s = storage.f3d
  local on_surf = s ~= nil and si == s.surface_index
  local counted = on_surf and s.counted or nil
  local sent = on_surf and s.sent or nil
  local count_bo = on_surf and s.count_bo or nil
  local subs = on_surf and s.subs or nil
  local snap = on_surf and s.snap or nil
  local extra_enq_budget = perf.on("rev_extra_events") and get_extra_enq_budget() or nil
  for i = 1, #chunks do
    local cx, cy = chunks[i][1], chunks[i][2]
    local k = key(cx, cy)
    if t then
      local cur = t[k] or 0
      if fl > cur then
        cur = fl
      end
      t[k] = next_rev(cur)
      M.counts.revs_bumps = M.counts.revs_bumps + 1
      note_count("world_revs_bump")
    end
    local rk = key(math.floor(cx / M.REGION), math.floor(cy / M.REGION))
    if not seen_regions[rk] then
      seen_regions[rk] = true
      rt[rk] = next_rev(rt[rk])
      M.counts.lod_bumps = M.counts.lod_bumps + 1
      note_count("world_lod_bump")
    end
    if counted then
      counted[k] = nil
    end
    if sent then
      sent[k] = nil
    end
    if count_bo then
      count_bo[k] = nil
    end
    if not o34 and subs and subs[k] then
      s.count_qstreak = nil
      s.count_iv = nil
      s.count_next = nil
    end
    if snap and snap.cx == cx and snap.cy == cy then
      snap.touched = true
    end
    if extra_enq_budget then
      enqueue_subscribed_chunk(si, k, extra_enq_budget)
    end
  end
end

-- Bumps every chunk overlapping `area` (BoundingBox) plus a 2-tile neighbor margin (`on_area_cloned`).
function M.bump_area(si, area)
  if not (si and type(area) == "table") then
    return
  end
  local lt = area.left_top or area[1]
  local rb = area.right_bottom or area[2]
  local x1 = tonumber(lt and (lt.x or lt[1]))
  local y1 = tonumber(lt and (lt.y or lt[2]))
  local x2 = tonumber(rb and (rb.x or rb[1]))
  local y2 = tonumber(rb and (rb.y or rb[2]))
  if not (x1 and y1 and x2 and y2) then
    return
  end
  if x1 > x2 then x1, x2 = x2, x1 end
  if y1 > y2 then y1, y2 = y2, y1 end
  local cx1 = math.floor((x1 - 2) / CHUNK)
  local cy1 = math.floor((y1 - 2) / CHUNK)
  local cx2 = math.floor((x2 + 2) / CHUNK)
  local cy2 = math.floor((y2 + 2) / CHUNK)
  if (cx2 - cx1 + 1) * (cy2 - cy1 + 1) > MAX_BUMP_CHUNKS then
    M.invalidate_surface_revs(si)
    return
  end
  local chunks = {}
  for cy = cy1, cy2 do
    for cx = cx1, cx2 do
      chunks[#chunks + 1] = { cx, cy }
    end
  end
  bump_chunk_list(si, chunks)
end

-- Bumps every unique chunk touched by `on_brush_cloned` destination tiles plus a 2-tile margin.
function M.bump_brush(si, source_positions, source_offset, destination_offset)
  if not (si and type(source_positions) == "table") then
    return
  end
  local sx = type(source_offset) == "table" and tonumber(source_offset.x or source_offset[1]) or 0
  local sy = type(source_offset) == "table" and tonumber(source_offset.y or source_offset[2]) or 0
  local dx = type(destination_offset) == "table" and tonumber(destination_offset.x or destination_offset[1]) or 0
  local dy = type(destination_offset) == "table" and tonumber(destination_offset.y or destination_offset[2]) or 0
  local ox, oy = dx - sx, dy - sy
  local seen, chunks = {}, {}
  for _, p in pairs(source_positions) do
    if type(p) == "table" then
      local px = tonumber(p.x or p[1])
      local py = tonumber(p.y or p[2])
      if px and py then
        local tx, ty = px + ox, py + oy
        local cx1 = math.floor((tx - 2) / CHUNK)
        local cx2 = math.floor((tx + 2) / CHUNK)
        local cy1 = math.floor((ty - 2) / CHUNK)
        local cy2 = math.floor((ty + 2) / CHUNK)
        for cy = cy1, cy2 do
          for cx = cx1, cx2 do
            local k = key(cx, cy)
            if not seen[k] then
              seen[k] = true
              chunks[#chunks + 1] = { cx, cy }
              if #chunks > MAX_BUMP_CHUNKS then
                M.invalidate_surface_revs(si)
                return
              end
            end
          end
        end
      end
    end
  end
  if #chunks > 0 then
    bump_chunk_list(si, chunks)
  end
end

function M.is_subscribed(surface, position)
  local s = storage.f3d
  if not s.client or surface.index ~= s.surface_index then
    return false
  end
  local cx, cy = math.floor(position.x / CHUNK), math.floor(position.y / CHUNK)
  local k = key(cx, cy)
  -- (One waiting to be explored, s.unc, comes whole then, with all that happened in it.)
  return s.subs[k] ~= nil and not (s.unc and s.unc[k]) and not teams.unknown(surface, cx, cy)
end

-- What the client isn't told of other teams (map_teams.lua). s.tv: the subscribed chunks whose copy at the client
-- lacks something out of sight ("cx,cy" -> true): sent again once they are in sight (teams_step).
function M.withhold(surface, position)
  if M.is_subscribed(surface, position) then
    local s = storage.f3d
    s.tv = s.tv or {}
    s.tv[key(math.floor(position.x / CHUNK), math.floor(position.y / CHUNK))] = true
  end
end

-- Something about a chunk changed that no event told of and only its records show (tree_watch.lua): its count alone goes
-- up, not its region's. Returns it.
function M.bump_chunk(si, k)
  local t = rev_table(si)
  t[k] = next_rev(math.max(t[k] or 0, surface_rev_floor(si))) -- (below the floor M.rev would not move)
  return t[k]
end

-- Whether the client must not hear of this (valid) entity, or of its having stood at `at` on `surface`.
function M.hidden(entity, surface, at)
  if at then
    if not (teams.other(entity) and teams.dark(surface, at)) then
      return false
    end
  elseif not teams.hides(entity) then
    return false
  end
  surface, at = surface or entity.surface, at or entity.position
  if teams.dark(surface, at) then
    M.withhold(surface, at)
  end
  return true
end

-- Whether a place is out of sight, for what is nobody's but would tell of another team there (remnants).
function M.dark(surface, position)
  if not teams.dark(surface, position) then
    return false
  end
  M.withhold(surface, position)
  return true
end

local concat = table.concat
M.wire_signature = world_chunk.wire_signature
M.record = world_chunk.record
M.record_text = world_chunk.record_text
teams.init({ shape = world_chunk.shape, remembered = M.region_remembered })

-- A chunk's place in the client's order, nearest the character first. A list subscription (`c`)
-- gives each chunk its place in `s.rank`; a square one (`w`) orders by squared distance from its
-- middle, then row by row, as the client's ring_order does (world.gd), worked out from the chunk.
-- With the client's view direction (`sub` f, I18) a chunk behind it counts as further away: up to
-- twice its distance straight behind (BEHIND), as the client's prio_order, so what the camera looks
-- at and where the character walks comes first. Integers all the way (the most, 101x101 chunks with
-- f, is under 1e14, exact in a double): the same order on every peer.
local BEHIND = 3
local DIST_SCALE = 65536

local function distance_of(s, dx, dy)
  local d = (dx * dx + dy * dy) * DIST_SCALE
  local f = s.sub_f
  if f then
    local dot = dx * f[1] + dy * f[2]
    if dot < 0 then
      d = d + BEHIND * dot * dot
    end
  end
  return d
end

local function rank_of(s, k)
  local o = s.sub_o
  if o then
    local c = s.subs[k]
    if not c then
      return math.huge
    end
    local side = 2 * s.sub_r + 1
    local dx, dy = c[1] - o[1], c[2] - o[2]
    return distance_of(s, dx, dy) * side * side + (dy + s.sub_r) * side + dx + s.sub_r
  end
  return s.rank and s.rank[k] or math.huge
end

-- The queue (s.queue) holds chunk keys from its head, q.h (1 when absent), on: a chunk sent moves the
-- head on and stays in the list until COMPACT_AT have gathered before it. table.remove(q, 1) shifted the
-- whole queue for each chunk: 60 us with 10,201 queued, up to four times a tick. The head is a field
-- of the list itself, so a list made anew starts at 1 (and a save without it too). The same for the
-- chunks told as kept (s.kept).
local COMPACT_AT = 1024

local function qhead(q)
  return q.h or 1
end

-- How many are waiting in a list with a head.
local function qlen(q)
  return #q - (q.h or 1) + 1
end

-- Takes the first of list `q` (s[field]); returns it, or nil when it is empty.
local function qpop(s, field)
  local q = s[field]
  local h = q.h or 1
  local k = q[h]
  if k == nil then
    return nil
  end
  if h >= #q then
    s[field] = {}
  elseif h >= COMPACT_AT then
    local rest = {}
    for i = h + 1, #q do
      rest[#rest + 1] = q[i]
    end
    s[field] = rest
  else
    q.h = h + 1
  end
  return k
end

-- What is queued, from the head, as a new list (h 1).
local function qlist(q)
  local out = {}
  for i = q.h or 1, #q do
    out[#out + 1] = q[i]
  end
  return out
end

local function is_near_chunk(s, k)
  local o = s.sub_o
  if not o then
    return false
  end
  local c = s.subs[k]
  if not c then
    return false
  end
  return math.max(math.abs(c[1] - o[1]), math.abs(c[2] - o[2])) <= NEAR_CHUNK_RING
end

-- Where rank `rank` goes in list `q` (from `lo`, default q.h or 1, to `hi`, default #q + 1), by rank_of.
local function qplace(s, q, rank, lo, hi)
  lo = lo or q.h or 1
  hi = hi or (#q + 1)
  while lo < hi do
    local mid = math.floor((lo + hi) / 2)
    local r = rank_of(s, q[mid])
    if r <= rank then
      lo = mid + 1
    else
      hi = mid
    end
  end
  return lo
end

-- A chunk's bucket in a requeue (requeue_now, the job): its squared distance with the view direction.
local function bucket_of(s, r)
  local side = 2 * s.sub_r + 1
  return math.floor(math.floor(r / (side * side)) / DIST_SCALE)
end

-- requeue_slices (perf.lua): a long square queue put in a new order (the view turned, the middle moved)
-- by a job over the ticks after (s.rq) instead of at once in the packet handler, where it took several
-- ms with 10,000 queued each time the camera turned during a join. Phase 1 deals the queue's chunks into
-- buckets by their squared distance (with the view direction), REQUEUE_PER_TICK a tick, while chunks are
-- still taken from the queue in its old order; phase 2 makes the queue anew from the buckets in order,
-- each sorted on its own (ranks are unique), as requeue_now does at once, skipping what was taken or
-- dropped meanwhile. A queue of up to REQUEUE_NOW is still ordered at once. rq: {phase, src (the list
-- dealt), i, buckets (d -> keys), top, d (the next bucket read out), tail (no rank), rank (key -> rank,
-- while dealt and not yet read out), n (dealt), out (read out)}. In storage, from packets and ticks.
local REQUEUE_NOW = 512
local REQUEUE_PER_TICK = 1024

-- Puts chunk k, of rank `rank`, in the job's buckets.
local function rq_put(s, rq, k, rank)
  rq.n = rq.n + 1
  if rank == math.huge then
    rq.rank[k] = -1  -- (a mark: no infinity kept in storage)
    rq.tail[#rq.tail + 1] = k
    return
  end
  rq.rank[k] = rank
  local d = bucket_of(s, rank)
  local b = rq.buckets[d]
  if not b then
    b = {}
    rq.buckets[d] = b
    if d > rq.top then
      rq.top = d
    end
  end
  b[#b + 1] = k
end

-- Deals chunk k into the job's buckets, once.
local function rq_deal(s, rq, k)
  if s.queued[k] and rq.rank[k] == nil then
    rq_put(s, rq, k, rank_of(s, k))
  end
end

-- The queue is kept in the client's order (nearest the character first, rank_of), whatever
-- queued a chunk: a new subscription, a chunk Factorio has just generated, a resend. Otherwise,
-- after a jump, chunks queued for the old place and land generated in Factorio's own order went
-- first, and the ground under the character came last.
-- (While a requeue job runs, s.rq: a chunk queued meanwhile goes into its buckets too, or, once they are
-- being read out, into the new queue by its rank if its bucket was read out already.)
enqueue = function(k)
  local s = storage.f3d
  if s.queued[k] then
    return
  end
  s.queued[k] = true
  if s.count_bo then
    s.count_bo[k] = nil
  end
  if s.subs[k] then
    s.count_qstreak = nil
    s.count_iv = nil
    s.count_next = nil
  end
  local rank = rank_of(s, k)
  local near_first = perf.on("near_first") and s.sub_o ~= nil
  local near = near_first and is_near_chunk(s, k)
  local rq = s.rq
  if rq then
    if near then
      rq.rank[k] = nil
    elseif rq.phase == 1 then
      rq_put(s, rq, k, rank)  -- (and in the old queue below, so it can still be taken meanwhile)
    elseif rank == math.huge or bucket_of(s, rank) >= rq.d then
      rq_put(s, rq, k, rank)
      return
    end
  end
  local q = s.queue
  if near_first then
    local head = qhead(q)
    local split = head
    while split <= #q and is_near_chunk(s, q[split]) do
      split = split + 1
    end
    if near then
      table.insert(q, qplace(s, q, rank, head, split), k)
    else
      table.insert(q, qplace(s, q, rank, split, #q + 1), k)
    end
  else
    table.insert(q, qplace(s, q, rank), k)
  end
end

M.enqueue = enqueue

-- The client's copies of chunks it subscribes to again: [surface index, cx, cy, rv, n]. Kept only
-- for chunks still queued.
local function take_have(s, have)
  s.have = s.have or {}
  for k in pairs(s.have) do
    if not s.queued[k] then
      s.have[k] = nil
    end
  end
  if type(have) == "table" then
    local n = 0
    for _, h in pairs(have) do
      if type(h) == "table" and tonumber(h[1]) and M.chunk_in(h[2]) and M.chunk_in(h[3]) and tonumber(h[4])
          and tonumber(h[5]) and n < MAX_SUBSCRIPTIONS then
        local k = key(M.chunk_in(h[2]), M.chunk_in(h[3]))
        if s.queued[k] then
          local h_si = math.floor(tonumber(h[1]))
          local entry = { si = h_si, rv = math.floor(tonumber(h[4])), n = math.floor(tonumber(h[5])) }
          if perf.on("rev_extra_events") and s.client and s.client.dc then
            local dsig = get_dec_sig(h_si, k)
            if dsig then
              entry.dn, entry.dh = dsig.dn, dsig.dh
            end
          end
          s.have[k] = entry
        end
        n = n + 1
      end
    end
  end
end

-- Chunks the client keeps after they leave its square (`kept`, I18): when a chunk is dropped, its
-- change count then is noted, and a few ticks later (kept_step, under the work budget) the client is
-- told the counts its copy matches, if nothing changed there meanwhile and its entities still number
-- what the bridge last knew the client has. The client's copy then carries those counts, so coming
-- back to it is answered `same` even when things were built there while it was in view (its copy got
-- them as `add` and `del`). For a client whose hello says `lv`.
local MAX_KEPT = 2048     -- noted and not yet told at most (the rest are not told: a snapshot later)
local KEPT_PER_TICK = 16  -- counted a tick at most

-- A chunk the client no longer wants.
local function drop_sub(s, k)
  local c = s.subs[k]
  local sent = s.sent and s.sent[k]
  if c and s.client and s.client.lv and not s.queued[k] and not (s.snap and s.snap.k == k)
      and not (s.tv and s.tv[k]) and not (s.unc and s.unc[k])
      and sent and sent.si == s.surface_index then
    -- Sent and not to be sent again: the client's copy is as the bridge last told it.
    s.kept = s.kept or {}
    if qlen(s.kept) < MAX_KEPT then
      s.kept[#s.kept + 1] = { k, c[1], c[2], s.surface_index, M.rev(s.surface_index, k), s.hull and s.hull[k] }
    end
  end
  tree_looks.dropping(s, k)
  s.subs[k] = nil
  -- The client forgets a chunk's far belt lanes with it (belt_items.lua): sent again if it comes back.
  if s.far then
    s.far.sent[k] = nil
    -- A quick return may happen before the next far round prunes stale static snapshots.
    if s.far.done then
      s.far.done[k] = nil
    end
    if s.far.dirty then
      s.far.dirty[k] = nil
    end
    if s.far.empty then
      s.far.empty[k] = nil
    end
    if s.far.inside then
      s.far.inside[k] = nil
    end
    if s.far.straddle then
      s.far.straddle[k] = nil
    end
    if s.far.force then
      s.far.force[k] = nil
    end
    if s.far.edge and s.far.edge.partial then
      s.far.edge.partial[k] = nil
    end
    if s.far.cur and s.far.cur.key == k then
      s.far.cur = nil
    end
  end
  if s.looks then
    s.looks[k] = nil
  end
  remains.dropping(s, k)
  if s.gone then
    s.gone[k] = nil
  end
  if s.have then
    s.have[k] = nil
  end
  if s.dec_queued then
    s.dec_queued[k] = nil
  end
  if s.sent then
    s.sent[k] = nil
  end
  if s.hull then
    s.hull[k] = nil
  end
  if s.count_bo then
    s.count_bo[k] = nil
  end
  if s.tv then
    s.tv[k] = nil
  end
  if s.unc then
    s.unc[k] = nil
  end
end

-- A requeue job stopped: what it holds goes back into the queue (in no order: a new order follows).
local function rq_stop(s)
  local rq = s.rq
  if not rq then
    return
  end
  s.rq = nil
  if rq.phase == 2 then
    -- (Phase 1 leaves the old queue whole; phase 2 has the chunks not read out yet in its buckets.)
    local q = s.queue
    for d = rq.d, rq.top do
      for _, k in ipairs(rq.buckets[d] or {}) do
        if s.queued[k] and rq.rank[k] then
          rq.rank[k] = nil
          q[#q + 1] = k
        end
      end
    end
    for _, k in ipairs(rq.tail) do
      if s.queued[k] and rq.rank[k] then
        rq.rank[k] = nil
        q[#q + 1] = k
      end
    end
  end
end

-- One tick of the requeue job, up to `limit` chunks; returns how many it went through.
local function rq_step(s, limit)
  local rq = s.rq
  if not rq then
    return 0
  end
  local n = 0
  if rq.phase == 1 then
    local src = rq.src
    while rq.i <= #src and n < limit do
      rq_deal(s, rq, src[rq.i])
      rq.i = rq.i + 1
      n = n + 1
    end
    if rq.i <= #src then
      return n
    end
    -- Every chunk queued is in the buckets: the queue keeps any remaining near chunks ahead of outer buckets.
    local keep = {}
    if perf.on("near_first") and s.sub_o then
      local q = s.queue
      for idx = qhead(q), #q do
        local k = q[idx]
        if s.queued[k] and is_near_chunk(s, k) and rq.rank[k] == nil then
          keep[#keep + 1] = k
        end
      end
    end
    rq.phase, rq.src, rq.d = 2, nil, 0
    s.queue = keep
  end
  local q = s.queue
  local queued, ranks = s.queued, rq.rank
  local by_rank = function(a, b) return ranks[a] < ranks[b] end
  while rq.d <= rq.top and n < limit do
    local b = rq.buckets[rq.d]
    if b then
      rq.buckets[rq.d] = nil
      if #b > 1 then
        table.sort(b, by_rank)
      end
      for _, k in ipairs(b) do
        if queued[k] and ranks[k] then
          q[#q + 1] = k
          rq.out = rq.out + 1
        end
        ranks[k] = nil
      end
      n = n + #b
    end
    rq.d = rq.d + 1
    n = n + 0.0625 -- (most distances have no chunk)
  end
  if rq.d > rq.top then
    for _, k in ipairs(rq.tail) do
      if queued[k] and ranks[k] then
        q[#q + 1] = k
      end
    end
    s.rq = nil
  end
  return n
end

-- Chunks a requeue job holds that aren't in the queue yet (phase 2), for queue_length.
local function rq_waiting(s)
  local rq = s.rq
  if not (rq and rq.phase == 2) then
    return 0
  end
  return math.max(0, rq.n - rq.out)
end

-- The queue put in the client's order again (rank_of). A long one (a resend of a whole square) is
-- dealt into buckets by squared distance, each sorted on its own, instead of one sort of thousands;
-- with requeue_slices over the ticks after (the job above).
local function requeue_now(s)
  local q = qlist(s.queue)
  s.queue = q
  local rank = {}
  for _, k in ipairs(q) do
    rank[k] = rank_of(s, k)
  end
  local by_rank = function(a, b) return rank[a] < rank[b] end
  local near_first = perf.on("near_first") and s.sub_o ~= nil
  if #q <= REQUEUE_NOW or not s.sub_o then
    if near_first then
      local near, outer = {}, {}
      for _, k in ipairs(q) do
        if is_near_chunk(s, k) then
          near[#near + 1] = k
        else
          outer[#outer + 1] = k
        end
      end
      table.sort(near, by_rank)
      table.sort(outer, by_rank)
      for _, k in ipairs(outer) do
        near[#near + 1] = k
      end
      s.queue = near
      return
    end
    table.sort(q, by_rank)
    return
  end
  local near, buckets, tail = {}, {}, {}
  for _, k in ipairs(q) do
    local r = rank[k]
    if near_first and is_near_chunk(s, k) then
      near[#near + 1] = k
    elseif r == math.huge then
      tail[#tail + 1] = k
    else
      local d = bucket_of(s, r)
      local b = buckets[d]
      if not b then
        b = {}
        buckets[d] = b
      end
      b[#b + 1] = k
    end
  end
  -- The buckets' own distances in order (a view direction stretches them past 2 r^2).
  local ds = {}
  for d in pairs(buckets) do
    ds[#ds + 1] = d
  end
  table.sort(ds)
  local out = {}
  if near_first then
    table.sort(near, by_rank)
    for _, k in ipairs(near) do
      out[#out + 1] = k
    end
  end
  for _, d in ipairs(ds) do
    local b = buckets[d]
    table.sort(b, by_rank)
    for _, k in ipairs(b) do
      out[#out + 1] = k
    end
  end
  for _, k in ipairs(tail) do
    out[#out + 1] = k
  end
  s.queue = out
end

local function requeue(s)
  rq_stop(s)
  if s.sub_o and qlen(s.queue) > REQUEUE_NOW and perf.on("requeue_slices") then
    local q = s.queue
    if perf.on("near_first") then
      local near, outer = {}, {}
      for i = qhead(q), #q do
        local k = q[i]
        if s.queued[k] then
          if is_near_chunk(s, k) then
            near[#near + 1] = k
          else
            outer[#outer + 1] = k
          end
        end
      end
      if #near > 1 then
        local rank = {}
        for _, k in ipairs(near) do
          rank[k] = rank_of(s, k)
        end
        table.sort(near, function(a, b) return rank[a] < rank[b] end)
      end
      local merged = {}
      for _, k in ipairs(near) do
        merged[#merged + 1] = k
      end
      for _, k in ipairs(outer) do
        merged[#merged + 1] = k
      end
      s.queue = merged
      s.rq = { phase = 1, src = outer, i = 1, buckets = {}, top = 0, d = 0, tail = {}, rank = {}, n = 0, out = 0 }
      return
    end
    s.rq = { phase = 1, src = q, i = qhead(q), buckets = {}, top = 0, d = 0, tail = {}, rank = {}, n = 0, out = 0 }
    return
  end
  requeue_now(s)
end
M.requeue_step = rq_step  -- (tests)

local function wake_far(s)
  if s.far then
    if s.far_st and not perf.on("bfar_rounds") then
      s.far.wake = true
    end
    if s.far.edge then
      s.far.edge.changed = true
    end
  end
end

-- Replace the subscription set. `list` is ordered nearest first, which is the order chunks
-- are sent in.
function M.subscribe(list, have)
  local s = storage.f3d
  -- (A requeue job's chunks are still `queued`: in the new queue below.)
  s.rq = nil
  s.sub_o, s.sub_r, s.sub_rows, s.sub_n, s.sub_f = nil, nil, nil, nil, nil
  local want, order = {}, {}
  for _, c in pairs(list) do
    local cx, cy = type(c) == "table" and M.chunk_in(c[1]), type(c) == "table" and M.chunk_in(c[2])
    if cx and cy and #order < MAX_SUBSCRIPTIONS then
      local k = key(cx, cy)
      if not want[k] then
        want[k] = { cx, cy }
        order[#order + 1] = k
      end
    end
  end
  for k in pairs(s.subs) do
    if not want[k] then
      drop_sub(s, k)
    end
  end
  s.rank = {}
  for i, k in ipairs(order) do
    s.rank[k] = i
  end
  s.order = order
  -- Still wanted and not sent yet, or new: in the new order.
  local queue = {}
  for _, k in ipairs(order) do
    if s.queued[k] or not s.subs[k] then
      if not s.subs[k] then
        wake_far(s)
      end
      s.subs[k] = want[k]
      queue[#queue + 1] = k
    end
  end
  s.queue, s.queued = queue, {}
  for _, k in ipairs(queue) do
    s.queued[k] = true
  end
  take_have(s, have)
end

-- The client's view distance reaches 50 chunks, a 101x101 square of 10,201. As a list (`c`) that
-- is about 120 KB, more than a datagram carries, and replacing the whole set took 12-18 ms of a
-- tick each time it changed. So the client sends its square instead (`sub` `o`, `r`, `w`): the
-- middle chunk, how far it reaches, and per row of chunks the runs it wants. Only the chunks that
-- came or went since the last one are touched, row by row; the order (rank_of) comes from the
-- middle, as the client's own.
M.MAX_RADIUS = 50

-- A row's runs from a packet, [cy, x, count, x, count, ...], as sorted, merged inclusive pairs
-- {x1, x2, x1, x2, ...} within lo..hi, added to `into` (empty when there are none).
local function row_runs(row, lo, hi, into)
  local runs = {}
  for i = 2, #row - 1, 2 do
    local x, n = M.chunk_in(row[i]), tonumber(row[i + 1])
    if x and n and n >= 1 then
      local x1, x2 = math.max(x, lo), math.min(x + math.floor(math.min(n, 2 * M.MAX_RADIUS + 1)) - 1, hi)
      if x1 <= x2 then
        runs[#runs + 1] = { x1, x2 }
      end
    end
  end
  for i = 1, #into, 2 do
    runs[#runs + 1] = { into[i], into[i + 1] }
  end
  table.sort(runs, function(a, b) return a[1] < b[1] or (a[1] == b[1] and a[2] < b[2]) end)
  local out = {}
  for _, r in ipairs(runs) do
    if #out > 0 and r[1] <= out[#out] + 1 then
      out[#out] = math.max(out[#out], r[2])
    else
      out[#out + 1] = r[1]
      out[#out + 1] = r[2]
    end
  end
  return out
end

-- Calls fn(cx) for each chunk of runs `a` not in runs `b` (both as row_runs returns them, or nil).
local function each_minus(a, b, fn)
  if not a then
    return
  end
  local nb = b and #b or 0
  local j = 1
  for i = 1, #a, 2 do
    local x, x2 = a[i], a[i + 1]
    while x <= x2 do
      while j <= nb and b[j + 1] < x do
        j = j + 2
      end
      if j > nb or b[j] > x2 then
        for cx = x, x2 do
          fn(cx)
        end
        break
      end
      for cx = x, b[j] - 1 do
        fn(cx)
      end
      x = b[j + 1] + 1
    end
  end
end

-- Whether chunk x is in a row's runs.
local function in_runs(runs, x)
  if runs then
    for i = 1, #runs, 2 do
      if x >= runs[i] and x <= runs[i + 1] then
        return true
      end
    end
  end
  return false
end

-- The nearest COUNT_NEAR subscribed chunks, nearest first (count_check counts them in turn): looked
-- for ring by ring round the middle, so a full square costs a handful of rings.
local function nearest_order(s)
  local o, R = s.sub_o, s.sub_r
  local found = {}
  local want = math.min(COUNT_NEAR, s.sub_n)
  for r = 0, R do
    if #found >= want then
      break
    end
    for dy = -r, r do
      local step = (dy == -r or dy == r) and 1 or 2 * r
      for dx = -r, r, step do
        local k = key(o[1] + dx, o[2] + dy)
        if s.subs[k] then
          found[#found + 1] = k
        end
      end
    end
  end
  local rank = {}
  for _, k in ipairs(found) do
    rank[k] = rank_of(s, k)
  end
  table.sort(found, function(a, b) return rank[a] < rank[b] end)
  for i = #found, COUNT_NEAR + 1, -1 do
    found[i] = nil
  end
  return found
end

-- A square subscription (handlers.sub with `o`, `r`, `w`): see M.MAX_RADIUS. False if malformed.
-- `f`, optional: the client's view direction, [fx, fy] with a length of about 256 (I18); the queue
-- puts chunks behind it later (rank_of).
local function view_dir_in(f)
  if type(f) ~= "table" then
    return nil
  end
  local fx, fy = tonumber(f[1]), tonumber(f[2])
  if not (fx and fy and fx == fx and fy == fy) then
    return nil
  end
  fx = math.max(-256, math.min(256, math.floor(fx)))
  fy = math.max(-256, math.min(256, math.floor(fy)))
  if fx == 0 and fy == 0 then
    return nil
  end
  return { fx, fy }
end

function M.subscribe_square(o, r, w, have, f)
  local s = storage.f3d
  local ox = type(o) == "table" and M.chunk_in(o[1])
  local oy = type(o) == "table" and M.chunk_in(o[2])
  r = tonumber(r)
  if not (ox and oy and r and r == r and type(w) == "table") then
    return false
  end
  f = view_dir_in(f)
  r = math.max(0, math.min(M.MAX_RADIUS, math.floor(r)))
  local rows = {}
  for _, row in pairs(w) do
    local cy = type(row) == "table" and M.chunk_in(row[1])
    if cy and cy >= oy - r and cy <= oy + r then
      local runs = row_runs(row, ox - r, ox + r, rows[cy] or {})
      rows[cy] = #runs > 0 and runs or nil
    end
  end
  local old_rows, old_o, old_r = s.sub_rows, s.sub_o, s.sub_r
  local added = {}
  local dropped = false
  local function add(cx, cy)
    local k = key(cx, cy)
    if not s.subs[k] then
      s.subs[k] = { cx, cy }
      wake_far(s)
      added[#added + 1] = k
    end
  end
  if old_rows then
    -- Row by row, the chunks that went and the ones that came.
    for cy = old_o[2] - old_r, old_o[2] + old_r do
      each_minus(old_rows[cy], rows[cy], function(cx)
        local k = key(cx, cy)
        if s.subs[k] then
          drop_sub(s, k)
          dropped = dropped or s.queued[k]
        end
      end)
    end
    for cy = oy - r, oy + r do
      each_minus(rows[cy], old_rows[cy], function(cx) add(cx, cy) end)
    end
  else
    -- After a list subscription, or none: everything not in the square goes, then the rest comes.
    for k, c in pairs(s.subs) do
      if not in_runs(rows[c[2]], c[1]) then
        drop_sub(s, k)
        dropped = dropped or s.queued[k]
      end
    end
    for cy = oy - r, oy + r do
      local runs = rows[cy]
      if runs then
        for i = 1, #runs, 2 do
          for cx = runs[i], runs[i + 1] do
            add(cx, cy)
          end
        end
      end
    end
  end
  -- A new view direction orders the queue again, as a new middle does.
  local old_f = s.sub_f
  local turned = (old_f == nil) ~= (f == nil) or (f ~= nil and (old_f[1] ~= f[1] or old_f[2] ~= f[2]))
  local moved = not old_o or old_o[1] ~= ox or old_o[2] ~= oy or old_r ~= r or turned
  s.sub_rows, s.sub_o, s.sub_r, s.rank, s.sub_f = rows, { ox, oy }, r, nil, f
  local n = 0
  for cy = oy - r, oy + r do
    local runs = rows[cy]
    if runs then
      for i = 1, #runs, 2 do
        n = n + runs[i + 1] - runs[i] + 1
      end
    end
  end
  s.sub_n = n
  if dropped then
    local queue = {}
    for _, k in ipairs(qlist(s.queue)) do
      if s.subs[k] then
        queue[#queue + 1] = k
      else
        s.queued[k] = nil
      end
    end
    s.queue = queue
  end
  -- New chunks join the queue in the client's order; a new middle orders the whole queue again.
  if moved or #added > 64 then
    for _, k in ipairs(added) do
      if not s.queued[k] then
        s.queued[k] = true
        s.queue[#s.queue + 1] = k
      end
    end
    requeue(s)
  else
    for _, k in ipairs(added) do
      enqueue(k)
    end
  end
  if moved or #added > 0 or dropped or not s.order then
    s.order = nearest_order(s)
  end
  if moved then
    M.dec_in_range()
  end
  take_have(s, have)
  return true
end

-- Queue just these chunks again, ignoring any the client isn't subscribed to.
function M.resend(list)
  local s = storage.f3d
  local n = 0
  -- The client lists the chunks it knows it lacks something of; a lost `crp` it knows nothing of. So every chunk's remains
  -- are told again: the listed ones' now, the others' at their turn in the slow look (or as they come back).
  remains.unsure()
  for _, c in pairs(list) do
    local cx, cy = type(c) == "table" and M.chunk_in(c[1]), type(c) == "table" and M.chunk_in(c[2])
    if cx and cy and n < MAX_SUBSCRIPTIONS then
      local k = key(cx, cy)
      if s.subs[k] then
        remains.lost(k)
        enqueue(k)
      end
      n = n + 1
    end
  end
end

-- A chunk the client has is sent again whole (blasts.lua, once what changed it is over).
function M.resend_chunk(surface, cx, cy)
  local s = storage.f3d
  if not s.client or surface.index ~= s.surface_index then
    return
  end
  local k = key(cx, cy)
  if s.subs[k] then
    enqueue(k)
  end
end

-- Every subscribed chunk queued again, in order: put in and ordered once (enqueue's sorted insert
-- of each was quadratic, 0.1 s for a 101x101 square).
function M.resend_all()
  local s = storage.f3d
  for k in pairs(s.crp or {}) do
    remains.lost(k)
  end
  s.rq = nil
  s.queue, s.queued = {}, {}
  local in_order = not s.sub_o and s.order
  if in_order then
    -- A list subscription: its own order already.
    for _, k in ipairs(s.order) do
      if s.subs[k] and not s.queued[k] then
        s.queued[k] = true
        s.queue[#s.queue + 1] = k
      end
    end
  end
  local more = false
  for k in pairs(s.subs) do
    if not s.queued[k] then
      s.queued[k] = true
      s.queue[#s.queue + 1] = k
      more = true
    end
  end
  if more then
    requeue(s)
  end
end

function M.clear()
  local s = storage.f3d
  s.subs, s.queue, s.queued, s.dec_dirty, s.rank, s.have = {}, {}, {}, {}, {}, {}
  s.order, s.counted, s.sent = {}, {}, {}
  s.hull, s.hull_at = nil, nil
  s.sub_o, s.sub_r, s.sub_rows, s.sub_n, s.sub_f = nil, nil, nil, nil, nil
  s.refresh_cursor, s.snap, s.count_cursor, s.kept, s.rq = nil, nil, nil, nil, nil
  s.count_bo, s.count_iv, s.count_next, s.count_qstreak = nil, nil, nil, nil
  s.tv, s.tv_at, s.unc, s.unc_at = nil, nil, nil, nil
  s.dec_held, s.dec_sent, s.dec_queue, s.dec_queued, s.dec_next_tick = nil, nil, nil, nil, nil
  s.looks, s.look_far, s.look_near, s.look_turn, s.gone = nil, nil, nil, nil, nil
  remains.forget(s)
  alt_mode.contents_forget() -- the chests' Alt-mode icons are sent again with the new world
end

local function read_tiles(surface, x0, y0)
  -- Run-length encoded tile ids, row by row: [id, count, id, count, ...]
  local rle = {}
  local last, count = nil, 0
  for y = y0, y0 + CHUNK - 1 do
    for x = x0, x0 + CHUNK - 1 do
      local id = registry.tile_id(surface.get_tile(x, y).name)
      if id == last then
        count = count + 1
      else
        if last then
          rle[#rle + 1] = last
          rle[#rle + 1] = count
        end
        last, count = id, 1
      end
    end
  end
  rle[#rle + 1] = last
  rle[#rle + 1] = count
  return rle
end

-- One number for a chunk's tiles as read_tiles has them, and one for its decoratives, to tell later whether a script
-- changed them unseen (look_unseen). s.looks[k] = {t, d}: the client's.
local function tiles_sum(rle)
  local h = 7
  for i = 1, #rle do
    h = (h * 31 + rle[i]) % 2147483647
  end
  return h
end

local function decoratives_sum(flat, n)
  local h = 7
  for i = 1, n do
    h = (h * 31 + flat[i]) % 2147483647
  end
  return h
end

local function note_look(s, k, field, sum)
  s.looks = s.looks or {}
  local l = s.looks[k]
  if not l then
    l = {}
    s.looks[k] = l
  end
  l[field] = sum
end

-- The chunk's decoratives for a client that asked for them (`dc` in its hello), always sent (an
-- empty list clears the chunk): [decorative id, x, y, amount, ...], x and y the tile within the
-- chunk (0-31).
-- dec_distance (perf.lua): a client whose hello says how far it draws decoratives (`dd`, tiles) gets a chunk's
-- `dec` only while the chunk's middle is within dd + DEC_MARGIN of its square's middle (else of the focus); a
-- chunk left out is held (s.dec_held) and sent once the square's middle brings it inside (dec_in_range) or the
-- distance grows. At view distance 50, 94% of chunks lie past the 256-320 tiles the client draws them at, and
-- decoratives are a fifth to a third of a snapshot's work. s.dec_sent: the chunks whose decoratives the client
-- was sent (a `same` answer for one it hasn't sends them). Without dd every chunk's, as before.
local DEC_MARGIN = 64

local function dec_middle(s)
  local o = s.sub_o
  if o then
    return o[1] * CHUNK + 16, o[2] * CHUNK + 16
  end
  return s.focus.x, s.focus.y
end

local function dec_near(s, cx, cy)
  local dd = s.client and s.client.dd
  if not dd or not perf.on("dec_distance") then
    return true
  end
  local mx, my = dec_middle(s)
  local dx, dy = cx * CHUNK + 16 - mx, cy * CHUNK + 16 - my
  local reach = dd + DEC_MARGIN
  return dx * dx + dy * dy <= reach * reach
end

-- The chunk's decoratives as `dec` has them: [id, x, y, amount, ...] and how many numbers.
local function read_decoratives(surface, x0, y0)
  local ok, found = pcall(surface.find_decoratives_filtered, { area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } } })
  local flat, m = {}, 0
  for _, d in pairs(ok and found or {}) do
    local id = registry.decorative_id(d.decorative.name)
    local lx, ly = d.position.x - x0, d.position.y - y0
    if id > 0 and lx >= 0 and lx < CHUNK and ly >= 0 and ly < CHUNK then
      flat[m + 1], flat[m + 2], flat[m + 3], flat[m + 4] = id, lx, ly, d.amount
      m = m + 4
      if m >= MAX_DECORATIVES * 4 then
        break
      end
    end
  end
  return flat, m, found, ok
end

local function send_decoratives(surface, cx, cy)
  local s = storage.f3d
  if not (s.client and s.client.dc) or teams.unknown(surface, cx, cy) then
    return
  end
  local k = key(cx, cy)
  if not dec_near(s, cx, cy) then
    s.dec_held = s.dec_held or {}
    s.dec_held[k] = true
    if s.dec_sent then
      s.dec_sent[k] = nil
    end
    return
  end
  if s.dec_held then
    s.dec_held[k] = nil
  end
  if s.client.dd then
    s.dec_sent = s.dec_sent or {}
    s.dec_sent[k] = true
  end
  local x0, y0 = cx * CHUNK, cy * CHUNK
  local flat, m, found, ok = read_decoratives(surface, x0, y0)
  if perf.on("rev_extra_events") and ok and type(found) == "table" then
    local dn, dh = compute_dec_sig(found, x0, y0)
    local si = surface.index
    local prev = get_dec_sig(si, k)
    local cur_rv = M.rev(si, k)
    if prev and prev.rv == cur_rv and (prev.dn ~= dn or prev.dh ~= dh) then
      M.bump_chunk_rev(si, cx, cy, "dec_send")
      cur_rv = M.rev(si, k)
    end
    set_dec_sig(si, k, dn, dh, cur_rv)
  end
  if perf.on("blast_ground") then
    note_look(s, k, "d", decoratives_sum(flat, m))
  end
  local per = DECORATIVES_PER_MESSAGE * 4
  local parts = math.max(1, math.ceil(m / per))
  if perf.on("chunk_text") then
    -- (As text: the numbers are integers, which table.concat writes as JSON does.)
    for part = 1, parts do
      transport.send_reliable_text("dec", ',"cx":' .. cx .. ',"cy":' .. cy .. ',"part":' .. part .. ',"parts":' .. parts
        .. ',"l":[' .. concat(flat, ",", (part - 1) * per + 1, math.min(part * per, m)) .. "]")
    end
    return
  end
  for part = 1, parts do
    local slice = {}
    for i = (part - 1) * per + 1, math.min(part * per, m) do
      slice[#slice + 1] = flat[i]
    end
    transport.send_reliable({ t = "dec", cx = cx, cy = cy, part = part, parts = parts, l = slice })
  end
end

-- Tiles placed or mined, or something built, can remove decoratives (no event says which):
-- the chunk is sent again on the next DECORATIVE_INTERVAL.
-- The callers raised the chunk's change count already (tracker's `touched`, tiles_changed): raising
-- it here again counted every build and tile change twice.
function M.decoratives_changed(surface, position)
  local s = storage.f3d
  if not (s.client and s.client.dc) or surface.index ~= s.surface_index then
    return
  end
  local k = key(math.floor(position.x / CHUNK), math.floor(position.y / CHUNK))
  if s.subs[k] then
    local now = game.tick
    s.dec_dirty = s.dec_dirty or {}
    s.dec_dirty[k] = now
    if map034() then
      local due = now + DECORATIVE_DEBOUNCE
      if s.dec_next_tick == nil or due < s.dec_next_tick then
        s.dec_next_tick = due
      end
    end
  end
end

-- The same for every chunk a box (an entity's bounding_box) reaches.
function M.decoratives_changed_in(surface, box)
  local lt, rb = box.left_top, box.right_bottom
  for cy = math.floor(lt.y / CHUNK), math.floor(rb.y / CHUNK) do
    for cx = math.floor(lt.x / CHUNK), math.floor(rb.x / CHUNK) do
      M.decoratives_changed(surface, { x = cx * CHUNK, y = cy * CHUNK })
    end
  end
end

-- (dec_distance) The held chunks now within reach (the square's middle moved, the distance grew): sent with
-- the next decoratives' round. Looks at the chunks round the middle only, not every held one.
function M.dec_in_range()
  local s = storage.f3d
  local held = s.dec_held
  if not (held and next(held) and s.client) then
    return
  end
  if not s.client.dd or not perf.on("dec_distance") then
    -- (No distance any more, or the switch turned off: every chunk held comes.)
    s.dec_dirty = s.dec_dirty or {}
    local any_added = false
    for k in pairs(held) do
      if s.subs[k] then
        s.dec_dirty[k] = true
        any_added = true
      end
    end
    if any_added and map034() then
      s.dec_next_tick = game.tick
    end
    s.dec_held = {}
    return
  end
  local mx, my = dec_middle(s)
  local reach = s.client.dd + DEC_MARGIN
  local r = math.ceil(reach / CHUNK)
  local ox, oy = math.floor(mx / CHUNK), math.floor(my / CHUNK)
  for cy = oy - r, oy + r do
    for cx = ox - r, ox + r do
      local k = key(cx, cy)
      if held[k] and s.subs[k] and dec_near(s, cx, cy) then
        held[k] = nil
        s.dec_dirty = s.dec_dirty or {}
        s.dec_dirty[k] = true
        if map034() then
          s.dec_next_tick = game.tick
        end
      end
    end
  end
end

-- Queues a chunk's decoratives into a lower-priority list so chunk snapshots (tiles + buildings)
-- finish ahead of clutter when many chunks stream at once. Chunks outside dd+margin move straight
-- to s.dec_held without spending decorative budget.
local function queue_decoratives(s, k, cx, cy)
  if not (s.client and s.client.dc) then
    return
  end
  if not dec_near(s, cx, cy) then
    s.dec_held = s.dec_held or {}
    s.dec_held[k] = true
    if s.dec_sent then
      s.dec_sent[k] = nil
    end
    return
  end
  s.dec_queued = s.dec_queued or {}
  if s.dec_queued[k] then
    return
  end
  s.dec_queued[k] = true
  s.dec_queue = s.dec_queue or {}
  s.dec_queue[#s.dec_queue + 1] = { k, cx, cy }
end

local function send_dirty_decoratives(surface)
  local s = storage.f3d
  local dirty = s.dec_dirty
  if not dirty or not next(dirty) then
    s.dec_next_tick = nil
    return
  end
  local now = game.tick
  local o34 = map034()
  if o34 and s.dec_next_tick ~= nil and now < s.dec_next_tick then
    M.counts.dec_wait_skips = M.counts.dec_wait_skips + 1
    note_count("world_dec_wait_skip")
    return
  end
  local ready, waiting = {}, {}
  local has_ready = false
  local next_due = nil
  for k, v in pairs(dirty) do
    if type(v) ~= "number" or (now - v) >= DECORATIVE_DEBOUNCE then
      ready[k] = true
      has_ready = true
    else
      waiting[k] = v
      if o34 then
        local due = v + DECORATIVE_DEBOUNCE
        if not next_due or due < next_due then
          next_due = due
        end
      end
    end
  end
  s.dec_dirty = waiting
  if o34 then
    s.dec_next_tick = next_due
  end
  if not has_ready then
    return
  end
  if perf.on("prio_queue") then
    local keys, rank = {}, {}
    for k in pairs(ready) do
      keys[#keys + 1] = k
      rank[k] = rank_of(s, k)
    end
    table.sort(keys, function(a, b)
      if rank[a] ~= rank[b] then
        return rank[a] < rank[b]
      end
      return a < b
    end)
    for _, k in ipairs(keys) do
      local c = s.subs[k]
      if c and not s.queued[k] then
        queue_decoratives(s, k, c[1], c[2])
      end
    end
    return
  end
  for k in pairs(ready) do
    local c = s.subs[k]
    if c and not s.queued[k] then
      send_decoratives(surface, c[1], c[2])
    end
  end
end

-- A chunk's snapshot is a job in slices under the work budget (budget.lua), so a busy chunk (two
-- thousand entities on the owner's base) never makes one slow tick: whether it exists and how many
-- entities it has, its tiles, its entities in strips of rows (each about half a budget's worth),
-- then its decoratives, and only then the messages, in the order the client expects (`chunk`,
-- `ents`, `dec`). The job and the records made so far are kept in storage.f3d.snap; its prices come
-- from the game's counts, so it moves the same way on every peer. Something built, mined or changed
-- in the chunk meanwhile (tracker.lua tells M.touched) queues it again once it is sent, as a strip
-- already read wouldn't have it.
local WORLD_SHARE = 0.7
local REQUEUE_UNITS = 40  -- chunks a requeue job deals or reads out for a work unit
-- Priced from /f3d-profile trace on the owner's save: a record (quality, marks, wires) costs about
-- twice a chart's entity, a chunk's 1024 tiles about 100 units, its decoratives up to 100.
local RECORD_PRICE = 2
local TILES_PRICE = 100
local DECORATIVE_PRICE = 100

-- A platform loses foundation without any event: a tile an asteroid broke, and every tile that was only joined to
-- the hub through it. So the empty tiles of a platform's chunks are counted too (/f3d-perf plat_damage). s.hull:
-- "cx,cy" -> how many the client's copy of the chunk has.
local EMPTY_TILE = "empty-space"
local EMPTY_UNIT = 4096 -- what one of them adds to the chunk's `n`: more than the entities in any chunk

local function empty_tiles(surface, x0, y0)
  if not (surface.platform and perf.on("plat_damage") and prototypes.tile[EMPTY_TILE]) then
    return nil
  end
  budget.spend(1, "chunks")
  return surface.count_tiles_filtered({ area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } }, name = EMPTY_TILE })
end

-- The `n` of a chunk with `count` entities and `empty` empty tiles (nil off a platform).
local function chunk_n(count, empty)
  return count + EMPTY_UNIT * (empty or 0)
end

local function set_hull(s, k, empty)
  if empty or s.hull then
    s.hull = s.hull or {}
    s.hull[k] = empty
  end
end

local function strips_for(count)
  local per = budget.slice(50)
  local strips = 1
  while strips < 8 and count * RECORD_PRICE > per * strips do
    strips = strips * 2
  end
  return strips
end

local function snap_price(job)
  if job.step < 0 then
    return 2
  elseif job.step == 0 then
    return TILES_PRICE
  elseif job.step <= job.strips then
    return 2 + RECORD_PRICE * math.ceil(job.count / job.strips)
  end
  return math.max(10, math.min(60, math.floor((job.count or #job.records) / 8)))
end

-- A snapshot's frames for a wire version 3 client (docs/PROTOCOL.md, "Binary frames"): `chunk` (kind 19) with
-- its tiles' runs as a block, then each `ents` part (kind 20): the records' five numbers as one block, the
-- indexes of those with extras as another, and their extras as JSON text after them (transport.json_object,
-- as chunk_text writes them). Made whole before any is sent; throws when string.pack refuses a number.
local function snapshot_frames(job, parts, per)
  local records = job.records
  local out = { string.pack("<i4i4I4I4I4I4", job.cx, job.cy, parts, job.si, job.rev, job.n) }
  transport.pack_block(out, job.tiles)
  local frames = { concat(out) }
  local head = string.pack("<i4i4", job.cx, job.cy)
  for part = 1, parts do
    local flat, xi, extras = {}, {}, {}
    local first = (part - 1) * per + 1
    local n = 0
    for i = first, math.min(part * per, #records) do
      local rec = records[i]
      flat[n + 1], flat[n + 2], flat[n + 3], flat[n + 4], flat[n + 5] = rec[1], rec[2], rec[3], rec[4], rec[5]
      n = n + 5
      local x = rec[6]
      if x then
        xi[#xi + 1] = i - first
        extras[#extras + 1] = transport.json_object(x)
      end
    end
    local tail = #extras > 0 and "[" .. concat(extras, ",") .. "]" or ""
    out = { head, string.pack("<I4I4", part, parts) }
    transport.pack_block(out, flat)
    transport.pack_block(out, xi)
    out[#out + 1] = string.pack("<I4", #tail)
    out[#out + 1] = tail
    frames[part + 1] = concat(out)
  end
  return frames
end

local function send_snapshot(job)
  local records = job.records
  local ckey = job.cx .. "," .. job.cy
  if job.bin then
    if transport.binary(3) then
      local parts = math.max(1, math.ceil(#records / BIN_ENTITIES_PER_MESSAGE))
      local ok, frames = pcall(snapshot_frames, job, parts, BIN_ENTITIES_PER_MESSAGE)
      if ok then
        transport.send_reliable_frame(transport.KIND_CHUNK, "chunk", frames[1], 3, ckey, job.si)
        for part = 1, parts do
          transport.send_reliable_frame(transport.KIND_ENTS, "ents", frames[part + 1], 3, ckey, job.si)
        end
        return
      end
    end
    -- (string.pack refused a number, or the client reads no binary now: the same as text, below.)
    job.bin = nil
    if job.text then
      job.tiles = concat(job.tiles, ",")
      for i = 1, #records do
        records[i] = M.record_text(records[i])
      end
    end
  end
  local parts = math.max(1, math.ceil(#records / ENTITIES_PER_MESSAGE))
  if job.text then
    -- (chunk_text: the tiles and records are text already, made in the job's slices.)
    local at = ',"cx":' .. job.cx .. ',"cy":' .. job.cy
    transport.send_reliable_text("chunk", at .. ',"tiles":[' .. job.tiles .. '],"parts":' .. parts .. ',"rs":' .. job.si
      .. (job.quiet and "" or ',"rv":' .. job.rev .. ',"n":' .. job.n), ckey)
    for part = 1, parts do
      transport.send_reliable_text("ents", at .. ',"part":' .. part .. ',"parts":' .. parts .. ',"e":['
        .. concat(records, ",", (part - 1) * ENTITIES_PER_MESSAGE + 1, math.min(part * ENTITIES_PER_MESSAGE, #records)) .. "]", ckey)
    end
    return
  end
  transport.send_reliable({ t = "chunk", cx = job.cx, cy = job.cy, tiles = job.tiles, parts = parts,
    rs = job.si, rv = not job.quiet and job.rev or nil, n = not job.quiet and job.n or nil }, ckey)
  for part = 1, parts do
    local slice = {}
    for i = (part - 1) * ENTITIES_PER_MESSAGE + 1, math.min(part * ENTITIES_PER_MESSAGE, #records) do
      slice[#slice + 1] = records[i]
    end
    transport.send_reliable({ t = "ents", cx = job.cx, cy = job.cy, part = part, parts = parts, e = slice }, ckey)
  end
end

-- What count_check last counted in each chunk (key -> entities), from the snapshot on.
local function counted(s)
  s.counted = s.counted or {}
  return s.counted
end

-- Whether a chunk's snapshot leaves an entity out (map_teams.lua): another team's ghost, and in a chunk out of sight
-- all that is another team's, and remnants, which would tell of a building destroyed there.
local function left_out(job, e)
  local t, out = e.type, nil
  if t == "corpse" then
    out = job.team == DARK
  elseif t == corpses.TYPE then
    out = job.team == DARK and corpses.of_other(e)
  else
    out = teams.other(e) and (job.team == DARK or t == "entity-ghost" or t == "tile-ghost")
  end
  job.held = job.held or (out and job.team == DARK) or nil
  return out
end

-- Other teams' buildings in a chunk out of sight, as the force last saw them: records without a unit number.
local function add_remembered(surface, job)
  local entry = teams.memory(surface, job.cx, job.cy)
  if not entry then
    return
  end
  local records, text = job.records, job.text and not job.bin
  teams.each(entry, job.cx, job.cy, function(name, _, x, y, direction, shape)
    if math.floor(x / CHUNK) == job.cx and math.floor(y / CHUNK) == job.cy then
      local rec = { 0, registry.entity_id(name), M.fixed(x), M.fixed(y), direction, shape }
      records[#records + 1] = text and M.record_text(rec) or rec
    end
  end)
  job.held = true
end

-- The tiles at whole positions as they are now, as `tiles`: flat [x, y, tile id, ...], split so a big landfill job doesn't
-- make one huge packet, and a list to a chunk: sent with its chunk named, it waits for a snapshot of that chunk still in the
-- outbox, which holds the tiles as they were.
local function tell_tiles(surface, positions)
  local lists, order = {}, {}
  for _, p in ipairs(positions) do
    local tile = surface.get_tile(p.x, p.y)
    if tile.valid then
      local cx, cy = math.floor(p.x / CHUNK), math.floor(p.y / CHUNK)
      local k = key(cx, cy)
      local at = lists[k]
      if not at or #at.l >= 1500 then
        at = { cx = cx, cy = cy, l = {} }
        lists[k] = at
        order[#order + 1] = at
      end
      local list = at.l
      local n = #list
      list[n + 1], list[n + 2], list[n + 3] = p.x, p.y, registry.tile_id(tile.name)
    end
  end
  for _, at in ipairs(order) do
    transport.send_reliable_priority({ t = "tiles", l = at.l }, at.cx, at.cy)
  end
end

-- A chunk with nothing to show yet: not generated, or not explored.
local function send_none(job)
  local cx, cy = job.cx, job.cy
  if job.text then
    transport.send_reliable_text("chunk", ',"cx":' .. cx .. ',"cy":' .. cy .. ',"none":true', cx .. "," .. cy)
  else
    transport.send_reliable({ t = "chunk", cx = cx, cy = cy, none = true }, cx .. "," .. cy)
  end
end

-- Has a chunk generated: on a platform one beside its foundation or near a character (further out is only empty space).
local function ask_ground(surface, cx, cy)
  local wanted = not (perf.on("chart_gate") and surface.platform) or teams.stands_by(surface.index, cx, cy)
  for y = cy - 1, wanted and cy - 2 or cy + 1 do
    for x = cx - 1, cx + 1 do
      wanted = wanted or surface.is_chunk_generated({ x, y }) and surface.count_tiles_filtered({
        area = { { x * CHUNK, y * CHUNK }, { (x + 1) * CHUNK, (y + 1) * CHUNK } }, name = EMPTY_TILE }) < CHUNK * CHUNK
    end
  end
  if wanted then
    surface.request_to_generate_chunks({ cx * CHUNK + 16, cy * CHUNK + 16 }, 0)
  end
end

-- Foundation was laid (or lost) on a platform: the chunks asked for beside it that aren't there yet.
local function ground_beside(surface, positions)
  local s, seen = storage.f3d, {}
  for _, p in pairs(positions) do
    local cx, cy = math.floor(p.x / CHUNK), math.floor(p.y / CHUNK)
    if not seen[key(cx, cy)] then
      seen[key(cx, cy)] = true
      for y = cy - 1, cy + 1 do
        for x = cx - 1, cx + 1 do
          if s.subs[key(x, y)] and not surface.is_chunk_generated({ x, y }) then
            ask_ground(surface, x, y)
          end
        end
      end
    end
  end
end

-- Called with the key of a chunk that is explored, whether the client has it or not, each time that is looked at.
M.ground_listeners = {}

local function ground_seen(k)
  for _, f in ipairs(M.ground_listeners) do
    f(k)
  end
end

-- A chunk that waited in s.unc is explored now.
local function learnt(s, k)
  s.unc[k] = nil
  s.planets_empty, s.gi_dirty = nil, true -- (planets.lua, ground_items.lua: looked at again with it)
  s.ground_new = game.tick
  for _, f in ipairs(M.sight_listeners) do
    f(k, true)
  end
end

-- One slice of the job in s.snap; clears it when the chunk is sent.
local function snapshot_step(surface, s)
  local job = s.snap
  local cx, cy = job.cx, job.cy
  local x0, y0 = cx * CHUNK, cy * CHUNK
  local team = teams.on() and (teams.sees(surface, cx, cy) and SEEN or DARK) or nil
  if job.step >= 0 and team ~= job.team then
    job.step = -1 -- it came into sight or went out of it part way: read again
  end
  if job.step < 0 then
    local ckey = cx .. "," .. cy
    if teams.unknown(surface, cx, cy) then
      -- (Sent once it is explored: ground_known.)
      send_none(job)
      s.unc = s.unc or {}
      s.unc[job.k] = true
      for _, of in ipairs({ "have", "sent", "tv", "counted", "hull" }) do
        if s[of] then
          s[of][job.k] = nil
        end
      end
      s.snap = nil
      return
    end
    if s.unc and s.unc[job.k] then
      learnt(s, job.k)
    end
    ground_seen(job.k)
    if not surface.is_chunk_generated({ cx, cy }) then
      send_none(job)
      local was = s.sent and s.sent[job.k]
      if was and was.si == surface.index then
        -- (The client had it, so it was deleted, and the refresh came by before the slow look did.)
        s.sent[job.k] = nil
        s.gone = s.gone or {}
        s.gone[job.k] = true
      end
      if not (s.gone and s.gone[job.k]) then
        ask_ground(surface, cx, cy)
      end
      s.snap = nil
      return
    end
    job.count = surface.count_entities_filtered({
      area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } }, type = registry.excluded_types(), invert = true,
    })
    note_count("world_snap_count")
    teams.saw(surface, cx, cy)
    -- (Before the tiles are read: one lost in between makes the count differ, and the chunk is sent again.)
    job.empty = empty_tiles(surface, x0, y0)
    job.n = chunk_n(job.count, job.empty)
    job.si = surface.index
    job.rev = M.rev(surface.index, job.k)
    job.team, job.held, job.quiet = team, nil, nil
    if team then
      -- (map_teams.lua) The counts tell of every change in the chunk: none where some are not the client's to know.
      teams.chunk(surface, cx, cy)
      job.quiet = team == DARK or teams.ghosts(surface, cx, cy) or nil
      job.bin = not job.quiet and job.bin or nil
    end
    if team ~= DARK and s.tv then
      s.tv[job.k] = nil
    end
    -- The client still has this chunk as it is now: nothing to read or send.
    local h = s.have and s.have[job.k]
    if h then
      s.have[job.k] = nil
      if not job.quiet and h.si == job.si and h.rv == job.rev and h.n == job.n then
        local dec_same = true
        if perf.on("rev_extra_events") and s.client and s.client.dc and h.dn ~= nil then
          local ok_d, found_d = pcall(surface.find_decoratives_filtered,
            { area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } } })
          if ok_d and type(found_d) == "table" then
            budget.spend(math.max(1, math.ceil(#found_d / 32)), "chunks")
            local dn, dh = compute_dec_sig(found_d, x0, y0)
            if dn ~= h.dn or dh ~= h.dh then
              dec_same = false
              local was_touched = job.touched
              M.bump_chunk_rev(job.si, cx, cy, "dec_drift")
              job.touched = was_touched
              job.rev = M.rev(job.si, job.k)
            end
          end
        end
        if dec_same then
          counted(s)[job.k] = job.count
          set_hull(s, job.k, job.empty)
          s.sent = s.sent or {}
          s.sent[job.k] = { si = job.si, rv = job.rev, n = job.n }
          if job.text then
            transport.send_reliable_text("chunk", ',"cx":' .. cx .. ',"cy":' .. cy .. ',"rs":' .. job.si .. ',"same":' .. job.rev, ckey)
          else
            transport.send_reliable({ t = "chunk", cx = cx, cy = cy, rs = job.si, same = job.rev }, ckey)
          end
          -- (dec_distance: the client's copy may have been made while the chunk was too far for its decoratives.)
          if s.client and s.client.dd and s.client.dc and not (s.dec_sent and s.dec_sent[job.k]) then
            queue_decoratives(s, job.k, cx, cy)
          end
          remains.ask(job.k)
          tree_looks.ask(s, job.k)
          s.snap = nil
          return
        end
      end
    end
    job.strips = strips_for(job.count)
    job.records, job.trees = {}, nil
    job.step = 0
    return
  end
  if job.step == 0 then
    if not surface.is_chunk_generated({ cx, cy }) then
      job.step = -1 -- (deleted since the first slice: reading its tiles would fail)
      s.gone = s.gone or {}
      s.gone[job.k] = true
      return
    end
    job.tiles = read_tiles(surface, x0, y0)
    job.late = nil -- (begun again: what changed before is in these)
    if perf.on("blast_ground") then
      note_look(s, job.k, "t", tiles_sum(job.tiles))
    end
    if job.text and not job.bin then
      job.tiles = concat(job.tiles, ",")
    end
    job.step = 1
    return
  end
  if job.step <= job.strips then
    local h = CHUNK / job.strips
    local ya = y0 + (job.step - 1) * h
    local yb = ya + h
    local area = { { x0, ya }, { x0 + CHUNK, yb } }
    local found = surface.find_entities_filtered({ area = area, type = registry.excluded_types(), invert = true })
    -- Remnants are corpses, which the type filter leaves out.
    local names = registry.remnant_names()
    if #names > 0 then
      for _, e in pairs(surface.find_entities_filtered({ area = area, type = "corpse", name = names })) do
        found[#found + 1] = e
      end
    end
    -- So are characters' corpses (corpses.lua; f3d-character-corpses off: not sent).
    for _, e in pairs(corpses.in_area(surface, area)) do
      found[#found + 1] = e
    end
    -- An entity overlapping several chunks (or strips) belongs to the one containing its centre.
    local records, text = job.records, job.text and not job.bin
    local unseen = nests.near(job.si, cx, cy) -- (nests.lua: sent like something just built once the force sees them)
    for _, e in pairs(found) do
      local p = e.position
      if p.x >= x0 and p.x < x0 + CHUNK and p.y >= ya and p.y < yb and not (team and left_out(job, e))
          and not (unseen and unseen[e.unit_number]) then
        local rec = M.record(e)
        tree_looks.note(job, rec)
        records[#records + 1] = text and M.record_text(rec) or rec
      end
    end
    job.step = job.step + 1
    return
  end
  s.snap = nil
  if team == DARK then
    add_remembered(surface, job)
    if job.held then
      s.tv = s.tv or {}
      s.tv[job.k] = true
    end
  end
  tree_looks.sending(s, job, M.rev, M.bump_chunk)
  send_snapshot(job)
  if job.late then
    -- (Row by row, the same on every peer; each once, as it is now.)
    local late = {}
    for i = 0, CHUNK * CHUNK - 1 do
      if job.late[i] then
        late[#late + 1] = { x = x0 + i % CHUNK, y = y0 + math.floor(i / CHUNK) }
      end
    end
    tell_tiles(surface, late)
  end
  counted(s)[job.k] = not job.touched and job.count or nil
  set_hull(s, job.k, job.empty)
  s.sent = s.sent or {}
  s.sent[job.k] = not (job.touched or job.quiet) and { si = job.si, rv = job.rev, n = job.n } or nil
  queue_decoratives(s, job.k, cx, cy)
  remains.ask(job.k)
  if job.touched then
    enqueue(job.k)
  end
end

-- Something was built, mined or changed at the entity: if its chunk is being read, it is read again.
function M.touched(entity, force_shared, unsynced)
  if entity and entity.valid then
    M.bump(entity.surface.index, entity.position, entity, nil, force_shared, unsynced)
  end
  local s = storage.f3d
  local job = s and s.snap
  if job and entity and entity.valid and entity.surface.index == s.surface_index then
    local p = entity.position
    if math.floor(p.x / CHUNK) == job.cx and math.floor(p.y / CHUNK) == job.cy and not M.hidden(entity) then
      job.touched = true
    end
  end
end

-- The next chunk queued, taken off the queue (nil when it is empty).
function M.take_next()
  local s = storage.f3d
  local k = qpop(s, "queue")
  if k ~= nil then
    s.queued[k] = nil
  end
  return k
end

-- Chunks queued (/f3d-status).
function M.queued_count()
  local s = storage.f3d
  return (s.queue and qlen(s.queue) or 0) + rq_waiting(s)
end

-- Chunks waiting to be sent (the one being read counts).
function M.queue_length()
  local s = storage.f3d
  return (s.queue and qlen(s.queue) or 0) + rq_waiting(s) + (s.snap and 1 or 0) + (s.kept and qlen(s.kept) or 0)
    + (s.dec_queue and qlen(s.dec_queue) or 0)
end
budget.register_queue("chunks", M.queue_length)

-- Called for every client with the surface index and a platform's chunk that changed unseen (map.lua and lod.lua keep
-- pictures of it, and each client may have one half made).
M.hull_listeners = {}

-- Runs fn(...) for every client; session.lua puts its own in (it requires this module).
M.everyone = function(fn, ...)
  fn(...)
end

-- A chunk changed with no event, found by one client's look. For each client (M.everyone), wherever it looks: its counts
-- of the chunk and the far view go up, and the chunk goes again to one that has it with another number of entities or
-- empty tiles (either nil: not counted). Its own look would not find it any more: bump forgets its count.
local function changed_unseen(surface, k, cx, cy, count, empty)
  local s = storage.f3d
  local stale = false
  if s.client and s.surface_index == surface.index and s.subs[k] then
    local n, hull = s.counted and s.counted[k], s.hull and s.hull[k]
    stale = (count and n and n ~= count) or (empty and hull and hull ~= empty)
  end
  M.bump(surface.index, { x = cx * CHUNK + 16, y = cy * CHUNK + 16 })
  if surface.platform then
    for _, f in ipairs(M.hull_listeners) do
      f(surface.index, cx, cy)
    end
  end
  if stale and not (s.snap and s.snap.k == k) and teams.sees(surface, cx, cy) then
    enqueue(k)
  end
end

local function next_refresh(surface)
  local s = storage.f3d
  if s.refresh_cursor and not s.subs[s.refresh_cursor] then
    s.refresh_cursor = nil
  end
  s.refresh_cursor = next(s.subs, s.refresh_cursor) or next(s.subs, nil)
  local k = s.refresh_cursor
  if not k or s.queued[k] or (s.snap and s.snap.k == k) or (s.unc and s.unc[k]) then
    return
  end
  -- (A chunk without counts, one out of sight with another team about, has no `sent`: always sent on its turn.)
  if not teams.sees(surface, s.subs[k][1], s.subs[k][2]) then
    enqueue(k)
    return
  end
  local sent = s.sent and s.sent[k]
  if sent and surface and sent.si == surface.index and M.rev(surface.index, k) == sent.rv then
    local c = s.subs[k]
    local x0, y0 = c[1] * CHUNK, c[2] * CHUNK
    local count = surface.count_entities_filtered({
      area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } }, type = registry.excluded_types(), invert = true,
    })
    note_count("world_refresh_count")
    budget.spend(2, "chunks")
    local empty = empty_tiles(surface, x0, y0)
    if chunk_n(count, empty) == sent.n then
      counted(s)[k] = count
      return
    end
    M.everyone(changed_unseen, surface, k, c[1], c[2], count, empty)
  end
  enqueue(k)
end

-- (blast_ground) Tiles, plants and remains changed with no event, count or blast to tell of it (a script's set_tiles or
-- destroy_decoratives, a corpse whose time was up): between two turns of next_refresh one of the NEAR_LOOKS chunks
-- nearest the client and one of all have what they hold compared with what the client was sent, tiles and plants on ticks of
-- their own. A chunk changed since it was sent (its count) is next_refresh's.
local NEAR_LOOKS = 25

-- What the ground's change means for the far cells of the chunks beside it: { tiles, chunks }, given by lod.lua.
M.shores = nil

local function look_unseen(surface, s, field, near)
  local k
  if near then
    local n = math.min(#(s.order or {}), NEAR_LOOKS)
    if n == 0 then
      return
    end
    if field == "t" then
      s.look_near = (s.look_near or 0) % n + 1
    end
    k = s.order[math.min(s.look_near or 1, n)]
  else
    if field == "t" then
      if s.look_far and not s.subs[s.look_far] then
        s.look_far = nil
      end
      s.look_far = next(s.subs, s.look_far) or next(s.subs)
    end
    k = s.look_far
  end
  local c = k and s.subs[k]
  if c and field == "d" and not (s.unc and s.unc[k]) then
    remains.ask(k) -- (whatever the switch: remains go without any event)
  end
  if not perf.on("blast_ground") then
    return
  end
  local sent = s.sent and s.sent[k]
  local looks = s.looks and s.looks[k]
  if not (c and sent) or s.queued[k] or (s.snap and s.snap.k == k) or sent.si ~= surface.index
      or M.rev(surface.index, k) ~= sent.rv or not teams.sees(surface, c[1], c[2]) then
    return
  end
  if not surface.is_chunk_generated({ c[1], c[2] }) then
    -- Deleted since it was sent: its tiles can't be read. The client is told there is none, and it isn't asked for anew
    -- (s.gone, until Factorio makes it again): a mod that trims its surface would get it back at once.
    s.gone = s.gone or {}
    s.gone[k] = true
    enqueue(k)
    return
  end
  local hull = s.hull and s.hull[k]
  if near and field == "t" and hull and hull < CHUNK * CHUNK and surface.platform and perf.on("plat_damage") then
    return -- (a deck: hull_check counts what it lost or got, for a hundredth of the price; one tile for another shows in the
    -- far round alone)
  end
  local price = field == "t" and TILES_PRICE or DECORATIVE_PRICE
  if not budget.can(price, "looks", 0.5) then
    return -- (its turn comes round again)
  end
  local x0, y0 = c[1] * CHUNK, c[2] * CHUNK
  if field == "t" then
    budget.spend(price, "looks")
    local sum = tiles_sum(read_tiles(surface, x0, y0))
    if not (looks and looks.t) then
      note_look(s, k, "t", sum) -- (answered `same`: from here on)
    elseif looks.t ~= sum then
      M.bump(surface.index, { x = x0 + 16, y = y0 + 16 }, nil, true, "look_unseen")
      M.shores.chunks(surface, { { c[1], c[2] } })
      enqueue(k)
    end
    return
  end
  if s.client.dc and s.dec_dirty and s.dec_dirty[k] == nil and not (s.dec_queued and s.dec_queued[k])
      and dec_near(s, c[1], c[2]) then
    budget.spend(price, "looks")
    local flat, m = read_decoratives(surface, x0, y0)
    local sum = decoratives_sum(flat, m)
    if not (looks and looks.d) then
      note_look(s, k, "d", sum) -- (answered `same`, as above)
    elseif sum ~= looks.d then
      M.bump(surface.index, { x = x0 + 16, y = y0 + 16 }, nil, true, "look_unseen")
      queue_decoratives(s, k, c[1], c[2])
    end
  end
end

-- Entities made or removed by a script without an event (`destroy()` without raise_destroy,
-- `create_entity` without raise_built) reach no tracker handler, so the client went on drawing
-- them, or never drew them, until the chunk's turn in next_refresh: one chunk every 5 s, most of an
-- hour for a whole view (trees cleared by a script stayed drawn, filming the B-roll). The chunks
-- nearest the client are counted in turn instead, one every count_interval ticks (11x11 chunks in
-- 8 s), against the count its snapshot had; an event in a chunk (bump) starts its count again from
-- the next look, since the client was told of it. A count that changed unseen sends the chunk again.
M.count_interval = 4  -- ticks between two counts (0: none; tools/mod_tests set it, a constant otherwise)
local COUNT_MAX_INTERVAL = 32
local COUNT_PER_CHUNK_LIMIT = 8

local function count_wait_for(base, streak)
  if streak <= 2 then
    return base
  elseif streak <= 4 then
    return math.min(COUNT_MAX_INTERVAL, base * 2)
  elseif streak == 5 then
    return math.min(COUNT_MAX_INTERVAL, base * 4)
  end
  return COUNT_MAX_INTERVAL
end

local function count_check(surface, s)
  local order = s.order
  if not order or #order == 0 then
    return
  end
  local n = math.min(#order, COUNT_NEAR)
  local i = (s.count_cursor or 0) % n + 1
  s.count_cursor = i
  local k = order[i]
  local c = s.subs[k]
  if not c or s.queued[k] or (s.snap and s.snap.k == k) or (s.unc and s.unc[k]) then
    return
  end
  if not teams.sees(surface, c[1], c[2]) then
    return -- (sent again when it comes into sight; a count would tell of another team's changes)
  end
  local bo_on = perf.on("count_backoff")
  local tick = game.tick
  if bo_on and n <= COUNT_PER_CHUNK_LIMIT then
    local bo = s.count_bo and s.count_bo[k]
    if bo and tick < bo.n then
      return
    end
  end
  local x0, y0 = c[1] * CHUNK, c[2] * CHUNK
  local tp = profile.active and profile.accum_start("world.count_check") or nil
  local count = surface.count_entities_filtered({
    area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } }, type = registry.excluded_types(), invert = true,
  })
  M.counts.count_checks = M.counts.count_checks + 1
  note_count("world_count_check")
  budget.spend(2, "chunks")
  local seen = counted(s)
  local before = seen[k]
  if before == nil then
    seen[k] = count
  elseif before ~= count then
    M.everyone(changed_unseen, surface, k, c[1], c[2], count) -- the clients' kept copies are out of date too
    enqueue(k)
  elseif bo_on then
    if n <= COUNT_PER_CHUNK_LIMIT then
      s.count_bo = s.count_bo or {}
      local prev = s.count_bo[k]
      local streak = (prev and prev.s or 0) + 1
      local wait = count_wait_for(M.count_interval, streak)
      s.count_bo[k] = { s = streak, n = tick + wait }
    else
      local streak = (s.count_qstreak or 0) + 1
      local wait = count_wait_for(M.count_interval, streak)
      s.count_qstreak = streak
      s.count_iv = wait
      s.count_next = tick + wait
    end
  end
  if tp then
    profile.accum_stop("world.count_check", tp)
  end
end

-- Foundation a platform lost (or got) unseen: one chunk with any foundation each time count_check may run, with no
-- longer waits on a quiet deck (a hole has to show within seconds, and a platform has few chunks). The chunk is
-- sent again.
local HULL_LOOKS = 16 -- chunks looked at to find one

local function hull_check(surface, s)
  local hull = s.hull
  if not hull or not surface.platform then
    return
  end
  for _ = 1, HULL_LOOKS do
    if s.hull_at ~= nil and hull[s.hull_at] == nil then
      s.hull_at = nil
    end
    local k = next(hull, s.hull_at) or next(hull)
    s.hull_at = k
    if k == nil then
      return
    end
    local c = s.subs[k]
    if c and hull[k] < CHUNK * CHUNK and not s.queued[k] and not (s.snap and s.snap.k == k)
        and teams.sees(surface, c[1], c[2]) then
      local x0, y0 = c[1] * CHUNK, c[2] * CHUNK
      local empty = empty_tiles(surface, x0, y0)
      note_count("world_hull_count")
      if empty and empty ~= hull[k] then
        M.everyone(changed_unseen, surface, k, c[1], c[2], nil, empty)
      end
      return
    end
  end
end

-- The chunks the client dropped, told as kept (see MAX_KEPT): KEPT_PER_TICK counted a tick, under the
-- chunks' share of the work budget, in one `kept` message.
local function kept_step(surface, s)
  local q = s.kept
  if not q or qlen(q) == 0 then
    return
  end
  local tp = profile.active and profile.accum_start("world.kept_chunks") or nil
  local out = {}
  local seen = counted(s)
  local taken = 0
  while taken < KEPT_PER_TICK and qlen(s.kept) > 0 do
    if not budget.can(2, "chunks", WORLD_SHARE) then
      break
    end
    local e = qpop(s, "kept")
    taken = taken + 1
    local k = e[1]
    -- Asked for again meanwhile (its snapshot or `same` tells it), another surface, or changed since.
    if not s.subs[k] and e[4] == surface.index and M.rev(surface.index, k) == e[5]
        and teams.sees(surface, e[2], e[3]) then
      local x0, y0 = e[2] * CHUNK, e[3] * CHUNK
      local n = surface.count_entities_filtered({
        area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } }, type = registry.excluded_types(), invert = true,
      })
      note_count("world_kept_count")
      budget.spend(2, "chunks")
      -- Counted since its last event, and not as many now: something changed unseen, not told.
      local before = seen[k]
      local empty = empty_tiles(surface, x0, y0)
      if (before == nil or before == n) and empty == e[6] then
        local dec_ok = true
        if perf.on("rev_extra_events") and s.client and s.client.dc then
          local dsig = get_dec_sig(surface.index, k)
          if dsig ~= nil then
            local ok_d, found_d = pcall(surface.find_decoratives_filtered,
              { area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } } })
            if ok_d and type(found_d) == "table" then
              budget.spend(math.max(1, math.ceil(#found_d / 32)), "chunks")
              local dn, dh = compute_dec_sig(found_d, x0, y0)
              if dn ~= dsig.dn or dh ~= dsig.dh then
                dec_ok = false
                M.bump_chunk_rev(surface.index, e[2], e[3], "dec_kept")
              elseif (dsig.rv or 0) < e[5] then
                set_dec_sig(surface.index, k, dsig.dn, dsig.dh, e[5])
              end
            end
          end
        end
        if dec_ok then
          out[#out + 1] = e[2]
          out[#out + 1] = e[3]
          out[#out + 1] = e[5]
          out[#out + 1] = chunk_n(n, empty)
        end
      end
    end
  end
  if #out > 0 then
    transport.send_reliable({ t = "kept", rs = surface.index, l = out })
  end
  if tp then
    profile.accum_stop("world.kept_chunks", tp)
  end
end

-- Called with the key of a chunk that came into sight and is sent again (belt_items.lua: its far icons too), and true
-- when it was explored just now (learnt).
M.sight_listeners = {}

-- Chunks that came into sight and lack something at the client (s.tv) are sent again: all looked at once in
-- TEAM_ROUND ticks, at most TEAM_CHECKS a tick.
local TEAM_CHECKS, TEAM_ROUND = 8, 15

-- The client's force is another one now, or forces were merged: other things are hidden from it, and other places in
-- sight. Every chunk it has is sent again, and its far view asks again for every region.
local function teams_changed(s)
  for k in pairs(s.subs or {}) do
    enqueue(k)
  end
  for _, rt in pairs(s.lod_revs or {}) do
    for rk, rev in pairs(rt) do
      rt[rk] = next_rev(rev)
    end
  end
end

-- A chunk whose copy at the client lacks something is in sight now.
local function in_sight(k)
  enqueue(k) -- (its snapshot takes it off the list)
  for _, f in ipairs(M.sight_listeners) do
    f(k)
  end
end

-- Whether a character went into another chunk since this was last asked (s.tv_near: where they were; in the save, as
-- what follows from it is).
local function walked(s)
  local near, n = teams.stands()
  local was = s.tv_near
  local same = was ~= nil and #was == n
  for i = 1, same and n or 0 do
    same = same and was[i] == near[i]
  end
  if not same then
    s.tv_near = {}
    for i = 1, n do
      s.tv_near[i] = near[i]
    end
  end
  return not same
end

-- The chunks asked for that the client's force has not explored (s.unc; map_teams.lua `unknown`), sent as soon as it has:
-- what Factorio charts and what the bridge's character explores at once (map.lua), what a character comes near in the
-- same tick, the rest (a radar or roboport of a server without players) in turn, GROUND_CHECKS a tick.
local GROUND_CHECKS = 4

function M.ground_known(si, cx, cy)
  local s = storage.f3d
  teams.look_again(si, cx, cy)
  if si ~= s.surface_index then
    return
  end
  local surface = game.get_surface(si)
  if not (surface and surface.valid) or teams.unknown(surface, cx, cy) then
    return
  end
  local k = key(cx, cy)
  ground_seen(k)
  if not (s.unc and s.unc[k]) then
    return
  end
  learnt(s, k)
  if s.subs[k] then
    enqueue(k)
  end
end

local function ground_step(surface, s, moved)
  local unc = s.unc
  if not unc or next(unc) == nil then
    return
  end
  local si, near_by = surface.index, teams.NEAR
  if moved then
    local near, n = teams.stands()
    for i = 1, n, 4 do
      if near[i + 1] == si then
        for cy = near[i + 3] - near_by, near[i + 3] + near_by do
          for cx = near[i + 2] - near_by, near[i + 2] + near_by do
            if unc[key(cx, cy)] then
              M.ground_known(si, cx, cy)
            end
          end
        end
      end
    end
  end
  if s.unc_at ~= nil and unc[s.unc_at] == nil then
    s.unc_at = nil
  end
  for _ = 1, GROUND_CHECKS do
    local k = next(unc, s.unc_at) or next(unc)
    if k == nil then
      break
    end
    local c = s.subs[k]
    s.unc_at = nil -- (only one still in the list can be gone on from)
    if not c then
      unc[k] = nil
    elseif teams.unknown(surface, c[1], c[2]) then
      s.unc_at = k
    else
      M.ground_known(si, c[1], c[2])
    end
  end
end

-- (s.tv_who: the client's force as this last saw it, nil with one team.)
local function teams_step(surface, s)
  local who = teams.who() or nil
  if s.tv_who ~= who then
    if s.tv_who ~= nil then
      teams_changed(s)
    end
    s.tv_who = who
  end
  local tv = s.tv
  local waits = tv ~= nil and next(tv) ~= nil
  local moved = (waits or s.unc ~= nil and next(s.unc) ~= nil) and walked(s)
  ground_step(surface, s, moved)
  if not waits then
    return
  end
  -- What a character sees from the chunk it just came to, at once.
  if moved then
    local si = surface.index
    for k in pairs(tv) do
      local c = s.subs[k]
      if c and teams.stands_by(si, c[1], c[2]) then
        in_sight(k)
      end
    end
  end
  -- The rest (a radar, a roboport, a friend's sight) in turn.
  if s.tv_at ~= nil and tv[s.tv_at] == nil then
    s.tv_at = nil
  end
  local n, tick = table_size(tv), game.tick
  for _ = 1, math.min(TEAM_CHECKS, math.floor((tick + 1) * n / TEAM_ROUND) - math.floor(tick * n / TEAM_ROUND)) do
    local k = next(tv, s.tv_at) or next(tv)
    s.tv_at = k
    local c = s.subs[k]
    if c and teams.sees(surface, c[1], c[2]) then
      in_sight(k)
    end
  end
end

-- Whether the client may be told what lies on a chunk's ground now: its force sees it, and has explored it.
local function sees_ground(surface, cx, cy)
  return teams.sees(surface, cx, cy) and not teams.unknown(surface, cx, cy)
end

function M.tick()
  sync_perf_if_needed()
  if storage.f3d_rev_dedup and storage.f3d_rev_dedup.t ~= (game and game.tick or 0) then
    storage.f3d_rev_dedup = nil
  end
  if skip_region_tick and skip_region_tick ~= (game and game.tick or 0) then
    M.clear_skip_region_bump()
  end
  if gui_noop_tick and gui_noop_tick ~= (game and game.tick or 0) then
    M.clear_gui_noop()
  end
  local s = storage.f3d
  local surface = M.surface()
  if game.tick % REFRESH_INTERVAL == 0 then
    next_refresh(surface)
  end
  -- (On a tick of its own for each client, rate.lua: a look is a third of a small budget, eight in one tick were 20 ms.)
  if s.client and rate.due("look", REFRESH_INTERVAL / 5) then
    s.look_turn = (s.look_turn or 0) % 5 + 1
    if s.look_turn <= 4 then -- near tiles, near plants, far tiles, far plants, a rest
      look_unseen(surface, s, s.look_turn % 2 == 1 and "t" or "d", s.look_turn <= 2)
    end
  end
  local pace = perf.on("call_pace")
  local rl = pace and math.max(rate.level(), budget.pressure()) or 0
  local c_int = (pace and rl > 0 and M.count_interval > 0) and (M.count_interval * (rl + 1)) or M.count_interval
  if c_int > 0 and game.tick % c_int == 0 then
    local run = true
    if perf.on("count_backoff") and s.order and #s.order > COUNT_PER_CHUNK_LIMIT then
      run = game.tick >= (s.count_next or 0)
    end
    if run then
      count_check(surface, s)
    end
    hull_check(surface, s)
  end
  kept_step(surface, s)
  teams_step(surface, s)
  local dec_int = (pace and rl > 0) and (DECORATIVE_INTERVAL * rate.factor("mv")) or DECORATIVE_INTERVAL
  if map034() then
    if s.dec_dirty and next(s.dec_dirty) then
      if s.dec_next_tick == nil or game.tick >= s.dec_next_tick then
        send_dirty_decoratives(surface)
      else
        M.counts.dec_wait_skips = M.counts.dec_wait_skips + 1
        note_count("world_dec_wait_skip")
      end
    end
  elseif game.tick % dec_int == 0 or (s.dec_dirty and next(s.dec_dirty)) then
    send_dirty_decoratives(surface)
  end
  -- At most f3d-chunks-per-tick chunks start a tick, and each is read in slices while the work
  -- budget lasts. Only a chunk that has to be read counts: one the client still has (`same`) or
  -- that isn't generated (`none`) costs a count of its entities, so a view the client kept comes
  -- back within a few ticks instead of a chunk a tick (a surface change and back, Factorissimo's
  -- buildings: 441 chunks took 7.4 s).
  -- A screenshot loading (photo.lua) reads more a tick, with more of the budget and a longer outbox.
  -- More than one start a tick (ROOM_STARTS, I18): each later chunk only while its slices fit what is
  -- left of the chunks' share this tick (budget.can lets only a job's first slice of a tick past it),
  -- so it costs nothing on a tick that is full anyway, and the UPS governor's budget bounds it all.
  -- A requeue job (requeue_slices) first: the queue's new order, a slice a tick.
  if s.rq and budget.can(REQUEUE_PER_TICK / REQUEUE_UNITS, "chunks", WORLD_SHARE) then
    budget.spend(rq_step(s, REQUEUE_PER_TICK) / REQUEUE_UNITS, "chunks")
  end
  local starts = (pace and rl >= 1 and not photo.on()) and 1
    or math.max(settings.global["f3d-chunks-per-tick"].value, ROOM_STARTS)
  local share, backlog = WORLD_SHARE, MAX_BACKLOG
  if photo.on() then
    starts, share, backlog = math.max(starts, photo.STARTS), photo.SHARE, photo.BACKLOG
  end
  while transport.backlog() < backlog do
    if s.snap and not s.subs[s.snap.k] then
      s.snap = nil -- no longer wanted
    end
    if not s.snap then
      if starts <= 0 or qlen(s.queue) == 0 then
        break
      end
      local k = M.take_next()
      local c = s.subs[k]
      if c then
        -- (text: written as JSON text in its slices, perf.lua chunk_text; bin: kept as numbers for a client of
        -- wire version 3, its snapshot sent as binary frames, send_snapshot. A job keeps the way it began.)
        s.snap = { k = k, cx = c[1], cy = c[2], step = -1, text = perf.on("chunk_text") or nil,
          bin = transport.binary(3) or nil }
      end
    end
    if s.snap then
      local price = snap_price(s.snap)
      local can
      if perf.on("near_rate") and s.sub_o
          and math.max(math.abs(s.snap.cx - s.sub_o[1]), math.abs(s.snap.cy - s.sub_o[2])) <= NEAR_CHUNK_RING then
        can = budget.can(price, "chunks", share, NEAR_CHUNK_FLOOR)
      else
        can = budget.can(price, "chunks", share)
      end
      if not can then
        break
      end
      budget.spend(price, "chunks")
      local step = s.snap.step
      local checking = step < 0
      local sec, tp
      if profile.active then
        sec = step < 0 and "world.snap_count"
          or step == 0 and "world.snap_tiles"
          or step <= (s.snap.strips or 0) and "world.snap_strip"
          or "world.snap_frame"
        tp = profile.accum_start(sec)
      end
      snapshot_step(surface, s)
      if tp then
        profile.accum_stop(sec, tp)
      end
      if checking and s.snap then
        starts = starts - 1 -- it has to be read
      end
    end
  end
  if not s.snap and qlen(s.queue) == 0 and s.dec_queue then
    while transport.backlog() < backlog and qlen(s.dec_queue) > 0 do
      local entry = s.dec_queue[qhead(s.dec_queue)]
      local k, cx, cy = entry[1], entry[2], entry[3]
      if not s.subs[k] then
        qpop(s, "dec_queue")
        if s.dec_queued then
          s.dec_queued[k] = nil
        end
      elseif not dec_near(s, cx, cy) then
        qpop(s, "dec_queue")
        if s.dec_queued then
          s.dec_queued[k] = nil
        end
        send_decoratives(surface, cx, cy)
      else
        if not budget.can(DECORATIVE_PRICE, "chunks", share) then
          break
        end
        qpop(s, "dec_queue")
        if s.dec_queued then
          s.dec_queued[k] = nil
        end
        budget.spend(DECORATIVE_PRICE, "chunks")
        send_decoratives(surface, cx, cy)
      end
    end
  end
  remains.tick(surface, sees_ground)
end

function M.on_chunk_generated(surface, position)
  M.bump(surface.index, { x = position.x * CHUNK + 16, y = position.y * CHUNK + 16 })
  local s = storage.f3d
  if not s.client then
    return
  end
  local unknown = teams.unknown(surface, position.x, position.y)
  if not unknown then
    teams.saw(surface, position.x, position.y) -- (its character may be gone before the chunk is read)
  end
  if surface.index == s.surface_index then
    local k = key(position.x, position.y)
    if s.gone then
      s.gone[k] = nil
    end
    if s.subs[k] and unknown then
      s.unc = s.unc or {}
      s.unc[k] = true
    elseif s.subs[k] then
      enqueue(k)
    end
  end
end

-- Send the current tile at each changed position that the client can see. A position may carry `old`, the name of
-- the tile that was there: on a platform a chunk with a change that doesn't is sent again (s.hull).
-- How often M.tiles_changed ran: tiles.lua sees by it whether an event told of a tile. Compared within one call only.
M.tile_calls = 0

function M.tiles_changed(surface, positions)
  M.tile_calls = M.tile_calls + 1
  local seen = {}
  for _, p in pairs(positions) do
    local x, y = math.floor(p.x), math.floor(p.y)
    local k = math.floor(x / 2) .. "," .. math.floor(y / 2)
    if not seen[k] then
      seen[k] = true
      M.bump(surface.index, { x = x, y = y }, nil, true, "sight")
    end
  end
  local s = storage.f3d
  if not s.client or surface.index ~= s.surface_index then
    return
  end
  if surface.platform and perf.on("chart_gate") then
    ground_beside(surface, positions)
  end
  -- One whose chunk is being read, its tiles already, waits for that snapshot (job.late; snapshot_step sends them after it):
  -- sent now it would be undone by it. (Reading the chunk again instead never ended while it was being paved.)
  local job = s.snap
  local now = {}
  for _, p in pairs(positions) do
    if M.is_subscribed(surface, p) then
      M.decoratives_changed(surface, p)
      local x, y = math.floor(p.x), math.floor(p.y)
      local k = key(math.floor(x / CHUNK), math.floor(y / CHUNK))
      -- (How many more empty tiles the chunk has by it; nil: not told what was there.)
      local more = p.old and (surface.get_tile(x, y).name == EMPTY_TILE and 1 or 0) - (p.old == EMPTY_TILE and 1 or 0)
      local late = job and job.step > 0 and job.k == k
      if late then
        job.late = job.late or {}
        job.late[(y - job.cy * CHUNK) * CHUNK + x - job.cx * CHUNK] = true
      else
        now[#now + 1] = { x = x, y = y }
      end
      if late and more and job.empty then
        job.empty = job.empty + more
      elseif s.hull and s.hull[k] then
        if more then
          s.hull[k] = s.hull[k] + more
        else
          enqueue(k)
        end
      end
    end
  end
  tell_tiles(surface, now)
end

corpses.bind(M)

return M
