-- Belt reading, loading, dropping, and event-driven lane reads for belt_sim.lua.
-- Shares `M` and `H` via `init(m, h)`; `pays` and caches are module-local.

local registry = require("scripts.registry")
local spoilage = require("scripts.spoilage")
local transport = require("scripts.transport")
local world = require("scripts.world")
local map = require("scripts.map")
local tracker = require("scripts.tracker")
local budget = require("scripts.budget")
local profile = require("scripts.profile")
local write = require("scripts.belt_sim_write")
local options = require("scripts.belt_sim_options")
local perf = require("scripts.perf")
local grad = require("scripts.belt_sim_graduated")

local floor = math.floor
local ceil = math.ceil
local LANE_KEYS = write.LANE_KEYS
local S = write.S
local O = options.O
local ins_driven = options.ins_driven
local UNITS_PER_BUDGET_UNIT = options.UNITS_PER_BUDGET_UNIT

local M, H
local mod = {}

local WAKE_FLOW = 1
local WAKE_COUNT = 2
local WAKE_NONEMPTY = 4
local WAKE_SPACE = 8
local WAKE_FULL_CLEAR = 16
local WAKE_ALL = 31

mod.WAKE_FLOW = WAKE_FLOW
mod.WAKE_COUNT = WAKE_COUNT
mod.WAKE_NONEMPTY = WAKE_NONEMPTY
mod.WAKE_SPACE = WAKE_SPACE
mod.WAKE_FULL_CLEAR = WAKE_FULL_CLEAR
mod.WAKE_ALL = WAKE_ALL

local bor = bit32.bor
local band = bit32.band

local function wake034()
  return O.opt_034_master ~= false and O.lane_wake_034 == true
end

local function prof034_on()
  if profile.prof034_on and profile.prof034_on() then
    return true
  end
  local f = perf.F
  return f ~= nil and f.opt_034_master == true and f.prof_034 == true
end

local function note_c1(key, delta)
  local counts = M and M.counts
  if counts then
    counts[key] = (counts[key] or 0) + delta
  end
  if profile.note_count then
    profile.note_count(key, delta)
  end
end

local geom_cache = {}
local tick_dc = {}
local tick_dc_line = {}
local tick_dc_topo = {}
local tick_dc_t = -1
local topo_bump_tick = {}
local topo_bump_list = {}
local topo_bump_t = -1
local wake_seen = setmetatable({}, { __mode = "k" })
local wake_after_last_of = 0
local line_cache = {}
local sp_out_meta = setmetatable({}, { __mode = "k" })
local pulse_hit = {}
local SPLIT_PULSE_WINDOW = 36
local fns
local next_catch_side
local EMPTY_T = {}
local RW_KEY, RU_KEY = {}, {}

local SIG_MOD1, SIG_MUL1 = 67108859, 131071
local SIG_MOD2, SIG_MUL2 = 67108837, 65599

local function sig_mix(h1, h2, v)
  local x1 = v % SIG_MOD1
  local x2 = v % SIG_MOD2
  h1 = (h1 * SIG_MUL1 + x1 + 1) % SIG_MOD1
  h2 = (h2 * SIG_MUL2 + x2 + 1) % SIG_MOD2
  return h1, h2
end

local function compute_belt_sig(brec)
  local h1, h2 = 17, 31
  h1, h2 = sig_mix(h1, h2, brec[25] or 0)
  h1, h2 = sig_mix(h1, h2, brec[20] or 0)
  local outs = brec[7]
  local n_out = outs and #outs or 0
  h1, h2 = sig_mix(h1, h2, 1000003)
  h1, h2 = sig_mix(h1, h2, n_out)
  for k = 1, n_out do
    h1, h2 = sig_mix(h1, h2, outs[k] or 0)
  end
  local ins = brec[8]
  local n_in = ins and #ins or 0
  h1, h2 = sig_mix(h1, h2, 2000003)
  h1, h2 = sig_mix(h1, h2, n_in)
  for k = 1, n_in do
    h1, h2 = sig_mix(h1, h2, ins[k] or 0)
  end
  brec._bsig1 = h1
  brec._bsig2 = h2
  return h1, h2
end

local function cur_topo_of(b, brec)
  local g = b and b.topo_gen or 0
  local t = brec and brec._tgen or 0
  return g * 2147483648 + t
end

local function get_stack_quality(st)
  local q = st.quality
  if q == nil then
    return nil
  end
  if type(q) == "string" then
    return q
  end
  return q.name
end

local FN = {
  ug_nb = function(e) return e.underground_belt_neighbour end,
  ug_nb_old = function(e) return e.neighbours end,
  linked_nb = function(e) return e.linked_belt_neighbour end,
  linked_type = function(e) return e.linked_belt_type end,
  loader_type = function(e) return e.loader_type end,
  belt_shape = function(e) return e.belt_shape end,
  line_gc = function(l) return l.get_contents end,
  cb = function(e) return e.get_control_behavior() end,
  spoil_tick = function(st) return st.spoil_tick end,
  heat_e = function(name) return prototypes.entity[name].heating_energy end,
  planet_heat = function(surface)
    local pl = surface.planet
    return pl and pl.prototype and pl.prototype.entities_require_heating == true
  end,
  frozen = function() return defines.entity_status.frozen end,
  disabled = function() return defines.entity_status.disabled_by_control_behavior end,
  belt_nb = function(e) return e.belt_neighbours end,
}

-- (belt_playback.lua) The lanes playback read whole this tick, by lane key: get_dc takes a reading from here instead of
-- asking the game again. Open only while M.tick runs (share_close): an event later in the tick reads for itself.
local pb_got, pb_open = {}, false  -- (pb_open: the tick it is open for)
local function share_open(now)
  for k in pairs(pb_got) do
    pb_got[k] = nil
  end
  pb_open = now
  return pb_got
end

-- The lanes in tick_dc, listed as they come in: a table emptied by hand keeps its size, so going over it with pairs each
-- tick costs what its fullest tick (a first load's thousands of lanes) held, for ever.
local tick_dc_list, tick_dc_n = {}, 0
local function drop_tick_dc()
  for j = 1, tick_dc_n do
    local k = tick_dc_list[j]
    tick_dc[k], tick_dc_line[k], tick_dc_topo[k], tick_dc_list[j] = nil, nil, nil, nil
  end
  tick_dc_n = 0
end

local function share_close()
  pb_open = false
end

local function clear_tick_dc(unit, count_topo_evict)
  if pb_open then
    if unit then
      for k = unit * LANE_KEYS + 1, unit * LANE_KEYS + LANE_KEYS do
        pb_got[k] = nil
      end
    else
      share_open(pb_open)
    end
  end
  if unit then
    local base = unit * LANE_KEYS
    local evict_n = 0
    local now = count_topo_evict and (game and game.tick or 0) or nil
    local count_ev = now ~= nil and now == tick_dc_t
    for k = 1, LANE_KEYS do
      local idx = base + k
      if count_ev and tick_dc[idx] ~= nil and tick_dc[idx] ~= false then
        evict_n = evict_n + 1
      end
      tick_dc[idx] = nil
      tick_dc_line[idx] = nil
      tick_dc_topo[idx] = nil
    end
    if evict_n > 0 then
      note_c1("dc_topo_evict", evict_n)
    end
  elseif tick_dc_t ~= -1 then  -- (-1: empty already. A blueprint's thousands of events clear it once a tick, not each.)
    drop_tick_dc()
    tick_dc_t = -1
  end
end

local function record_topo_bump(unit)
  if not (unit and wake034()) then
    return
  end
  local now = game and game.tick or 0
  if now ~= topo_bump_t then
    for idx = 1, #topo_bump_list do
      topo_bump_tick[topo_bump_list[idx]] = nil
      topo_bump_list[idx] = nil
    end
    topo_bump_t = now
  end
  if topo_bump_tick[unit] == nil then
    topo_bump_tick[unit] = now
    topo_bump_list[#topo_bump_list + 1] = unit
  end
end

local function bump_belt_topo(b, unit, include_neighbors)
  if not (b and O.det_split) then
    return
  end
  local seq = (b.topo_seq or 0) + 1
  b.topo_seq = seq
  record_topo_bump(unit)
  local rec = unit and b.belts and b.belts[unit]
  if rec then
    rec._tgen = seq
    if include_neighbors then
      local outs = rec[7]
      if outs then
        for k = 1, #outs do
          local ou = outs[k]
          record_topo_bump(ou)
          local r = b.belts[ou]
          if r then r._tgen = seq end
        end
      end
      local ins = rec[8]
      if ins then
        for k = 1, #ins do
          local iu = ins[k]
          record_topo_bump(iu)
          local r = b.belts[iu]
          if r then r._tgen = seq end
        end
      end
    end
  end
  if unit then
    clear_tick_dc(unit, prof034_on())
  end
end

local function mark_sp_wake(b, u)
  if not (b and u) then
    return
  end
  local br = b.belts and b.belts[u]
  if br and (br[14] == "splitter" or br[14] == "lane-splitter") then
    local sw = b.sp_wake
    if not sw then
      sw = {}
      b.sp_wake = sw
    end
    sw[u] = game and game.tick or 0
  end
end

local function mark_wake_side(b, u, side, _reason)
  if not (b and u) then
    return
  end
  b.wake = b.wake or {}
  b.wake[u] = true
  mark_sp_wake(b, u)
  if (O.det_split or wake034()) and side ~= nil then
    local br = b.belts and b.belts[u]
    if br and (br[14] == "splitter" or br[14] == "lane-splitter") then
      b.wake_side = b.wake_side or {}
      local bit = side == 0 and 1 or 2
      local prev = b.wake_side[u] or 0
      if prev == 0 then
        b.wake_side[u] = bit
      elseif prev ~= bit then
        b.wake_side[u] = 3
      end
      return
    end
  end
  if b.wake_side then
    b.wake_side[u] = nil
  end
end
mod.mark_wake_side = mark_wake_side

local function count_dc_api(key, cause, skip_p34)
  local attr = O.det_split and O.det_fullread_opt and O.det_dedup_reads
  local p34 = not skip_p34 and prof034_on()
  if not attr and not p34 then
    return
  end
  if p34 then
    note_c1("dc_cache_miss", 1)
    note_c1("dc_api_total", 1)
  end
  if not attr then
    return
  end
  local now = game and game.tick or 0
  if now ~= tick_dc_t then
    drop_tick_dc()
    tick_dc_t = now
  end
  if M and M.counts then
    M.counts.det_dc_req = (M.counts.det_dc_req or 0) + 1
    M.counts.det_dc_api = (M.counts.det_dc_api or 0) + 1
    if key and tick_dc[key] == nil then
      tick_dc[key] = false
      tick_dc_n = tick_dc_n + 1
      tick_dc_list[tick_dc_n] = key
      M.counts.det_dc_lanes = (M.counts.det_dc_lanes or 0) + 1
    end
  end
  if H and H.viewer_dc then
    H.viewer_dc(key, false, cause)
  end
end

-- (dc_lean) get_dc for a caller that knows the belt: the same tables, the same counters, in one call. Nil when something
-- wants more (the viewer, prof_034's counts, the bytes' count, tick_dc off): the caller goes the long way.
local function dc_quick(key, unit, line, f)
  local F = perf.F
  if not O.tick_dc or H.viewer_dc or (F and F.prof_034) or write.bytes.on or not (O.det_split and O.det_fullread_opt and O.det_dedup_reads) then
    return nil
  end
  local now = game.tick
  if now ~= tick_dc_t then
    drop_tick_dc()
    tick_dc_t = now
  end
  local b = storage.f3d.bs
  local topo = b and cur_topo_of(b, b.belts and b.belts[unit]) or 0
  local counts = M.counts
  counts.det_dc_req = (counts.det_dc_req or 0) + 1
  local c = tick_dc[key]
  if c and tick_dc_line[key] == line and tick_dc_topo[key] == topo then
    counts.tick_dc_hits = (counts.tick_dc_hits or 0) + 1
    counts.det_dc_reused = (counts.det_dc_reused or 0) + 1
    return c
  end
  if c == nil then
    counts.det_dc_lanes = (counts.det_dc_lanes or 0) + 1
    tick_dc_n = tick_dc_n + 1
    tick_dc_list[tick_dc_n] = key
  end
  c = pb_open == now and pb_got[key] or nil
  if c then
    counts.pb_saved = (counts.pb_saved or 0) + 1
  else
    c = f and f[3]() or line.get_detailed_contents()
  end
  counts.det_dc_api = (counts.det_dc_api or 0) + 1
  tick_dc[key], tick_dc_line[key], tick_dc_topo[key] = c, line, topo
  return c
end

local function get_dc(key, line, f, cause, b_opt)
  local attr = O.det_split and O.det_fullread_opt and O.det_dedup_reads
  local p34 = prof034_on()
  local b = b_opt or ((attr or p34) and storage and storage.f3d and storage.f3d.bs or nil)
  local unit = key and floor((key - 1) / LANE_KEYS) or nil
  local cur_topo = ((attr or p34) and b and unit) and cur_topo_of(b, b.belts and b.belts[unit]) or 0
  if O.tick_dc and key then
    local now = game and game.tick or 0
    if now ~= tick_dc_t then
      drop_tick_dc()
      tick_dc_t = now
    end
    if attr and M and M.counts then
      M.counts.det_dc_req = (M.counts.det_dc_req or 0) + 1
    end
    local cached = tick_dc[key]
    local line_match = cached ~= nil and cached ~= false and tick_dc_line[key] == line
    local topo_ok = (not attr and not p34) or tick_dc_topo[key] == cur_topo
    if line_match and topo_ok then
      if M and M.counts then
        M.counts.tick_dc_hits = (M.counts.tick_dc_hits or 0) + 1
        if attr then
          M.counts.det_dc_reused = (M.counts.det_dc_reused or 0) + 1
        end
      end
      if p34 then
        note_c1("dc_cache_hit", 1)
      end
      if H and H.viewer_dc then H.viewer_dc(key, true, cause) end
      return cached
    end
    if line_match and not topo_ok and p34 then
      note_c1("dc_topo_evict", 1)
    end
    local c = pb_open == now and pb_got[key] or nil
    if c then
      M.counts.pb_saved = (M.counts.pb_saved or 0) + 1
    else
      c = f and f[3]() or line.get_detailed_contents()
    end
    if attr and M and M.counts then
      M.counts.det_dc_api = (M.counts.det_dc_api or 0) + 1
      if cached == nil then
        M.counts.det_dc_lanes = (M.counts.det_dc_lanes or 0) + 1
      end
    end
    if p34 then
      note_c1("dc_cache_miss", 1)
      note_c1("dc_api_total", 1)
      note_c1("dc_items_sum", c and #c or 0)
    end
    if H and H.viewer_dc then H.viewer_dc(key, false, cause) end
    if tick_dc[key] == nil then
      tick_dc_n = tick_dc_n + 1
      tick_dc_list[tick_dc_n] = key
    end
    tick_dc[key] = c
    tick_dc_line[key] = line
    tick_dc_topo[key] = cur_topo
    return c
  end
  if attr then
    count_dc_api(key, cause, true)
  elseif H and H.viewer_dc then
    H.viewer_dc(key, false, cause)
  end
  local c = f and f[3]() or line.get_detailed_contents()
  if p34 then
    note_c1("dc_cache_miss", 1)
    note_c1("dc_api_total", 1)
    note_c1("dc_items_sum", c and #c or 0)
  end
  return c
end

local function get_dc_public(a1, a2, a3, a4, a5)
  if type(a1) == "number" or (a1 == nil and type(a3) ~= "number") then
    return get_dc(a1, a2, a3, a4, nil)
  end
  local b, line, unit, lane_i, cause = a1, a2, a3, a4, a5
  local key = (unit ~= nil and lane_i ~= nil) and (unit * LANE_KEYS + lane_i) or nil
  local lc = unit ~= nil and line_cache[unit] or nil
  local f = (lc and lane_i ~= nil) and fns(lc, lane_i) or nil
  return get_dc(key, line, f, cause, b)
end
mod.get_dc = get_dc_public

local function kind_of(belt, i, shape)
  local t = belt.type
  if t == "transport-belt" then
    return (shape or belt.belt_shape) == "straight" and 1 or 2
  elseif t == "underground-belt" then
    if i <= 2 then
      return 3
    end
    return belt.belt_to_ground_type == "input" and 4 or 8
  elseif t == "splitter" then
    return i <= 4 and 5 or 6
  elseif t == "lane-splitter" then
    -- (One side of a splitter: lines 1-2 its inputs, 3-4 its outputs; the client tells it from a
    -- splitter by an output among lines 1-4.)
    return i <= 2 and 5 or 6
  elseif H.LOADERS[t] then
    return 7
  end
  return 8
end


-- Whether a splitter filter's comparator takes a quality of level `a` against the filter's `b`.
local COMPARATORS = {
  ["="] = function(a, b) return a == b end,
  [">"] = function(a, b) return a > b end,
  ["<"] = function(a, b) return a < b end,
  [">="] = function(a, b) return a >= b end,
  ["\226\137\165"] = function(a, b) return a >= b end,
  ["<="] = function(a, b) return a <= b end,
  ["\226\137\164"] = function(a, b) return a <= b end,
  ["!="] = function(a, b) return a ~= b end,
  ["\226\137\160"] = function(a, b) return a ~= b end,
}

-- For a client that predicts them (hello `sf`): the mask of the qualities the filter takes, bit i the i-th of
-- registry.qualities(). Nil when there are more than 8 or none is taken (the sentinel then).
local function quality_mask(qname, cmp)
  local names, level = registry.qualities()
  local test = COMPARATORS[(cmp == nil or cmp == "") and "=" or cmp]
  local at = level[qname]
  if #names > 8 or not test or not at then return nil end
  local mask, bit = 0, 1
  for i = 1, #names do
    if test(level[names[i]], at) then mask = mask + bit end
    bit = bit * 2
  end
  return mask > 0 and mask or nil
end

-- A splitter's priorities and filter: input + 3 * output + 9 * filter item id. A quality rule the client can't read
-- from that is -(1 + input + 3 * output), or for a client with `sf` -(1 + input + 3 * output + 9 * (mask + 256 * id)).
local function splitter_extra_raw(belt)
  local inp = H.PRIORITY[belt.splitter_input_priority] or 0
  local out = H.PRIORITY[belt.splitter_output_priority] or 0
  local flt = belt.splitter_filter
  if flt then
    if flt == "deconstruction" then
      return -(1 + inp + 3 * out)
    end
    local q = flt.quality
    local qname = type(q) == "table" and q.name or q
    local cmp = flt.comparator
    local name = type(flt.name) == "table" and flt.name.name or flt.name
    local client = storage.f3d and storage.f3d.client
    if client and client.sf and type(qname) == "string" and qname ~= "" and name ~= "deconstruction"
        and (name == nil or qname ~= "normal" or (cmp ~= nil and cmp ~= "" and cmp ~= "=")) then
      local mask = quality_mask(qname, cmp)
      local id = type(name) == "string" and registry.item_id(name) or 0
      if mask and (name == nil or id > 0) then
        return -(1 + inp + 3 * out + 9 * (mask + 256 * id))
      end
    end
    if (type(qname) == "string" and qname ~= "" and qname ~= "normal")
        or (cmp ~= nil and cmp ~= "" and cmp ~= "=")
        or name == "deconstruction" then
      return -(1 + inp + 3 * out)
    end
    local id = type(name) == "string" and registry.item_id(name) or 0
    return inp + 3 * out + 9 * (id or 0)
  end
  return inp + 3 * out
end

local function splitter_extra(belt)
  local ok, v = pcall(splitter_extra_raw, belt)
  return ok and v or 0
end

-- The key items on lane i go on into when the game says so for certain: an underground entrance's
-- visible lines 1-2 into its own hidden lines 3-4 (key + 2), its hidden lines into its exit's lines
-- 1-2, the same side (2.1.24, Zenith Test: an entrance's line 1 ends where its line 3 starts, and
-- line 3 ends where the exit's line 1 starts). Else 0 (the client joins lanes by geometry).
local function next_of(belt, unit, i, kind)
  if kind == 3 and belt.belt_to_ground_type == "input" then
    return unit * LANE_KEYS + i + 2
  elseif kind == 4 then
    -- (2.1: underground_belt_neighbour; 2.0: neighbours.)
    local ok, exit = pcall(FN.ug_nb, belt)
    if not ok then
      ok, exit = pcall(FN.ug_nb_old, belt)
    end
    if ok and exit and exit.valid and exit.unit_number then
      return exit.unit_number * LANE_KEYS + i - 2
    end
  elseif belt.type == "linked-belt" and belt.linked_belt_type == "input" then
    local ok, exit = pcall(FN.linked_nb, belt)
    if ok and exit and exit.valid and exit.unit_number then
      return exit.unit_number * LANE_KEYS + i
    end
  end
  return 0
end

local function fixed(v)
  return floor(v * 256 + 0.5)
end

-- Whether line i of a belt is one its items leave the belt by (not one leading on inside it: an
-- underground entrance's visible lines, a splitter's inputs).
local function exit_line(belt, i)
  local t = belt.type
  if t == "underground-belt" then
    return i > 2 or belt.belt_to_ground_type ~= "input"
  elseif t == "splitter" then
    return i > 4
  elseif t == "lane-splitter" then
    return i > 2
  end
  return true
end

local inv_cache = {}

local function geom_of(belt, unit, i, line)
  local t = belt.type
  local len = line.line_length
  local b = storage and storage.f3d and storage.f3d.bs
  local brec = b and b.belts and unit and b.belts[unit]
  local cached_shape = brec and brec[26]
  if O.geom_cache then
    local sub = ""
    if t == "transport-belt" then
      if cached_shape ~= nil and cached_shape ~= false then
        sub = cached_shape
      else
        local ok_s, sh = pcall(FN.belt_shape, belt)
        sub = ok_s and sh or ""
        if brec then
          brec[26] = ok_s and sh or false
        end
      end
    elseif t == "underground-belt" then
      sub = belt.belt_to_ground_type or ""
    elseif t == "linked-belt" then
      local ok_l, lt = pcall(FN.linked_type, belt)
      sub = ok_l and lt or ""
    elseif H.LOADERS[t] then
      -- (Its lanes are on its belt's half: the front one filling, the back one draining.)
      local ok_t, lt = pcall(FN.loader_type, belt)
      sub = ok_t and lt or ""
    end
    local lc = line_cache[unit]
    local gkey = (belt.name or t) .. "|" .. tostring(belt.direction) .. "|" .. tostring(sub) .. "|" .. tostring(i) .. "|" .. tostring(lc and #lc or "") .. "|" .. tostring(len)
    local g = geom_cache[gkey]
    if g then
      M.counts.geom_cache_hits = (M.counts.geom_cache_hits or 0) + 1
      return g
    end
    M.counts.geom_cache_misses = (M.counts.geom_cache_misses or 0) + 1
    local kind = kind_of(belt, i, sub ~= "" and sub or nil)
    local pos = line.get_line_item_position
    local bp = belt.position
    local p0 = pos(0)
    local pm = pos(len / 2)
    local p1 = pos(len)
    local plain = kind == 1 or kind == 2
    g = {
      kind = kind, len = len,
      dx0 = p0.x - bp.x, dy0 = p0.y - bp.y,
      dxm = pm.x - bp.x, dym = pm.y - bp.y,
      dx1 = p1.x - bp.x, dy1 = p1.y - bp.y,
      plain = plain, exit = plain or exit_line(belt, i), linked = not plain and t == "linked-belt",
    }
    geom_cache[gkey] = g
    return g
  end
  local kind = kind_of(belt, i, cached_shape or nil)
  local pos = line.get_line_item_position
  local bp = belt.position
  local p0 = pos(0)
  local pm = pos(len / 2)
  local p1 = pos(len)
  local plain = kind == 1 or kind == 2
  return {
    kind = kind, len = len,
    dx0 = p0.x - bp.x, dy0 = p0.y - bp.y,
    dxm = pm.x - bp.x, dym = pm.y - bp.y,
    dx1 = p1.x - bp.x, dy1 = p1.y - bp.y,
    plain = plain, exit = plain or exit_line(belt, i), linked = not plain and t == "linked-belt",
  }
end

-- Where lane i's items leave a splitter: the unit number of the output (among `list`) standing on the tile just past
-- the line's exit end (its own half's), 0 for none (that half has no belt: they stop at its end).
local function out_ahead(line, list, belt, i)
  local p0x, p0y, pmx, pmy
  if O.geom_cache and belt and i then
    local g = geom_of(belt, belt.unit_number, i, line)
    local bp = belt.position
    p0x, p0y, pmx, pmy = bp.x + g.dx0, bp.y + g.dy0, bp.x + g.dxm, bp.y + g.dym
  else
    local pos = line.get_line_item_position
    local p0 = pos(0)
    local pm = pos(line.line_length / 2)
    p0x, p0y, pmx, pmy = p0.x, p0.y, pm.x, pm.y
  end
  local dx, dy = p0x - pmx, p0y - pmy
  local d = math.sqrt(dx * dx + dy * dy)
  if d <= 0 then
    return 0
  end
  local qx, qy = floor(p0x + dx / d * 0.25), floor(p0y + dy / d * 0.25)
  for _, e in ipairs(list) do
    local box = e.bounding_box
    if qx >= floor(box.left_top.x) and qx < ceil(box.right_bottom.x) and qy >= floor(box.left_top.y) and qy < ceil(box.right_bottom.y) then
      return e.unit_number
    end
  end
  return 0
end

-- (lane_next) Where each line items leave a belt by (exit_line) leads: line index -> the unit number of the belt its
-- items go on into, 0 for none (the line ends there). An underground entrance's hidden lines into its exit
-- (`partner`), a splitter's outputs each into its half's belt (out_ahead), any other belt's into its one output
-- (belt_neighbours' `outputs`). Worked out with the belt's record (load_belt), so a belt changed is read again.
local function lane_outs(belt, t, outputs, partner, lines, out_units)
  local per = {}
  local n = #lines
  -- belt_record already validated these neighbours. Plain belts have no internal lanes
  -- or underground partners, so the common zero/one-output case needs no second scan.
  if t == "transport-belt" and out_units and #out_units <= 1 then
    for i = 1, n do
      per[i] = out_units[1] or 0
    end
    return per
  end
  if t == "underground-belt" and belt.belt_to_ground_type == "input" then
    for i = 3, n do
      per[i] = partner or 0
    end
    return per
  elseif t == "linked-belt" and belt.linked_belt_type == "input" then
    for i = 1, n do
      per[i] = partner or 0
    end
    return per
  end
  local list = {}
  for _, e in pairs(outputs or {}) do
    if e.valid and e.unit_number then
      list[#list + 1] = e
    end
  end
  local one = nil
  if #list == 0 then
    one = 0
  elseif #list == 1 and t ~= "splitter" then
    one = list[1].unit_number
  end
  for i = 1, n do
    if exit_line(belt, i) then
      per[i] = one or out_ahead(lines[i], list, belt, i)
    end
  end
  return per
end

-- Whether lane i of a loaded belt (its record `rec`) leads out of what is sent: the belt its own items go on into
-- isn't loaded (lane_next); off, as before: the belt feeds one that isn't (bs.oset) and items leave it by the line.
local function lane_out(b, rec, unit, i, belt)
  local per = O.lane_next and rec and rec[15]
  if per then
    local u = per[i]
    if u == 0 and O.edge_flow_dead and rec[14] == "loader" and H.edge.on() then
      -- (edge_flow_dead: a loader with nothing after it takes in bursts nobody here sees (a sink loader, a loader into a
      -- chest), as a lane leading out of the square does: sampled and sent as runs, belt_sim_edge.lua.)
      return true
    end
    return u ~= nil and u ~= 0 and b.belts[u] == nil
  end
  return (b.oset[unit] and exit_line(belt, i)) and true or false
end

-- The lane's meta, 12 integers into `out`. `edge`: the lane leads out of what is sent (lane_out): its next is
-- negative.
-- A lane's meta but its last number, as text, by lane key: the line's geometry doesn't change while
-- the belt stands (rotated or replaced, the belt is loaded again: load_belt forgets its lanes' metas).
-- m[12]: the lane it goes on into (next_of), a number; m[13]: whether items leave the belt by it.
-- Module-local, like line_cache (a `bre` lane sent again cost seven calls for its meta).
local meta_cache = {}

local function write_meta(out, belt, unit, i, line, step, edge)
  local key = unit * LANE_KEYS + i
  local m = meta_cache[key]
  local kind
  if m then
    kind = m[0]
  else
    local g = geom_of(belt, unit, i, line)
    kind = g.kind
    local bp = belt.position
    m = { S(key), S(kind), S(fixed(g.len)), S(step), S(fixed(bp.x + g.dx0)), S(fixed(bp.y + g.dy0)),
      S(fixed(bp.x + g.dxm)), S(fixed(bp.y + g.dym)), S(fixed(bp.x + g.dx1)), S(fixed(bp.y + g.dy1)),
      S(0), g.plain and 0 or next_of(belt, unit, i, kind), g.exit, g.linked }
    m[0] = kind
    meta_cache[key] = m
  end
  local n = #out
  for j = 1, 10 do
    out[n + j] = m[j]
  end
  -- (A splitter's priorities and filter are read each time: set from its GUI, no event; a linked-belt's side too.)
  local extra = 0
  if kind == 5 or kind == 6 then
    extra = splitter_extra(belt)
  elseif m[14] then
    local ok_lt, lt = pcall(FN.linked_type, belt)
    if ok_lt and lt == "input" then
      extra = 1
    end
  end
  out[n + 11] = S(extra)
  local nk = m[14] and next_of(belt, unit, i, kind) or m[12]
  if edge and m[13] then
    -- (Leading out of what is sent: minus the lane it goes on into when the game says, else -1.)
    nk = nk > 0 and -nk or -1
  end
  out[n + 12] = S(nk)
end

local function lines_of(belt, unit)
  local lines = line_cache[unit]
  if not lines then
    local t = belt.type
    -- (input: how many of its lines are a splitter's inputs.)
    -- (len: each line's length, read once (catch_up_fn asked for it at every read).)
    lines = { v = floor(belt.prototype.belt_speed * 256 + 0.5), input = t == "splitter" and 4 or t == "lane-splitter" and 2 or 0, len = {} }
    local get_line = belt.get_transport_line
    for i = 1, belt.get_max_transport_line_index() do
      local ln = get_line(i)
      lines[i] = ln
      if lines.input > 0 and i > lines.input then
        sp_out_meta[ln] = unit * LANE_KEYS + i
      end
    end
    line_cache[unit] = lines
  end
  return lines
end

-- Line i's length (tiles), from the cache.
local function line_len(lines, i)
  local len = lines.len[i]
  if not len then
    len = lines[i].line_length
    lines.len[i] = len
  end
  return len
end

-- (watch_lean) Line i's methods, each read off the line once: { get_item_count, get_item_position,
-- get_detailed_contents, get_contents }. Reading a method off a game object makes a new function each time
-- (88 bytes, live: 2.1.24), three or four a lane check, the garbage that made the collector's long pauses;
-- the function read once calls the same line. With the line, in line_cache (module-local: nothing sent or
-- stored depends on it). Off: nil, every call reads the method again, as before.
fns = function(lines, i)
  if not O.watch_lean then
    return nil
  end
  local m = lines.m
  if not m then
    m = {}
    lines.m = m
  end
  local f = m[i]
  if not f then
    local line = lines[i]
    -- ([4], get_contents: read by one_kind once it knows the line has it.)
    f = { line.get_item_count, line.get_item_position, line.get_detailed_contents }
    m[i] = f
  end
  return f
end

-- {count, front, back, items} of a line, as the cheap check reads it. f: its methods (fns), or nil.
local function check_line(line, f)
  local n = #line
  if n == 0 then
    return 0, -1, -1, 0
  end
  if f then
    local gip = f[2]
    local p1 = gip(1)
    local pn = n > 1 and gip(n) or p1
    return n, fixed(p1), fixed(pn), f[1]()
  end
  local p1 = line.get_item_position(1)
  local pn = n > 1 and line.get_item_position(n) or p1
  return n, fixed(p1), fixed(pn), line.get_item_count()
end

-- two_call (bridge.md change 12, on by default): a watched lane's check first reads its item count and its
-- front item's place; when both are as its record has them it counts as unchanged, its stacks and back item
-- taken from the record (two calls instead of four). The four-call check when either differs, and every
-- two_call_full'th check anyway (default 16; 4 before; rec[15] counts them). What it adds to the cheap check's
-- blind spots: the stack count or the back item changing with the count and the front both the same.
-- Bounded front unique_id check for recently-woken splitter outputs whose cheap check matched rec[1..4]
-- (catches 3-tick same-kind pulses completing within one 6-tick poll without touching steady interior lines).
local function audit_split_pulse(line, rec, f, n, p1, pn, total)
  if n <= 0 or rec[10] == nil then
    return nil
  end
  local key = sp_out_meta[line]
  if not key then
    return nil
  end
  if n ~= rec[1] or p1 ~= rec[2] or pn ~= rec[3] or total ~= rec[4] then
    return nil
  end
  local b = storage and storage.f3d and storage.f3d.bs
  if not b then
    return nil
  end
  local unit = floor((key - 1) / LANE_KEYS)
  local now = game and game.tick or 0
  local wake_t = b.sp_wake and b.sp_wake[unit]
  local active_wake = b.wake and b.wake[unit]
  if not (active_wake or (wake_t ~= nil and now - wake_t <= SPLIT_PULSE_WINDOW)) then
    return nil
  end
  if not active_wake and b.sxp then
    local br = b.belts and b.belts[unit]
    local side = (br and br[14] == "lane-splitter") and 0 or ((key - unit * LANE_KEYS - 1) % 2)
    local sxp_st = b.sxp[unit * 2 + side]
    if sxp_st and not sxp_st.stand then
      return nil
    end
  end
  M.counts.split_pulse_audits = (M.counts.split_pulse_audits or 0) + 1
  local contents = get_dc(key, line, f, "split_pulse", b)
  local cn = contents and #contents or 0
  if cn == 0 then
    return 0, -1, -1, 0
  end
  local first = contents[1]
  local fu = first and first.unique_id
  local rp1 = fixed(first.position)
  local rpn = cn > 1 and fixed(contents[cn].position) or rp1
  if fu ~= rec[10] then
    pulse_hit[key] = { t = now, items = contents, pn = rpn }
    M.counts.split_pulse_hits = (M.counts.split_pulse_hits or 0) + 1
    return cn, rp1, -2, total
  end
  if cn ~= rec[1] or rp1 ~= rec[2] or rpn ~= rec[3] then
    return cn, rp1, rpn, total
  end
  return nil
end

local function two_call_line(line, rec, f, allow_pulse_audit)
  local c = (rec[15] or 0) + 1
  rec[15] = c
  local full_every = math.max(1, floor(tonumber(O.two_call_full) or H.TWO_CALL_FULL))
  if c % full_every == 0 or not rec[1] then
    local n, p1, pn, total = check_line(line, f)
    if allow_pulse_audit and rec[1] and n > 0 and n == rec[1] and p1 == rec[2] and pn == rec[3] and total == rec[4] then
      local an, ap1, apn, atot = audit_split_pulse(line, rec, f, n, p1, pn, total)
      if an ~= nil then
        return an, ap1, apn, atot
      end
    end
    return n, p1, pn, total
  end
  local gip = f and f[2] or line.get_item_position
  local total = f and f[1]() or line.get_item_count()
  if total == 0 then
    return 0, -1, -1, 0
  end
  local p1 = fixed(gip(1))
  if total == rec[4] and p1 == rec[2] and rec[1] > 0 then
    if allow_pulse_audit then
      local an, ap1, apn, atot = audit_split_pulse(line, rec, f, rec[1], p1, rec[3], total)
      if an ~= nil then
        return an, ap1, apn, atot
      end
    end
    M.counts.two_call = (M.counts.two_call or 0) + 1
    return rec[1], p1, rec[3], total
  end
  local n = #line
  local pn = n > 1 and fixed(gip(n)) or p1
  return n, p1, pn, total
end


-- The item id of a lane's items when they are all one kind of item of normal quality (its totals:
-- one call), else nil. (Not where a line has no totals: tests' fake worlds.)
local has_totals = nil
local function one_kind(line, f)
  if has_totals == nil then
    has_totals = pcall(FN.line_gc, line) or false
  end
  if not has_totals then
    return nil
  end
  local gc = f and f[4]
  if f and not gc then
    gc = line.get_contents
    f[4] = gc
  end
  local c = gc and gc() or line.get_contents()
  local k = c[1]
  if k and not c[2] and (k.quality == nil or k.quality == "normal") then
    return registry.item_id(k.name)
  end
  return nil
end

-- (kind_lean) What stands on a line, told by one call that makes no game objects: the kind when all items are one kind of
-- normal quality (else nil), and whether all are of normal quality. (Measured in 2.1: an item's `quality` is a new game
-- object at every read and takes longer than this whole call.) nil, nil: can't be told, or off.
local function line_kinds(line, f)
  if not O.kind_lean then
    return nil, nil
  end
  if has_totals == nil then
    has_totals = pcall(FN.line_gc, line) or false
  end
  if not has_totals then
    return nil, nil
  end
  local gc = f and f[4]
  if f and not gc then
    gc = line.get_contents
    f[4] = gc
  end
  gc = gc or line.get_contents
  if not gc then
    return nil, nil
  end
  local c = gc()
  local n = #c
  if n == 0 then
    return nil, nil
  end
  for k = 1, n do
    local q = c[k].quality
    if q ~= nil and q ~= "normal" then
      return nil, false
    end
  end
  M.counts.kl_lanes = (M.counts.kl_lanes or 0) + 1
  return n == 1 and registry.item_id(c[1].name) or nil, true
end

-- What is sent this update (module-local; see the header), by client state: storage.f3d is swapped
-- per client (session.serve) and two clients' rounds start on the same ticks, so one keyed by the
-- tick alone sent the first client both clients' lanes and the second nothing. lm and sl lanes by
-- key once each.
-- A peer that joined in the middle of a round gets one here with what the round keeps in storage for it (round_fields):
-- nothing is decided by whether a peer has a payload, or by what it holds of earlier ticks.
local new_payload
local function payload_of(s, b)
  local round = b and b.round
  if not round or round.v ~= H.ROUND_V then
    return nil
  end
  local pay = H.pays[s]
  if not (pay and pay.id == round.start) then
    pay = new_payload(round.start)
    pay.pf = round.pf and {} or nil
    pay.dl, pay.of = round.dl, round.of
    H.pays[s] = pay
  end
  return pay
end

local function payload(b)
  return payload_of(storage.f3d, b)
end

-- What later ticks of a round go by, in storage for as long as it lasts: dl and of are the payload's own lists (repeat_drops),
-- pf whether it carries fingerprints, sl whether lanes were read into it, lm the belts whose meta it holds (nil: none).
-- (Its `sent`, `sent_sl` and `msent` are only ever compared with the tick they are written on, which no peer joins within.)
local function round_fields(round, pay)
  round.dl, round.of, round.pf = pay.dl, pay.of, pay.pf ~= nil or nil
  round.sl = #pay.sl > 0 or nil
  round.lm = nil
  for x = 1, #pay.lm, 12 do
    round.lm = round.lm or {}
    round.lm[floor((tonumber(pay.lm[x]) - 1) / LANE_KEYS)] = true
  end
end

function new_payload(id)
  -- (sent: lane key -> the tick its sl went; msent, lane_next: the tick its lm went.)
  -- JSON supports optional fields. Older binary bs frames cannot carry pf.
  local fingerprints = (O.pf_verify ~= false) and (not transport.binary(2) or transport.binary(10))
  return { id = id, lm = {}, sl = {}, qu = {}, sp = {}, pc = {}, pf = fingerprints and {} or nil, dl = {}, of = {}, ew = {}, sh = {}, sx = {}, sent = {}, msent = {} }
end

-- Why lanes are read in full (step 1 of belts-quiet-reads): a group of reads sets read_cause round them, or
-- read_lane is given one; each read counted as M.counts.rw_<cause> (a watched belt's lane) or ru_<cause> (the rest).
-- Module-local: counting only. load: a belt's first load; reload: loaded again; next: its next told again (lane_next);
-- exits: a lane leading out; catch: round a belt built; run: a packed run round an asked lane; tail: the belts after
-- a changed watched belt or a hand's take or put; settle: round one that settled; settled: a watched lane read once it
-- stood; watched: a watched lane that changed; asked: `bre`; ins: a hand's take or put (ins_driven); edge: the edge
-- checks.
local read_cause = "other"
local function set_cause(c)
  local c0 = read_cause
  read_cause = c
  return c0
end

-- (quiet_pc) A belt touched: its drift checks every turn again. rec.qw: the ticks its next drift check may wait
-- (nil: every turn); rec.ql: the tick of its last drift check (nil since the touch); rec.qt: its last turn's tick.
local function wake(rec)
  if rec and (rec.qw or rec.ql) then
    rec.qw, rec.ql = nil, nil
    M.counts.woken = (M.counts.woken or 0) + 1
  end
end

-- Lane-wake helpers for `lane_wake_034`: compute change flags/intervals, coalesce per-tick wakes,
-- and propagate side-scoped downstream wakes without wiping steady pflow on pure `WAKE_FLOW`.
local function compute_wake_change(old_n, old_p1, old_pn, old_tot, old_still, n, p1, pn, total)
  local flags = 0
  local iv_lo, iv_hi = nil, nil
  local op1 = old_p1 or -1
  local opn = old_pn or -1
  local otot = old_tot or 0
  if old_n == 0 and n > 0 then
    flags = WAKE_COUNT + WAKE_NONEMPTY
    if p1 ~= nil and pn ~= nil and p1 >= 0 and pn >= 0 then
      iv_lo, iv_hi = math.min(p1, pn), math.max(p1, pn)
    end
  elseif old_n > 0 and n == 0 then
    flags = WAKE_COUNT + WAKE_SPACE + WAKE_FULL_CLEAR
    if op1 >= 0 and opn >= 0 then
      iv_lo, iv_hi = math.min(op1, opn), math.max(op1, opn)
    end
  elseif old_n == n and otot == total then
    flags = WAKE_FLOW
    local has_pos = op1 >= 0 and opn >= 0 and p1 ~= nil and pn ~= nil and p1 >= 0 and pn >= 0
    local packed_wrap = has_pos and (pn - p1) == (opn - op1) and op1 < 64 and p1 < 64 and (p1 - op1) < 64
        and (old_n == 1 or (opn - op1) == 64 * (old_n - 1))
    if old_still and ((has_pos and (p1 ~= op1 or pn ~= opn))
        or (op1 >= 0 and p1 ~= nil and p1 >= 0 and p1 < op1)
        or (opn >= 0 and pn ~= nil and pn >= 0 and pn < opn)) then
      flags = flags + WAKE_SPACE
    elseif has_pos then
      if (pn - p1) ~= (opn - op1) or ((p1 > op1 or pn > opn) and not packed_wrap) then
        flags = flags + WAKE_SPACE
      end
    end
    if has_pos then
      iv_lo, iv_hi = math.min(op1, p1), math.max(opn, pn)
    end
  else
    flags = WAKE_COUNT
    if n < old_n or total < otot
        or (opn >= 0 and pn ~= nil and pn >= 0 and pn < opn)
        or (old_still and op1 >= 0 and p1 ~= nil and p1 >= 0 and p1 < op1) then
      flags = flags + WAKE_SPACE
    end
    if op1 >= 0 and opn >= 0 and p1 ~= nil and pn ~= nil and p1 >= 0 and pn >= 0 then
      iv_lo, iv_hi = math.min(op1, p1), math.max(opn, pn)
    end
  end
  return flags, iv_lo, iv_hi
end

local function ensure_wake_tab(b, now)
  local wt = wake_seen[b]
  if not wt then
    wt = { tick = now, f = {}, lo = {}, hi = {}, keys = {}, uf = {}, us = {}, ur = {}, u = {}, units = {} }
    wake_seen[b] = wt
    return wt
  end
  if wt.tick ~= now then
    for idx = 1, #wt.keys do
      local k = wt.keys[idx]
      wt.f[k] = nil
      wt.lo[k] = nil
      wt.hi[k] = nil
      wt.keys[idx] = nil
    end
    for idx = 1, #wt.units do
      local uu = wt.units[idx]
      wt.uf[uu] = nil
      wt.us[uu] = nil
      wt.ur[uu] = nil
      wt.u[uu] = nil
      wt.units[idx] = nil
    end
    wt.tick = now
  end
  return wt
end

local function record_wake_summary(b, unit, lane_i, flags, reason)
  if not (b and unit) then
    return
  end
  local now = game and game.tick or 0
  local wt = ensure_wake_tab(b, now)
  if wt.uf[unit] == nil then
    wt.units[#wt.units + 1] = unit
    wt.uf[unit] = flags
    wt.ur[unit] = reason
  else
    wt.uf[unit] = bor(wt.uf[unit], flags)
    if wt.ur[unit] ~= reason then
      wt.ur[unit] = nil
    end
  end
  local sb
  if lane_i ~= nil then
    sb = ((lane_i - 1) % 2 == 0) and 1 or 2
  else
    sb = 3
  end
  wt.us[unit] = bor(wt.us[unit] or 0, sb)
end

local function emit_wake_belt(b, unit, lane_i, flags, reason, iv_lo, iv_hi)
  if not (b and unit) then
    return
  end
  if not wake034() then
    if H and H.anchor and H.anchor.wake_belt then
      H.anchor.wake_belt(b, unit)
    end
    return
  end
  local fl = flags or WAKE_ALL
  local lo = (iv_lo ~= nil and iv_hi ~= nil) and iv_lo or nil
  local hi = (iv_lo ~= nil and iv_hi ~= nil) and iv_hi or nil
  record_wake_summary(b, unit, lane_i, fl, reason)
  if not (H and H.anchor and H.anchor.wake_belt) then
    return
  end
  local now = game and game.tick or 0
  local wt = ensure_wake_tab(b, now)
  local broad_k = unit * (LANE_KEYS + 1)
  local bf = wt.f[broad_k]
  if bf ~= nil and band(bf, fl) == fl
      and (wt.lo[broad_k] == -1 or (lo ~= nil and lo >= wt.lo[broad_k] and hi <= wt.hi[broad_k])) then
    note_c1("wake_coalesced", 1)
    return
  end
  local k = broad_k + (lane_i or 0)
  local pf = wt.f[k]
  if pf ~= nil then
    local plo, phi = wt.lo[k], wt.hi[k]
    local iv_covered = (plo == -1) or (lo ~= nil and lo >= plo and hi <= phi)
    if band(pf, fl) == fl and iv_covered then
      note_c1("wake_coalesced", 1)
      return
    end
    fl = bor(pf, fl)
    if plo == -1 or lo == nil then
      lo, hi = nil, nil
    else
      lo = math.min(plo, lo)
      hi = math.max(phi, hi)
    end
  else
    wt.keys[#wt.keys + 1] = k
  end
  wt.f[k] = fl
  wt.lo[k] = lo or -1
  wt.hi[k] = hi or -1
  wt.u[unit] = true
  H.anchor.wake_belt(b, unit, lane_i, fl, reason, lo, hi)
end

local function splitter_half_pos(rec, side)
  local x, y = rec[2], rec[3]
  if type(x) ~= "number" or type(y) ~= "number" then
    return nil, nil
  end
  local d = rec[25] or (rec[1] and rec[1].valid and rec[1].direction)
  local off = (side == 0) and -0.5 or 0.5
  if d == 0 then
    return x + off, y
  elseif d == 4 then
    return x, y + off
  elseif d == 8 then
    return x - off, y
  elseif d == 12 then
    return x, y - off
  end
  return nil, nil
end

local function splitter_side_for_point(sx, sy, r)
  if sx == nil or sy == nil or not r then
    return nil
  end
  local rx, ry = r[2], r[3]
  if type(rx) ~= "number" or type(ry) ~= "number" then
    return nil
  end
  local d = r[25] or (r[1] and r[1].valid and r[1].direction)
  local proj = nil
  if d == 0 then
    proj = sx - rx
  elseif d == 4 then
    proj = sy - ry
  elseif d == 8 then
    proj = rx - sx
  elseif d == 12 then
    proj = ry - sy
  end
  if proj == nil then
    return nil
  end
  if proj < -0.1 then
    return 0
  elseif proj > 0.1 then
    return 1
  end
  return nil
end

local function wake_next_side(rec, r, only_side, u)
  local rt = r[14]
  local st = rec[14]
  if st == "splitter" then
    local per = rec[15]
    if only_side ~= nil then
      local other = 1 - only_side
      local same_half = not per or per[5 + only_side] == u or per[7 + only_side] == u
      local other_half = per ~= nil and (per[5 + other] == u or per[7 + other] == u)
      if not same_half and not other_half then
        return nil, false
      end
      if rt == "splitter" then
        if same_half and other_half then
          return nil, true
        end
        local hx, hy = splitter_half_pos(rec, same_half and only_side or other)
        return splitter_side_for_point(hx, hy, r), true
      elseif rt == "lane-splitter" then
        return 0, true
      end
      return nil, true
    end
    if rt == "splitter" and per then
      local s0 = per[5] == u or per[7] == u
      local s1 = per[6] == u or per[8] == u
      if s0 and not s1 then
        local hx, hy = splitter_half_pos(rec, 0)
        return splitter_side_for_point(hx, hy, r), true
      elseif s1 and not s0 then
        local hx, hy = splitter_half_pos(rec, 1)
        return splitter_side_for_point(hx, hy, r), true
      end
    elseif rt == "lane-splitter" then
      return 0, true
    end
    return nil, true
  elseif st == "lane-splitter" then
    if rt == "splitter" then
      return splitter_side_for_point(rec[2], rec[3], r), true
    elseif rt == "lane-splitter" then
      return 0, true
    end
    return nil, true
  end
  if rt == "splitter" then
    return splitter_side_for_point(rec[2], rec[3], r), true
  elseif rt == "lane-splitter" then
    return 0, true
  end
  if only_side == nil then
    return nil, true
  end
  local cur_dir = rec[25] or (rec[1] and rec[1].valid and rec[1].direction)
  return next_catch_side(rec, r, cur_dir, false, only_side, u, true), true
end

local function splitter_flow_conflicts(b, u, sp_side, r)
  local a, z = sp_side or 0, sp_side or (r[14] == "lane-splitter" and 0 or 1)
  local pf = b.pflow
  if pf then
    for s_idx = a, z do
      local s = pf[u * 2 + s_idx]
      if s and (s.st == 1 or s.st == 2 or s.st == 3) then
        return true
      end
    end
  end
  local sq = r.sq
  if sq then
    for s_idx = a, z do
      local s = sq[s_idx + 1]
      if s and s.st ~= nil and s.st >= 1 and s.st <= 6 then
        return true
      end
    end
  end
  return false
end

-- The belts a belt feeds, `depth` on (a watched belt's tails' reach): woken.
local function wake_after(b, unit, depth, only_side, wake_flags, reason)
  local rec = b.belts[unit]
  if not rec or depth <= 0 then
    return
  end
  if not wake034() then
    for _, u in ipairs(rec[7] or EMPTY_T) do
      local r = b.belts[u]
      if r then
        if O.quiet_pc and (not b.wset[u] or (O.drift_ins_quiet and ins_driven() and r[16])) then
          wake(r)
        end
        if H.splitq and H.splitq.wake_side and (r[14] == "splitter" or r[14] == "lane-splitter") then
          mark_sp_wake(b, u)
          H.splitq.wake_side(b, u, nil, nil, "edge")
        end
        if H.pflow and (r[14] == "splitter" or r[14] == "lane-splitter") then
          H.pflow.invalidate(b, u, nil, "edge", true)
        end
      end
      wake_after(b, u, depth - 1)
    end
    return
  end
  if wake_flags == nil then
    local now = game and game.tick or 0
    local cur_of = M and M.counts and (M.counts.of or 0) or 0
    if cur_of ~= wake_after_last_of then
      wake_after_last_of = cur_of
      wake_flags = WAKE_ALL
      reason = reason or "circuit"
    elseif topo_bump_t == now and topo_bump_tick[unit] == now then
      wake_flags = WAKE_ALL
      reason = reason or "meta"
    else
      local wt = wake_seen[b]
      if wt and wt.tick == now and wt.uf[unit] ~= nil then
        wake_flags = wt.uf[unit]
        if only_side == nil and (wt.us[unit] == 1 or wt.us[unit] == 2) then
          only_side = wt.us[unit] - 1
        end
        reason = reason or wt.ur[unit] or "edge"
      else
        wake_flags = WAKE_ALL
        reason = reason or "edge"
      end
    end
  end
  local is_force_reason = reason == "circuit" or reason == "config" or reason == "meta" or reason == "build" or reason == "drop"
      or reason == "take" or reason == "put" or reason == "mine" or reason == "ins" or reason == "bre" or reason == "wake"
  local is_flow_only = wake_flags == WAKE_FLOW and not is_force_reason
  for _, u in ipairs(rec[7] or EMPTY_T) do
    local r = b.belts[u]
    if r then
      local next_side, feeds_u = wake_next_side(rec, r, only_side, u)
      if feeds_u then
        if O.quiet_pc and (not b.wset[u] or (O.drift_ins_quiet and ins_driven() and r[16])) then
          wake(r)
        end
        if r[14] == "splitter" or r[14] == "lane-splitter" then
          local sp_side = (r[14] == "lane-splitter") and (next_side ~= nil and 0 or nil) or next_side
          if is_flow_only and not splitter_flow_conflicts(b, u, sp_side, r) then
            if H.pflow and H.pflow.on and H.pflow.on() then
              note_c1("wake_flow_filtered", 1)
            end
          else
            mark_sp_wake(b, u)
            local sq_why = (reason == "circuit" or reason == "config") and reason or "edge"
            if H.splitq and H.splitq.wake_side then
              H.splitq.wake_side(b, u, sp_side, nil, sq_why)
            end
            local pf_why = (reason == "config") and "config" or "edge"
            if H.pflow then
              H.pflow.invalidate(b, u, sp_side, pf_why, true)
            end
          end
        end
        if depth > 1 then
          wake_after(b, u, depth - 1, next_side, wake_flags, reason)
        end
      end
    end
  end
end

-- (quiet_pc, drop_put) A belt an item was put on that no event of the belt simulation's sees (Z, from Zenith or a
-- player in the game window: ui_actions.lua): its drift checks every turn again at once, not after the wait it had
-- grown (up to quiet_pc_max ticks). From a command or an event: storage only.
local function wake_unit(unit)
  local b = storage.f3d and storage.f3d.bs
  if b and b.belts and unit then
    wake(b.belts[unit])
    if H.splitq and H.splitq.wake_side then
      H.splitq.wake_side(b, unit, nil, nil, "wake")
    end
    if H.pflow then
      H.pflow.invalidate(b, unit, nil, "wake", true)
    end
    if H.group_sum and H.group_sum.hrun_wake_unit then
      H.group_sum.hrun_wake_unit(b, unit, "wake")
    end
  end
end

-- Bounded upstream wake for backpressure propagation to affected upstream splitters.
local wu_vis = {}
local wu_vis_list = {}
local wu_q_u = {}
local wu_q_d = {}
local wu_q_s = {}
local wu_ups = {}

local function wake_upstream(b, unit, max_depth, lane_side, wake_kind)
  local start_rec = b and b.belts and unit and b.belts[unit]
  if not (start_rec and start_rec[8] and #start_rec[8] > 0) then
    return
  end
  local pflow_on = H.pflow and H.pflow.on and H.pflow.on() and b.pflow ~= nil
  local splitq_on = H.splitq and H.splitq.on and H.splitq.on()
  if not pflow_on and not splitq_on then
    return
  end
  local max_d = max_depth or 4
  wu_vis[unit] = true
  local visited_n = 1
  wu_vis_list[1] = unit
  local head, qn = 1, 1
  wu_q_u[1], wu_q_d[1], wu_q_s[1] = unit, 0, lane_side
  local capped = false
  while head <= qn and not capped do
    local cur, depth, cur_side = wu_q_u[head], wu_q_d[head], wu_q_s[head]
    head = head + 1
    if depth < max_d then
      local cur_rec = b.belts[cur]
      local ins_list = cur_rec and cur_rec[8]
      local upn = ins_list and #ins_list or 0
      if upn > 0 then
        local cur_dir = cur_rec[25] or (cur_rec[1] and cur_rec[1].valid and cur_rec[1].direction) or nil
        local cur_sp = cur_rec[14] == "splitter" or cur_rec[14] == "lane-splitter"
        local cur_shape = cur_rec[26]
        if cur_shape == nil and not cur_sp and cur_rec[14] == "transport-belt" and cur_rec[1] and cur_rec[1].valid then
          local ok_s, sh = pcall(FN.belt_shape, cur_rec[1])
          cur_shape = ok_s and sh or false
          cur_rec[26] = cur_shape
        end
        for idx = 1, upn do
          wu_ups[idx] = ins_list[idx]
        end
        for idx = #wu_ups, upn + 1, -1 do
          wu_ups[idx] = nil
        end
        if upn > 1 then
          table.sort(wu_ups)
        end
        for idx = 1, upn do
          local u = wu_ups[idx]
          if not wu_vis[u] then
            if visited_n >= 24 then
              capped = true
              break
            end
            local ur = b.belts[u]
            if ur then
              wu_vis[u] = true
              visited_n = visited_n + 1
              wu_vis_list[visited_n] = u
              if prof034_on() then
                note_c1("wake_up_hops", 1)
              end
              local ut = ur[14]
              local is_sp = ut == "splitter" or ut == "lane-splitter"
              local next_side = nil
              if is_sp then
                local sp_side = nil
                if ut == "lane-splitter" then
                  sp_side = 0
                else
                  local per = ur[15]
                  local s0 = per and (per[5] == cur or per[7] == cur)
                  local s1 = per and (per[6] == cur or per[8] == cur)
                  if s0 and not s1 then
                    sp_side = 0
                  elseif s1 and not s0 then
                    sp_side = 1
                  elseif s0 and s1 and cur_side ~= nil then
                    local u_dir = ur[25] or (ur[1] and ur[1].valid and ur[1].direction) or nil
                    if u_dir ~= nil and cur_dir ~= nil then
                      if u_dir == cur_dir then
                        sp_side = cur_side
                      elseif not cur_sp and (
                          (cur_shape == "right" and (cur_dir - u_dir) % 16 == 4)
                          or (cur_shape == "left" and (u_dir - cur_dir) % 16 == 4)) then
                        sp_side = cur_side
                      end
                    end
                  end
                end
                if pflow_on then
                  if H.pflow.wake_side then
                    H.pflow.wake_side(b, u, sp_side, "downstream", wake_kind)
                  elseif H.pflow.invalidate then
                    H.pflow.invalidate(b, u, sp_side, "downstream", true)
                  end
                end
                if splitq_on and H.splitq.wake_side then
                  mark_sp_wake(b, u)
                  H.splitq.wake_side(b, u, sp_side, nil, "downstream")
                end
                ur[13] = nil
                next_side = nil
              elseif cur_side ~= nil and not cur_sp then
                local u_dir = ur[25] or (ur[1] and ur[1].valid and ur[1].direction) or nil
                if u_dir ~= nil and cur_dir ~= nil then
                  if u_dir == cur_dir then
                    next_side = cur_side
                  elseif cur_shape == "right" and (cur_dir - u_dir) % 16 == 4 then
                    next_side = cur_side
                  elseif cur_shape == "left" and (u_dir - cur_dir) % 16 == 4 then
                    next_side = cur_side
                  end
                end
              end
              qn = qn + 1
              wu_q_u[qn], wu_q_d[qn], wu_q_s[qn] = u, depth + 1, next_side
            end
          end
        end
      end
    end
  end
  for vi = 1, visited_n do
    wu_vis[wu_vis_list[vi]] = nil
    wu_vis_list[vi] = nil
  end
  for qi = 1, qn do
    wu_q_u[qi], wu_q_d[qi], wu_q_s[qi] = nil, nil, nil
  end
end


-- What an error in the middle of a read left in the marks above: gone before the next tick's work, as on a peer that
-- joined since, which has none (M.tick calls it first).
local function clear_marks()
  read_cause = "other"
  wake_after_last_of = M.counts.of or 0
  for i = #wu_vis_list, 1, -1 do
    wu_vis[wu_vis_list[i]] = nil
    wu_vis_list[i] = nil
  end
end

-- (split_quiet) A splitter removed: its last-set tick is forgotten (belt_sim_splitq.lua).
tracker.remove_listeners[#tracker.remove_listeners + 1] = function(entity)
  if H.splitq and (entity.type == "splitter" or entity.type == "lane-splitter") then
    H.splitq.removed(entity.unit_number)
  end
  if H.pflow and (entity.type == "splitter" or entity.type == "lane-splitter") then
    local s = storage.f3d
    if s and s.bs then
      H.pflow.removed(s.bs, entity.unit_number)
    end
  end
end

-- (quiet_pc) A splitter set again (its filter, its priorities): the belts after it woken, as a watched belt's tails.
-- (Its lanes change at once in the game; a put or take's tails reach as far.)
tracker.configure_listeners[#tracker.configure_listeners + 1] = function(entity)
  local s = storage.f3d
  local b = s and s.bs
  local u = entity.unit_number
  -- (split_quiet: every client's settled sides of it are taught again, belt_sim_splitq.lua.)
  if u and (entity.type == "splitter" or entity.type == "lane-splitter") and H.splitq then
    H.splitq.configured(u)
    if b then
      mark_sp_wake(b, u)
      H.splitq.wake_side(b, u, nil, nil, "set")
    end
  end
  if b and u and (entity.type == "splitter" or entity.type == "lane-splitter") and H.pflow then
    H.pflow.invalidate(b, u, nil, "config", true)
  end
  if b and u and O.det_split then
    bump_belt_topo(b, u, true)
  end
  if b and b.belts and u and b.belts[u] and (entity.type == "splitter" or entity.type == "lane-splitter") then
    if wake034() then
      wake_after(b, u, 2, nil, WAKE_ALL, "config")
    else
      wake_after(b, u, 2)
    end
    if perf.on("splitter_fix") then
      local rec = b.belts[u]
      rec[19] = true
      if not rec[18] then
        local cok, behavior = pcall(FN.cb, entity)
        if cok and behavior then
          rec[18] = behavior
        end
      end
      b.wake[u] = true
      if b.wake_side then b.wake_side[u] = nil end
    end
  end
  if H.cert and u and H.cert.on(b) and (entity.type == "splitter" or entity.type == "lane-splitter") then
    H.cert.on_configured(b, u)
  end
  if b and H.anchor and u and (entity.type == "assembling-machine" or entity.type == "furnace") then
    H.anchor.on_touched(b, u)
  end
  if b and b.belts and u and b.belts[u] and entity.type == "linked-belt" then
    for i = 1, LANE_KEYS do
      meta_cache[u * LANE_KEYS + i] = nil
    end
    clear_tick_dc(u)
    b.reload[#b.reload + 1] = u
    b.wver = (b.wver or 0) + 1
  end
end

local EMPTY_LANE = {}
-- Reads lane i of a belt in full (and its meta with `meta`): its record in storage, what is sent
-- into `p`. Returns the units it cost.
-- A watch that just compared this lane's IDs can pass that same call's detailed items.
local function read_lane(b, belt, unit, i, lines, meta, p, n, p1, pn, total, why, items)
  local line = lines[i]
  local f = H.fns(lines, i)
  local key = unit * LANE_KEYS + i
  local now = game.tick
  local cause = why or read_cause
  local dedup_on = O.det_split and O.det_fullread_opt and O.det_dedup_reads
  local rec = b.lanes[key]
  local pulse_forced = false
  if pn == -2 then
    local ph = pulse_hit[key]
    if ph and ph.t == now then
      items = ph.items
      pn = ph.pn
      pulse_forced = true
      pulse_hit[key] = nil
    else
      n, pn = nil, nil
    end
  end
  if dedup_on and p then
    p.sent_sl = p.sent_sl or {}
    if pulse_forced then
      p.sent_sl[key] = nil
    else
      local meta_ok = not meta or (rec and rec._meta_t == now and cause ~= "next" and cause ~= "meta"
        and rec[16] == lane_out(b, b.belts and b.belts[unit], unit, i, belt))
      if rec and rec[5] == now and p.sent_sl[key] == now and meta_ok then
        if not n then
          n, p1, pn, total = check_line(line, f)
        end
        if n == (rec[1] or 0) and p1 == (rec[2] or -1) and pn == (rec[3] or -1) and total == (rec[4] or 0) then
          M.counts.det_dup_suppressed = (M.counts.det_dup_suppressed or 0) + 1
          if H.viewer_dup then H.viewer_dup(key, cause) end
          return 0
        end
        p.sent_sl[key] = nil
      end
    end
  end
  local used_dc = false
  if not n then
    -- A fresh full read already needs all positions. Using its two ends saves a pair
    -- of get_item_position calls (and their world-coordinate tables) per packed lane.
    if f and p and (dedup_on and p.sent_sl[key] or p.sent[key]) ~= now then
      n = #line
      if n == 0 then
        items, p1, pn, total = EMPTY_LANE, -1, -1, 0
      else
        items = O.dc_lean and dc_quick(key, unit, line, f) or get_dc(key, line, f, cause, b)
        used_dc = true
        if #items == n then
          p1, pn, total = fixed(items[1].position), fixed(items[n].position), f[1]()
        else
          n, p1, pn, total = check_line(line, f)
        end
      end
    else
      n, p1, pn, total = check_line(line, f)
    end
  end
  if not rec then
    rec = {}
    b.lanes[key] = rec
  end
  local had_rec = rec[1] ~= nil
  local old_n, old_p1, old_pn, old_tot = rec[1], rec[2], rec[3], rec[4]
  local old_still = (rec[7] or 0) >= 1
  local id_changed = items ~= nil and n > 0 and rec[10] ~= nil and items[1] ~= nil
      and (items[1].unique_id ~= rec[10] or (items[n] ~= nil and rec[11] ~= nil and items[n].unique_id ~= rec[11]))
  local state_changed = pulse_forced or id_changed or not had_rec or old_n ~= n or old_p1 ~= p1 or old_pn ~= pn or old_tot ~= total
  local prev_read = rec[5] == now and old_n == n and old_p1 == p1 and old_pn == pn and old_tot == total and (n == 0 or rec[10] ~= nil)
  if had_rec and state_changed then
    if not pulse_forced then
      mark_sp_wake(b, unit)
    end
    if wake034() then
      if id_changed or pulse_forced then
        emit_wake_belt(b, unit, i, WAKE_ALL, cause)
      else
        local fl, lo, hi = compute_wake_change(old_n, old_p1, old_pn, old_tot, old_still, n, p1, pn, total)
        emit_wake_belt(b, unit, i, fl, cause, lo, hi)
      end
    elseif H.anchor then
      H.anchor.wake_belt(b, unit)
    end
  end
  -- rec: {count, front, back, items, tick read in full, tick checked, checks unchanged in a row}
  -- rec: ..., [8] changed since it was last sent settled (watch_lane), [9] its length (1/256), [10]
  -- and [11] the front and back items' unique ids
  -- (lane_wake_034) An unchanged lane keeps its quiet streak, except on an inserter-driven read: a take or put
  -- restarts it as legacy did, or the lane stays quiet through its ins_window and changes in it go unsent.
  local preserve_unchanged = wake034() and not state_changed and cause ~= "ins"
  if preserve_unchanged then
    rec[1], rec[2], rec[3], rec[4], rec[5], rec[6] = n, p1, pn, total, now, now
  else
    rec[1], rec[2], rec[3], rec[4], rec[5], rec[6], rec[7] = n, p1, pn, total, now, now, 0
    -- rec[14]: the client's last read of it is the lane as it is (hold_inputs).
    rec[14] = true
  end
  local br = b.belts[unit]
  if O.det_split then
    rec._topo = cur_topo_of(b, br)
  end
  if br and not preserve_unchanged then
    br[13] = nil
    -- (quiet_pc: read in full, touched.)
    wake(br)
  end
  local ck = b.wset[unit] and (RW_KEY[cause] or ("rw_" .. cause)) or (RU_KEY[cause] or ("ru_" .. cause))
  M.counts[ck] = (M.counts[ck] or 0) + 1
  if write.bytes.on then
    write.count_read(ck)
  end
  if not rec[9] then
    rec[9] = fixed(line_len(lines, i))
  end
  M.counts.read = M.counts.read + 1
  local units = H.CHECK_UNITS + n * H.ITEM_UNITS
  if meta then
    units = units + H.META_UNITS
    M.counts.meta = M.counts.meta + 1
    if dedup_on then
      rec._meta_t = now
    end
    local edge = lane_out(b, br, unit, i, belt)
    local changed = rec[16] ~= edge
    rec[16] = edge
    -- (grp: the lane's ends and edges again, its group formed again at the tick's step: belt_sim_group.lua.)
    local grp = b.grp ~= nil
    if grp then
      H.group.meta(b, belt, unit, i, line)
    end
    local meta_not_sent = (dedup_on and p and p.sent_sl[key] ~= now) or (not dedup_on and p and p.sent[key] ~= now)
    if p and (meta_not_sent or (why == "meta" and p.msent[key] ~= now) or (O.lane_next and (p.msent[key] ~= now or changed))) then
      p.msent[key] = now
      write_meta(p.lm, belt, unit, i, line, lines.v, edge)
      local rd = b.round
      if rd then
        local lm = rd.lm
        if not lm then
          lm = {}
          rd.lm = lm
        end
        lm[unit] = true
      end
      if grp then
        H.group.sent(p, key)
      end
    end
  end
  if H.mark then H.mark(key, "read_" .. cause, n) end
  -- (A lane is sent once a tick: read again on a later tick of the same update, it goes again, the
  -- client applying each at its own tick.)
  -- rec[17]: normal non-spoiling single item kind id (false when mixed/spoiling/non-normal/empty).
  -- rec[18]: uniform stack size 1..4 for homogeneous single-kind non-spoiling lanes (false otherwise).
  local sl_not_sent = p and ((dedup_on and p.sent_sl[key] ~= now) or (not dedup_on and p.sent[key] ~= now))
  if sl_not_sent then
    p.sent[key] = now
    rec[14] = true
    if dedup_on then
      p.sent_sl[key] = now
      M.counts.det_sl_sent = (M.counts.det_sl_sent or 0) + 1
    end
    local sl = p.sl
    if b.round then
      b.round.sl = true
    end
    local m = #sl
    local at = m + 3
    -- (The count stays a number: emit walks the list by it.)
    sl[m + 1], sl[m + 2], sl[m + 3] = S(key), S(now), n
    m = at
    local qu, sp = p.qu, p.sp
    local contents
    if dedup_on and n == 0 then
      contents = EMPTY_LANE
    else
      if not items then
        used_dc = true
      end
      contents = items or O.dc_lean and dc_quick(key, unit, line, f) or get_dc(key, line, f, cause, b)
    end
    if items and n > 0 then
      used_dc = true
    end
    rec[10] = contents[1] and contents[1].unique_id or nil
    rec[11] = contents[#contents] and contents[#contents].unique_id or nil
    local kind = false
    local one_id, plain
    if n >= 1 then
      one_id, plain = line_kinds(line, f)
    end
    if plain ~= nil then
      kind = total == n and one_id or false
    elseif dedup_on and n == 1 and contents[1] then
      if total == 1 then
        local st1 = contents[1].stack
        if st1 and st1.valid_for_read then
          local okq, qn = pcall(get_stack_quality, st1)
          if not okq or qn == nil or qn == "normal" then
            kind = registry.item_id(st1.name) or false
          end
        end
      end
    else
      kind = n >= 1 and total == n and one_kind(line, f) or false
    end
    if kind then
      local kn = registry.item_name(kind)
      if kn and spoilage.spoils(kn) then
        kind = false
      end
    end
    if kind then
      rec[17], rec[18] = kind, 1
      local one = S(kind)
      local single = S(1)
      for _, item in pairs(contents) do
        sl[m + 1], sl[m + 2], sl[m + 3], sl[m + 4] = S(item.unique_id), one, S(fixed(item.position)), single
        m = m + 4
      end
    else
      local same_id, same_stack = nil, nil
      for _, item in pairs(contents) do
        local st = item.stack
        local c = st.count
        local id = one_id or registry.item_id(st.name)
        sl[m + 1], sl[m + 2], sl[m + 3], sl[m + 4] = S(item.unique_id), S(id), S(fixed(item.position)), S(c > 4 and 4 or c)
        m = m + 4
        local q = "normal"
        if not plain then
          local okq, qn = pcall(get_stack_quality, st)
          q = (okq and qn) or "normal"
        end
        local special = false
        if q ~= "normal" then
          qu[#qu + 1] = S(item.unique_id)
          qu[#qu + 1] = q
          special = true
        end
        if sp and spoilage.spoils(one_id and registry.item_name(one_id) or st.name) then
          local oksp, spt = pcall(FN.spoil_tick, st)
          if oksp and type(spt) == "number" and spt > 0 then
            sp[#sp + 1] = S(item.unique_id)
            sp[#sp + 1] = S(spt)
          end
          special = true
        end
        if special then
          same_id = false
          same_stack = false
        else
          if same_id == nil then
            same_id = id
          elseif same_id and same_id ~= id then
            same_id = false
          end
          if same_stack == nil then
            same_stack = (c >= 1 and c <= 4) and c or false
          elseif same_stack and same_stack ~= c then
            same_stack = false
          end
        end
      end
      rec[17] = same_id or false
      rec[18] = (same_id and same_stack) or false
    end
    -- (The count is what was listed: the same as the check's on one tick, but the list is what the
    -- client gets.)
    sl[at] = (m - at) / 4
    -- (put_log, measuring only: belt_sim_putlog.lua.)
    if O.put_log then
      for _, item in pairs(contents) do
        H.putlog.read(item.unique_id, now)
      end
    end
    M.counts.items = M.counts.items + n
  elseif n > 0 and not prev_read then
    if not items then
      used_dc = true
    end
    local contents = items or O.dc_lean and dc_quick(key, unit, line, f) or get_dc(key, line, f, cause, b)
    if items then
      used_dc = true
    end
    rec[10] = contents[1] and contents[1].unique_id or nil
    rec[11] = contents[#contents] and contents[#contents].unique_id or nil
    local kind = false
    local one_id, plain
    if n >= 1 then
      one_id, plain = line_kinds(line, f)
    end
    if plain ~= nil then
      kind = total == n and one_id or false
    elseif dedup_on and n == 1 and contents[1] then
      if total == 1 then
        local st1 = contents[1].stack
        if st1 and st1.valid_for_read then
          local okq, qn = pcall(get_stack_quality, st1)
          if not okq or qn == nil or qn == "normal" then
            kind = registry.item_id(st1.name) or false
          end
        end
      end
    else
      kind = total == n and one_kind(line, f) or false
    end
    if kind then
      local kn = registry.item_name(kind)
      if kn and spoilage.spoils(kn) then
        kind = false
      end
    end
    if kind then
      rec[17], rec[18] = kind, 1
    else
      local same_id, same_stack = nil, nil
      for _, item in pairs(contents) do
        local st = item.stack
        local c = st.count
        local id = one_id or registry.item_id(st.name)
        local q = "normal"
        if not plain then
          local okq, qn = pcall(get_stack_quality, st)
          q = (okq and qn) or "normal"
        end
        if q ~= "normal" or spoilage.spoils(one_id and registry.item_name(one_id) or st.name) then
          same_id, same_stack = false, false
          break
        end
        if same_id == nil then
          same_id = id
        elseif same_id and same_id ~= id then
          same_id = false
        end
        if same_stack == nil then
          same_stack = (c >= 1 and c <= 4) and c or false
        elseif same_stack and same_stack ~= c then
          same_stack = false
        end
      end
      rec[17] = same_id or false
      rec[18] = (same_id and same_stack) or false
    end
  elseif n == 0 then
    rec[10], rec[11] = nil, nil
    rec[17], rec[18] = false, false
  end
  if H.viewer_read then
    local gmod = H.grad or grad
    local necessity = gmod.classify_necessity(cause, had_rec and rec or nil, state_changed, false)
    H.viewer_read(key, cause, n, used_dc, necessity, gmod.est_cost_units(n, used_dc))
  end
  return units
end

local freeze_cache = {}
local function can_freeze(name)
  local v = freeze_cache[name]
  if v ~= nil then
    return v
  end
  local ok, e = pcall(FN.heat_e, name)
  v = ok and type(e) == "number" and e > 0 or false
  freeze_cache[name] = v
  return v
end

local heat_tick, heat_surf, heat_val = nil, nil, false
local function requires_heating(surface)
  if not surface then
    return false
  end
  local now = game.tick
  if heat_tick == now and heat_surf == surface then
    return heat_val
  end
  local ok, req = pcall(FN.planet_heat, surface)
  heat_tick, heat_surf, heat_val = now, surface, (ok and req == true or false)
  return heat_val
end

local FROZEN = nil
local function frozen_status()
  if FROZEN == nil then
    local ok, v = pcall(FN.frozen)
    FROZEN = ok and v or false
  end
  return FROZEN
end

local function is_frozen(belt)
  local frz = frozen_status()
  if not frz then
    return false
  end
  local ok, st = pcall(H.get_status, belt)
  return ok and st == frz
end

-- Works out a belt's record: whether it is watched (see the header), whether it has a circuit
-- connection. Returns the record, the units it cost, and for lane_outs the belts it outputs into
-- (belt_neighbours' `outputs`) and an underground entrance's exit's unit number.
local function belt_record(b, belt, unit, x, y, pre)
  local surface = world.surface()
  local t = belt.type
  local rec = { belt, x, y }
  rec[14] = t
  rec[25] = belt.direction
  if t == "transport-belt" then
    local ok_s, sh = pcall(FN.belt_shape, belt)
    rec[26] = ok_s and sh or false
  else
    rec[26] = false
  end
  local units = H.WATCH_UNITS
  local watched = not (t == "transport-belt" or t == "underground-belt")
  -- (rec[16], ins_driven: watched for inserters alone. other: watched for anything else.)
  local ins, other = false, watched
  -- (rec[21], sched: a drop belt only drills put on, nothing else watching it: drl, and nd (watched for anything but a drill).)
  local drl, nd = false, watched
  -- (rec[22], sched_loader: a loader, or a belt watched for the loader next to it alone: lw; ow, watched for anything else.)
  local lw, ow = H.LOADERS[t] or false, watched and not H.LOADERS[t]
  local here, u1 = H.targets_of(b, surface, x, y)
  units = units + u1
  -- rec[11]: inserters or drills use it (1 drop, 2 pickup, 3 the belt behind a pickup belt).
  if here[unit] then
    watched = true
    ow = true
    rec[11] = here[unit]
    rec[12] = true
    -- (A drill's drop belt, or one in a chunk read before drills were told apart: watched, drills send nothing.)
    if here.dv and not (here.d and here.d[unit]) then
      ins = true
      nd = true
    else
      other = true
      if here.iv and here.d and here.d[unit] and not (here.ins and here.ins[unit]) then
        drl = true
      else
        nd = true
      end
    end
  end
  -- rec[7], rec[8]: the unit numbers of the belts it feeds and that feed it (an underground's other
  -- end too).
  local outs, ins = {}, {}
  rec[7], rec[8] = outs, ins
  local partner = nil
  if t == "underground-belt" then
    local uok, other
    if pre and pre.ug_checked then
      uok, other = true, pre.ug or nil
    else
      uok, other = pcall(FN.ug_nb, belt)
    end
    if uok and other and other.valid and other.unit_number then
      local list = (pre and pre.ug_checked or belt.belt_to_ground_type == "input") and outs or ins
      list[#list + 1] = other.unit_number
      partner = other.unit_number
    end
  elseif t == "linked-belt" then
    local uok, other = pcall(FN.linked_nb, belt)
    if uok and other and other.valid and other.unit_number then
      partner = other.unit_number
      if other.surface == surface then
        local list = belt.linked_belt_type == "input" and outs or ins
        list[#list + 1] = partner
      end
    end
  end
  local ok, nb
  if pre and pre.nb ~= nil then
    ok, nb = pre.nb ~= false, pre.nb or nil
  else
    ok, nb = pcall(FN.belt_nb, belt)
  end
  if ok and nb then
    for _, e in pairs(nb.inputs or {}) do
      if e.valid then
        local u = e.unit_number
        if u then
          ins[#ins + 1] = u
        end
        if H.LOADERS[e.type] then
          watched = true
          other = true
          nd = true
          lw = true
          rec[12] = true
        end
      end
    end
    for _, e in pairs(nb.outputs or {}) do
      if e.valid then
        local u = e.unit_number
        if u then
          outs[#outs + 1] = u
        end
        if H.LOADERS[e.type] then
          watched = true
          other = true
          nd = true
          lw = true
          rec[12] = true
        elseif u then
          local is_pickup = false
          local br_out = b.belts[u]
          if br_out then
            is_pickup = br_out[11] == 2
          else
            local q = e.position
            local there, u2 = H.targets_of(b, surface, q.x, q.y)
            units = units + u2
            is_pickup = there[u] == 2
          end
          if is_pickup then
            watched = true  -- the belt behind a pickup belt: hands chase items there
            ins = true
            nd = true
            ow = true
            rec[11] = rec[11] or 3
            rec[12] = true
          end
        end
      end
    end
  end
  local is_split = t == "splitter" or t == "lane-splitter"
  local cok, behavior = pcall(FN.cb, belt)
  if cok and behavior then
    watched = true
    other = true
    nd = true
    ow = true
    if perf.on("splitter_fix") and is_split then
      rec[18] = behavior
    else
      rec[5] = true
    end
    rec[12] = true
  end
  if H.LOADERS[t] then
    rec[12] = true
  end
  rec[4] = watched
  rec[16] = ins and not other or nil
  rec[21] = drl and not nd or nil
  rec[22] = lw and not ow or nil
  rec[27] = lw or nil
  rec[24] = can_freeze(belt.name) or nil
  if O.det_split then
    compute_belt_sig(rec)
  end
  return rec, units, ok and nb and nb.outputs or nil, partner
end

local OFF = nil
local function off_status()
  if OFF == nil then
    local ok, v = pcall(FN.disabled)
    OFF = ok and v or false
  end
  return OFF
end

-- Whether a circuit-connected belt is switched off.
local function is_off(belt)
  local off = off_status()
  if not off then
    return false
  end
  local ok, st = pcall(H.get_status, belt)
  return ok and st == off
end

-- Whether a belt feeds one that isn't loaded (its items leave what is sent: `lm` next -1). (lane_next: whether
-- any of its lanes does, lane_outs'.)
local function leads_out(b, rec)
  local per = O.lane_next and rec[15]
  if per then
    for _, u in pairs(per) do
      if u ~= 0 and not b.belts[u] then
        return true
      end
    end
    return false
  end
  for _, u in ipairs(rec[7]) do
    if not b.belts[u] then
      return true
    end
  end
  return false
end

-- Whether a belt is fed by one that isn't loaded (what comes in from it is news to the client:
-- watched, as the square's outer ring is).
local function leads_in(b, rec)
  for _, u in ipairs(rec[8]) do
    if not b.belts[u] then
      return true
    end
  end
  return false
end

-- Reads a belt's exit lines in full again (no meta). Returns the units.
local function read_exits(b, belt, unit, p)
  local lines = lines_of(belt, unit)
  local units = 0
  for i = 1, #lines do
    if exit_line(belt, i) and b.lanes[unit * LANE_KEYS + i] then
      units = units + read_lane(b, belt, unit, i, lines, false, p, nil, nil, nil, nil, "exits")
    end
  end
  return units
end

-- (lane_next) A loaded belt's lanes whose next leads out otherwise than the client was told (rec[16]; nil: no lm
-- went yet): read again now, with their meta (lm and sl: a lane that leads out now needs its wall, the front the
-- client holds its line at). Payload or not, as storage goes (a peer without one sends nothing of it). `count`: the
-- M.counts field the reads go in (next_sent where a belt came or went, next_fix where a look found it otherwise).
-- Returns the units.
local function next_check(b, unit, p, count)
  local rec = b.belts[unit]
  local per = rec and rec[15]
  if not (O.lane_next and per and rec[1].valid) then
    return 0
  end
  local belt = rec[1]
  local units = 0
  local lines = nil
  -- (A belt a drop listed this tick is a change known: a look coming to it first sends it as next_refresh would.)
  if b.nref[unit] then
    b.nref[unit] = nil
    count = "next_sent"
  end
  -- (Only the lines items leave it by (lane_outs lists them): no other lane's next leads out.)
  local bumped = false
  for i = 1, LANE_KEYS do
    local u = per[i]
    if u ~= nil then
      local lr = b.lanes[unit * LANE_KEYS + i]
      if lr and lr[16] ~= (u ~= 0 and b.belts[u] == nil) then
        lines = lines or lines_of(belt, unit)
        if lines[i] then
          if O.det_split and not bumped then
            bumped = true
            bump_belt_topo(b, unit, false)
          end
          units = units + read_lane(b, belt, unit, i, lines, true, p, nil, nil, nil, nil, "next")
          M.counts[count] = (M.counts[count] or 0) + 1
        end
      end
    end
  end
  rec[23] = nil
  return units
end

-- (lane_next) The belts whose lanes' next may have changed this tick (a belt they feed left: drop_belt), looked at
-- before the tick ends, in the update that says it left. Returns the units.
local function next_refresh(b, p)
  if not next(b.nref) then
    return 0
  end
  local list = {}
  for u in pairs(b.nref) do
    list[#list + 1] = u
  end
  table.sort(list)
  b.nref = {}
  local units = 0
  for _, u in ipairs(list) do
    units = units + next_check(b, u, p, "next_sent")
  end
  return units
end

-- Reads a loaded belt's lanes in full again (those not read this tick), and those of the belts it
-- leads into while what came in at its back up to `dt` ticks ago can have got that far (at most
-- CATCH_DEPTH belts on). Returns the units.
-- A changed watched belt's tail: at most this many belts on (the client's carrying on from an item's
-- last read is a few ticks; a long tail through splitters cost more than it fixed).
next_catch_side = function(rec, rw, cur_dir, cur_sp, base_side, u, tail_opt)
  if base_side == nil or not rw then
    return nil
  end
  local wake_on = wake034()
  if cur_sp then
    local per = rec[15]
    if not per then
      return nil
    end
    local match_out = (rec[14] == "lane-splitter" and (per[3] == u or per[4] == u))
      or (per[5 + base_side] == u or per[7 + base_side] == u)
    if not match_out then
      return nil
    end
    if wake_on then
      if rw[14] == "splitter" then
        if rec[14] == "splitter" then
          local hx, hy = splitter_half_pos(rec, base_side)
          return splitter_side_for_point(hx, hy, rw)
        end
        return splitter_side_for_point(rec[2], rec[3], rw)
      elseif rw[14] == "lane-splitter" then
        return 0
      elseif rec[14] == "splitter" then
        -- A splitter half outputs onto both lanes of a 1x1 belt.
        return nil
      end
    end
    local rw_dir = rw[25] or (rw[1].valid and rw[1].direction)
    return (rw_dir == cur_dir) and base_side or nil
  end
  local rw_dir = rw[25] or (rw[1].valid and rw[1].direction)
  if rw[14] == "splitter" or rw[14] == "lane-splitter" then
    if wake_on then
      if rw[14] == "lane-splitter" then
        return 0
      end
      return splitter_side_for_point(rec[2], rec[3], rw)
    end
    return (rw_dir == cur_dir) and base_side or nil
  end
  if rw_dir == cur_dir then
    return base_side
  end
  if (tail_opt or wake_on) and rw[14] == "transport-belt" and rw[1].valid then
    local sh = rw[26]
    if sh == nil then
      local ok_s, s = pcall(FN.belt_shape, rw[1])
      sh = ok_s and s or false
      rw[26] = sh
    end
    if sh and ((sh == "right" and (rw_dir - cur_dir) % 16 == 4) or (sh == "left" and (cur_dir - rw_dir) % 16 == 4)) then
      return base_side
    end
  end
  return nil
end

local function catch_up_fn(b, unit, dt, p, depth, only_side, force, seen, allow_tail_opt)
  if not force and H.cert and H.cert.on(b) then
    return 0
  end
  local rec = b.belts[unit]
  if not (rec and rec[1].valid) or depth > H.CATCH_DEPTH then
    return 0
  end
  local wake_on = wake034()
  local opt_allowed
  if wake_on then
    if allow_tail_opt ~= nil then
      opt_allowed = allow_tail_opt == true
    else
      opt_allowed = read_cause ~= "catch"
    end
  else
    opt_allowed = not force
  end
  local tail_opt = opt_allowed and O.det_split and O.det_fullread_opt and O.det_tail_opt
  seen = seen or {}
  local sk = unit * 4 + (only_side or 2)
  if seen[sk] or seen[unit * 4 + 2] then
    return 0
  end
  local max_visits = H.CATCH_MAX_VISITS or 64
  if (seen._visits or 0) >= max_visits then
    mark_wake_side(b, unit, only_side)
    return 0
  end
  seen._visits = (seen._visits or 0) + 1
  seen[sk] = true
  if only_side == nil then
    seen[unit * 4] = true
    seen[unit * 4 + 1] = true
  end
  local belt = rec[1]
  local lines = lines_of(belt, unit)
  local now = game.tick
  local units, cross = 0, math.huge
  local any_diverged, any_checked = false, false
  local div_side = false
  local cur_topo = O.det_split and cur_topo_of(b, rec) or nil
  local gmod = H.grad or grad
  for i = 1, #lines do
    local side_match = only_side == nil or (wake_on and lines.input > 0) or ((i - 1) % 2) == only_side
    if side_match then
      local key = unit * LANE_KEYS + i
      local lr = b.lanes[key]
      if tail_opt and not lr then
        any_diverged = true
        mark_wake_side(b, unit, only_side)
      elseif lr and lr[5] ~= now then
        if tail_opt then
          any_checked = true
          local f = H.fns(lines, i)
          local n, p1, pn, total = check_line(lines[i], f)
          units = units + H.CHECK_UNITS
          local proven = false
          if lr._topo == cur_topo then
            local matched = gmod.predict_packed_match(lr, n, p1, pn, total, lines.v, now - (lr[6] or now), lr[9], cur_topo, false)
            if matched then
              if n == 0 and total == 0 and (lr[1] or 0) == 0 then
                proven = true
              elseif n > 0 and type(lr[17]) == "number" and lr[17] > 0 and type(lr[18]) == "number" and lr[18] > 0 and total == n * lr[18] then
                local ok3, f_name, f_cnt, b_name, b_cnt, uni = gmod.probe_l3_ends(lines[i], n, true, f, total)
                if ok3 and registry.item_id(f_name) == lr[17] and f_cnt == lr[18] and registry.item_id(b_name) == lr[17] and b_cnt == lr[18] then
                  if n <= 2 or uni == lr[17] or gmod.verify_uniform_kind(lines[i], f, lr[17]) then
                    proven = true
                  end
                end
              end
            end
          end
          if proven then
            if n > 0 then
              lr[2], lr[3], lr[6] = p1, pn, now
            else
              lr[6] = now
            end
            M.counts.det_reads_avoided = (M.counts.det_reads_avoided or 0) + 1
            if H.viewer_avoid then H.viewer_avoid(key, read_cause, n) end
          else
            any_diverged = true
            local s = (i - 1) % 2
            if div_side == false then
              div_side = s
            elseif div_side ~= s then
              div_side = nil
            end
            units = units + read_lane(b, belt, unit, i, lines, false, p, n, p1, pn, total)
          end
        else
          units = units + read_lane(b, belt, unit, i, lines, false, p)
        end
      end
      if wake_on and lines.v > 0 then
        cross = math.min(cross, floor(line_len(lines, i) * 256 / lines.v))
      end
    end
    if not wake_on and lines.v > 0 then
      cross = math.min(cross, floor(line_len(lines, i) * 256 / lines.v))
    end
  end
  if wake_on and cross == math.huge and lines.v > 0 then
    for i = 1, #lines do
      cross = math.min(cross, floor(line_len(lines, i) * 256 / lines.v))
    end
  end
  seen._units = (seen._units or 0) + units
  if tail_opt and any_checked and not any_diverged then
    return units
  end
  if dt > cross then
    local cur_dir = rec[25] or belt.direction
    local cur_sp = rec[14] == "splitter" or rec[14] == "lane-splitter"
    local base_side = only_side
    if tail_opt and base_side == nil and any_checked and div_side ~= false and not cur_sp then
      base_side = div_side
    end
    local check_budget = read_cause == "tail"
    local r = check_budget and b.round or nil
    local outs = rec[7] or EMPTY_T
    for oi = 1, #outs do
      local u = outs[oi]
      if (seen._visits or 0) >= max_visits
        or (check_budget and (H.x_ok == false or (r and ((r.x or 0) + (seen._units or 0)) >= M.extra_units))) then
        for oj = oi, #outs do
          local ou = outs[oj]
          local ns = next_catch_side(rec, b.belts[ou], cur_dir, cur_sp, base_side, ou, tail_opt)
          if not (seen[ou * 4 + (ns or 2)] or seen[ou * 4 + 2]) then
            mark_wake_side(b, ou, ns)
          end
        end
        break
      end
      local next_side = next_catch_side(rec, b.belts[u], cur_dir, cur_sp, base_side, u, tail_opt)
      if tail_opt and depth == H.CATCH_DEPTH then
        mark_wake_side(b, u, next_side)
      end
      units = units + catch_up_fn(b, u, dt - cross, p, depth + 1, next_side, force, seen, allow_tail_opt)
    end
  end
  return units
end

-- Loads a belt (all its lanes, meta and items) or loads it again. Returns the units.
local function load_belt(b, belt, unit, x, y, p, pre)
  clear_tick_dc(unit)
  local old = b.belts[unit]
  local reload_opt = O.det_split and O.det_fullread_opt and O.det_ins_opt
  local old_lens = nil
  if old and reload_opt then
    old_lens = {}
    for i = 1, LANE_KEYS do
      local lr = b.lanes[unit * LANE_KEYS + i]
      if lr then
        old_lens[i] = lr[9]
      end
    end
  end
  local rec, units, outputs, partner = belt_record(b, belt, unit, x, y, pre)
  if old then
    rec[6] = old[6]
    rec._tgen = old._tgen
  end
  if perf.on("splitter_fix") and (rec[14] == "splitter" or rec[14] == "lane-splitter") then
    rec[20] = splitter_extra(belt)
    if O.det_split then
      compute_belt_sig(rec)
    end
  end
  b.belts[unit] = rec
  H.ahead.changed(b, unit, rec)
  b.wver = (b.wver or 0) + 1
  -- (sched_loader: a loader, or the belt next to a scheduled one, (re)armed; belt_sim_sched.lua.)
  if rec[22] then
    H.sched.loader_seen(b, unit, rec)
  end
  if H.sched and H.sched.belt_added then
    H.sched.belt_added(b, unit, rec)
  end
  if b.pb then
    H.play.note(b, unit)
  end
  local was_w, was_i = b.wset[unit], b.iset[unit]
  b.wset[unit] = rec[4] or nil
  b.cset[unit] = rec[5] or nil
  b.iset[unit] = leads_in(b, rec) or nil
  -- (watch_nosort: the watched list is made again only when what it holds or its order's keys changed.)
  if was_w ~= b.wset[unit] or (rec[4] and (old and old[12] or false) ~= (rec[12] or false))
      or (not O.feed_edges and was_i ~= b.iset[unit])
      or (O.ins_driven and rec[4] and (old and old[16] or false) ~= (rec[16] or false)) then
    b.wlver = (b.wlver or 0) + 1
  end
  -- (built_now: the tile it stands on, b.at, so a belt built over it finds it once its entity is gone.)
  b.at = b.at or {}
  b.at[H.tile_key(x, y)] = unit
  -- (Loaded again after an event: the belt may have turned; its lines' geometry is read again. built_now: their
  -- lengths too, kept with the line objects and the lane records: a belt turned into a curve, or a curve
  -- straightened by a belt built behind it, kept its old lengths for the catch-up's reach and packed checks.)
  if old and O.built_now then
    line_cache[unit] = nil
    for i = 1, LANE_KEYS do
      local lr = b.lanes[unit * LANE_KEYS + i]
      if lr then
        lr[9] = nil
      end
    end
  end
  local lines = lines_of(belt, unit)
  -- rec[15]: where each of its exit lanes goes on into (lane_outs), for each lane's next (lane_out).
  rec[15] = lane_outs(belt, rec[14], outputs, partner, lines, rec[7])
  rec[23] = true
  b.oset[unit] = leads_out(b, rec) or nil
  if old then
    for i = 1, LANE_KEYS do
      meta_cache[unit * LANE_KEYS + i] = nil
    end
    for _, u in ipairs(rec[8] or {}) do
      local r = b.belts[u]
      if r then
        r[23] = true
      end
    end
  end
  local reuse_reload = false
  local probed = nil
  if old and reload_opt then
    local meta_changed = old[14] ~= rec[14]
      or (old[25] or nil) ~= (rec[25] or nil)
      or (old[26] or false) ~= (rec[26] or false)
      or old[2] ~= rec[2] or old[3] ~= rec[3]
      or (old[20] or 0) ~= (rec[20] or 0)
      or (old[5] or false) ~= (rec[5] or false)
      or (old[18] ~= nil) ~= (rec[18] ~= nil)
      or old[19] == true
      or rec[14] == "linked-belt"
      or b.lanes[unit * LANE_KEYS + #lines + 1] ~= nil
    if not meta_changed then
      local on_cold_chk = rec[24] and requires_heating(world.surface())
      local check_frz_chk = O.freeze_watch and on_cold_chk
      if rec[5] or check_frz_chk then
        local cur_off = (rec[5] and is_off(belt) or false) or (check_frz_chk and is_frozen(belt) or false)
        if cur_off ~= (old[6] or false) then
          meta_changed = true
        end
      end
    end
    if not meta_changed then
      local o15, r15 = old[15], rec[15]
      if (o15 ~= nil) ~= (r15 ~= nil) then
        meta_changed = true
      elseif o15 and r15 then
        for i = 1, #lines do
          if o15[i] ~= r15[i] then
            meta_changed = true
            break
          end
        end
      end
    end
    if not meta_changed then
      local o7, r7 = old[7] or {}, rec[7] or {}
      if #o7 ~= #r7 then
        meta_changed = true
      else
        for idx = 1, #o7 do
          if o7[idx] ~= r7[idx] then
            meta_changed = true
            break
          end
        end
      end
    end
    if not meta_changed then
      reuse_reload = true
      probed = {}
      local now = game.tick
      for i = 1, #lines do
        local key = unit * LANE_KEYS + i
        local lr = b.lanes[key]
        local flen = fixed(line_len(lines, i))
        local edge = lane_out(b, rec, unit, i, belt)
        if not lr or not lr[5] or lr[5] <= 0 or old_lens[i] ~= flen or lr[16] ~= edge then
          reuse_reload = false
          break
        end
        local f = H.fns(lines, i)
        local n, p1, pn, total = check_line(lines[i], f)
        units = units + H.CHECK_UNITS
        probed[i] = { n, p1, pn, total }
        if n ~= lr[1] or p1 ~= lr[2] or pn ~= lr[3] or total ~= lr[4] then
          reuse_reload = false
          break
        end
      end
      if reuse_reload then
        local cur_topo = cur_topo_of(b, rec)
        for i = 1, #lines do
          local key = unit * LANE_KEYS + i
          local lr = b.lanes[key]
          lr[6] = now
          lr[9] = old_lens[i]
          lr._topo = cur_topo
          M.counts.det_reads_avoided = (M.counts.det_reads_avoided or 0) + 1
          if H.viewer_avoid then H.viewer_avoid(key, "reload", lr[1] or 0) end
        end
        rec[23] = nil
      end
    end
    if not reuse_reload then
      bump_belt_topo(b, unit, true)
    end
  end
  if not reuse_reload then
    for i = 1, #lines do
      local pr = probed and probed[i]
      units = units + read_lane(b, belt, unit, i, lines, true, p, pr and pr[1], pr and pr[2], pr and pr[3], pr and pr[4], old and "reload" or "load")
    end
  end
  -- Loaded belts that led into this one led out of what was sent: the client held their fronts
  -- where they were last read. Read again now (where the game has them as this one comes), and from
  -- here on they lead into it.
  if not old then
    -- Loaded belts it leads into missed what came in from it since they were last checked (read in
    -- full, or found unchanged): read again, and on as far as that can have gone.
    local now = game.tick
    for _, u in ipairs(rec[7]) do
      local r = b.belts[u]
      if r and b.iset[u] and not leads_in(b, r) then
        b.iset[u] = nil
        if not O.feed_edges then
          b.wlver = (b.wlver or 0) + 1
        end
      end
      if r then
        if H.cert and H.cert.on(b) then
          H.cert.on_built(b, u)
        end
        local since = now
        for i = 1, LANE_KEYS do
          local lr = b.lanes[u * LANE_KEYS + i]
          if lr and lr[6] < since then
            since = lr[6]
          end
        end
        if since < now then
          local r0, c0 = M.counts.read, set_cause("catch")
          units = units + catch_up_fn(b, u, now - since, p, 0, nil, true, nil, false)
          set_cause(c0)
          M.counts.r_catch = (M.counts.r_catch or 0) + M.counts.read - r0
        end
      end
    end
    for _, u in ipairs(rec[8]) do
      local r = b.belts[u]
      if r and O.lane_next then
        -- (lane_next: their lanes into it, read again with their meta, the next now 0 or the key it goes on
        -- into; the rest of a belt still leading out elsewhere keep theirs. Off: every exit lane read again, the
        -- meta not sent, so the client kept its -1.)
        local r0 = M.counts.read
        units = units + next_check(b, u, p, "next_sent")
        M.counts.r_exits = (M.counts.r_exits or 0) + M.counts.read - r0
        if b.oset[u] and not leads_out(b, r) then
          b.oset[u] = nil
        end
      elseif r and b.oset[u] then
        if r[1].valid then
          local r0 = M.counts.read
          units = units + read_exits(b, r[1], u, p)
          M.counts.r_exits = (M.counts.r_exits or 0) + M.counts.read - r0
        end
        if not leads_out(b, r) then
          b.oset[u] = nil
        end
      end
    end
  end
  local toggled = false
  local on_cold = rec[24] and requires_heating(world.surface())
  if on_cold then
    b.frz = b.frz or { units = {}, has = {}, i = 1 }
    if not b.frz.has[unit] then
      b.frz.has[unit] = true
      b.frz.units[#b.frz.units + 1] = unit
    end
  end
  local check_frz = O.freeze_watch and on_cold
  if rec[5] or check_frz then
    local off = (rec[5] and is_off(belt) or false) or (check_frz and is_frozen(belt) or false)
    toggled = off ~= (rec[6] or false)
    if toggled and p then
      p.of[#p.of + 1] = S(unit)
      p.of[#p.of + 1] = S(off and 1 or 0)
    end
    rec[6] = off
  end
  if H.cert then
    H.cert.on_load_belt(b, unit, rec, old ~= nil, false)
    if toggled then
      H.cert.on_circuit_toggle(b, unit)
    end
  end
  if H.splitq and H.splitq.wake_side then
    if old and (rec[14] == "splitter" or rec[14] == "lane-splitter") then
      H.splitq.wake_side(b, unit, nil, nil, "edit")
    elseif not old then
      for _, nu in ipairs(rec[7] or {}) do
        H.splitq.wake_side(b, nu, nil, nil, "edge")
      end
      for _, nu in ipairs(rec[8] or {}) do
        H.splitq.wake_side(b, nu, nil, nil, "edge")
      end
    end
  end
  if H.pflow then
    if old and (rec[14] == "splitter" or rec[14] == "lane-splitter") then
      H.pflow.invalidate(b, unit, nil, "edit", true)
    end
    for _, nu in ipairs(rec[7] or {}) do
      H.pflow.invalidate(b, nu, nil, "edge", true)
    end
    for _, nu in ipairs(rec[8] or {}) do
      H.pflow.invalidate(b, nu, nil, "edge", true)
    end
  end
  M.counts.loaded = M.counts.loaded + 1
  return units
end

-- Drops a loaded belt: its lanes leave (`dl`).
local function drop_belt(b, unit, p)
  clear_tick_dc(unit)
  H.forget_ends(unit)
  local rec = b.belts[unit]
  if not rec then
    return
  end
  local gone = not rec[1].valid
  if gone and O.det_split then
    for _, u in ipairs(rec[7] or EMPTY_T) do
      if b.belts[u] then
        bump_belt_topo(b, u, false)
      end
    end
    for _, u in ipairs(rec[8] or EMPTY_T) do
      if b.belts[u] then
        bump_belt_topo(b, u, false)
      end
    end
  end
  if b.wset[unit] or (not O.feed_edges and b.iset[unit]) then
    b.wlver = (b.wlver or 0) + 1
  end
  b.belts[unit], b.wset[unit], b.cset[unit], b.oset[unit], b.iset[unit] = nil, nil, nil, nil, nil
  if b.pb then
    H.play.note(b, unit)
  end
  if b.wake then
    b.wake[unit] = nil
  end
  if b.wake_side then
    b.wake_side[unit] = nil
  end
  if b.frz then
    b.frz.has[unit] = nil
  end
  if b.sxp then
    -- (sx_packed: a splitter's packed-row state goes with it; the client's holds end with its lanes.)
    b.sxp[unit * 2], b.sxp[unit * 2 + 1] = nil, nil
  end
  if H.pflow then
    H.pflow.removed(b, unit)
  end
  if b.at then
    local k = H.tile_key(rec[2], rec[3])
    if b.at[k] == unit then
      b.at[k] = nil
    end
  end
  if b.direct then
    b.direct[unit] = nil
  end
  if b.srnr then
    b.srnr[unit] = nil
  end
  if b.out_at then
    b.out_at[unit] = nil
  end
  H.ahead.changed(b, unit)
  b.wver = (b.wver or 0) + 1
  -- The loaded belts it fed are fed from outside what is sent now: watched.
  for _, u in ipairs(rec[7] or EMPTY_T) do
    if b.belts[u] then
      if not O.feed_edges and not b.iset[u] then
        b.wlver = (b.wlver or 0) + 1
      end
      b.iset[u] = true
      if H.splitq and H.splitq.wake_side then
        H.splitq.wake_side(b, u, nil, nil, "edge")
      end
      if H.pflow then
        H.pflow.invalidate(b, u, nil, "edge", true)
      end
    end
  end
  -- The loaded belts feeding it lead out of what is sent now: sent again (their `lm` next -1).
  -- (lane_next: their lanes into it, read with their meta before the tick ends (next_refresh), in the update whose
  -- dl says it left; one gone from the game changed what they lead into: their records again (reload). Off: every
  -- one reloaded with the next round, its lanes saying 0 till then.)
  local gone = not rec[1].valid
  for _, u in ipairs(rec[8] or EMPTY_T) do
    local r = b.belts[u]
    if r and H.splitq and H.splitq.wake_side then
      H.splitq.wake_side(b, u, nil, nil, "edge")
    end
    if r and H.pflow then
      H.pflow.invalidate(b, u, nil, "edge", true)
    end
    if r and O.lane_next then
      r[23] = true
      if leads_out(b, r) then
        b.oset[u] = true
      end
      if gone then
        b.reload[#b.reload + 1] = u
      else
        b.nref[u] = true
      end
    elseif r and not b.oset[u] then
      r[23] = true
      b.oset[u] = true
      b.reload[#b.reload + 1] = u
    elseif r then
      r[23] = true
    end
  end
  line_cache[unit] = nil
  if b.sp_wake then b.sp_wake[unit] = nil end
  if b.dwake then b.dwake[unit] = nil end
  for i = 1, LANE_KEYS do
    local key = unit * LANE_KEYS + i
    meta_cache[key] = nil
    if b.bre_lv then b.bre_lv[key] = nil end
    if b.lanes[key] then
      if b.grp then
        H.group.drop(b, key)
      end
      b.lanes[key] = nil
      M.counts.dl = M.counts.dl + 1
      if p then
        p.dl[#p.dl + 1] = S(key)
      end
    end
  end
  if H.cert then
    H.cert.on_drop_belt(b, unit, rec)
  end
  if gone and H.on_belt_gone then
    H.on_belt_gone(b, unit)
  end
end

-- The cheap check of a loaded lane against its record: read in full when it changed. Returns the units.
-- A packed lane can move on a whole gap and look the same to the cheap check: its front item
-- leaving, the next taking its place, one more coming in at the back (a packed line leading out of
-- the square moving on a gap at a time), or an inserter taking one from a packed, standing line
-- and the items behind closing up, one more coming in at the back. Its front and back items' ids
-- tell.
local GAP = 64
-- Returns whether they moved, and the front and back ids now.
-- The reads made for accuracy alone (ids of packed lanes, tails, reads round a settled belt) share
-- extra_units an update, so they cost about the same whatever the square's size (lanes leading out
-- are checked whatever this says: their walls).
local function event_lane(b, belt, unit, i, lines, p, trigger)
  local key = unit * LANE_KEYS + i
  local rec = b.lanes[key]
  local now = game.tick
  if not rec or rec[5] == now then
    return 0, false, false, nil
  end
  local was_still = (rec[7] or 0) >= 1
  local was_empty = (rec[1] or 0) == 0
  local f = H.fns(lines, i)
  local n, p1, pn, total = check_line(lines[i], f)
  M.counts.checked = M.counts.checked + 1
  if H.mark then H.mark(key, trigger or "hand", n) end
  M.counts.ins_checks = (M.counts.ins_checks or 0) + 1
  local units = H.CHECK_UNITS
  local same = n > 0 and n == rec[1] and p1 == rec[2] and pn == rec[3] and total == rec[4]
  if same and M.identity and (not O.event_lean or n > 1) and (n == 1 or pn - p1 == GAP * (n - 1)) then
    units = units + n * H.ITEM_UNITS
    same = not H.front_moved(lines[i], rec, f, unit, i)
  end
  if same then
    rec[6] = now
    return units, false, false, nil
  end
  local ins_opt = O.det_split and O.det_fullread_opt and O.det_ins_opt
  if wake034() then
    local had_rec = rec[1] ~= nil
    local same_pos = had_rec and rec[1] == n and rec[2] == p1 and rec[3] == pn and rec[4] == total
    if same_pos then
      -- `front_moved` caught an ID shift with identical count/ends: read_lane sees state_changed=false.
      emit_wake_belt(b, unit, i, WAKE_ALL, trigger or "ins")
    elseif ins_opt and had_rec then
      local fl, lo, hi = compute_wake_change(rec[1], rec[2], rec[3], rec[4], was_still, n, p1, pn, total)
      emit_wake_belt(b, unit, i, fl, trigger or "ins", lo, hi)
    end
    if ins_opt then
      b.wake[unit] = true
      if b.wake_side then b.wake_side[unit] = nil end
      if H.viewer_cause then
        H.viewer_cause(key, trigger == "take" and "Inserter pickup" or trigger == "put" and "Inserter deposit" or "Inserter transfer")
      end
    end
  elseif ins_opt then
    b.wake[unit] = true
    if b.wake_side then b.wake_side[unit] = nil end
    if H.anchor then
      H.anchor.wake_belt(b, unit)
    end
    if H.viewer_cause then
      H.viewer_cause(key, trigger == "take" and "Inserter pickup" or trigger == "put" and "Inserter deposit" or "Inserter transfer")
    end
  end
  local wk = nil
  if not was_empty and n == 0 then
    wk = "unblock"
  elseif trigger == "take" then
    wk = "unblock"
  elseif (trigger == "put" or trigger == "mine") and n > 0 and p1 <= GAP and pn >= (rec[9] or 256) - GAP - 8 and (n == 1 or pn - p1 == GAP * (n - 1)) then
    wk = "jam"
  elseif was_still and not was_empty then
    wk = "unblock"
  end
  M.counts.ins_reads = (M.counts.ins_reads or 0) + 1
  if n == 0 then
    return units + read_lane(b, belt, unit, i, lines, false, p, 0, -1, -1, 0, "ins"), true, true, wk
  end
  return units + read_lane(b, belt, unit, i, lines, false, p, n, p1, pn, total, "ins"), true, true, wk
end

-- (ins_driven) A belt watched for its inserters alone, after a hand took or put there: its lanes (event_lane), and the
-- belts it feeds, as far as an item can have gone in `dt` ticks (a changed watched belt's tails, do_step), whatever its
-- lanes showed: an item taken as it left the belt, or put and run off it since, is on the next belt in the client's
-- simulation. Returns the units and the extra units (the tails, under extra_units).
local function event_belt(b, u, p, dt, is_feeder, trigger, only_lane)
  local rec = b.belts[u]
  if not rec then
    return 0, 0
  end
  local belt = rec[1]
  if not belt.valid then
    drop_belt(b, u, p)
    return 1, 0
  end
  M.counts.ins_belts = (M.counts.ins_belts or 0) + 1
  local lines = lines_of(belt, u)
  local units, any_read, any_changed = 0, false, false
  local wake_s, wake_k = false, false
  local ins_opt = O.det_split and O.det_fullread_opt and O.det_ins_opt
  if ins_opt and only_lane and lines[only_lane] then
    local u1, did_read, chg, wk = event_lane(b, belt, u, only_lane, lines, p, trigger)
    units = units + u1
    any_read = any_read or did_read
    any_changed = any_changed or chg
    if wk ~= nil then
      wake_s = (only_lane - 1) % 2
      wake_k = wk
    end
    local now = game.tick
    for i = 1, #lines do
      if i ~= only_lane then
        local lr = b.lanes[u * LANE_KEYS + i]
        if lr and lr[5] ~= now and #lines[i] ~= (lr[1] or 0) then
          local u2, dr2, chg2, wk2 = event_lane(b, belt, u, i, lines, p, trigger)
          units = units + u2
          any_read = any_read or dr2
          any_changed = any_changed or chg2
          if wk2 ~= nil then
            local s2 = (i - 1) % 2
            if wake_s == false then
              wake_s = s2
            elseif wake_s ~= s2 then
              wake_s = nil
            end
            if wake_k == false then
              wake_k = wk2
            elseif wake_k ~= wk2 then
              wake_k = nil
            end
          end
        end
      end
    end
  else
    for i = 1, #lines do
      local u1, did_read, chg, wk = event_lane(b, belt, u, i, lines, p, trigger)
      units = units + u1
      any_read = any_read or did_read
      any_changed = any_changed or chg
      if wk ~= nil then
        local s1 = (i - 1) % 2
        if wake_s == false then
          wake_s = s1
        elseif wake_s ~= s1 then
          wake_s = nil
        end
        if wake_k == false then
          wake_k = wk
        elseif wake_k ~= wk then
          wake_k = nil
        end
      end
    end
  end
  rec[9] = game.tick
  if (any_read or (ins_opt and any_changed)) and H.anchor then
    if wake034() then
      local wt = wake_seen[b]
      local now = game and game.tick or 0
      if wt and wt.tick == now and wt.u[u] then
        note_c1("wake_coalesced", 1)
      else
        emit_wake_belt(b, u, nil, WAKE_ALL, trigger or "ins")
      end
    else
      H.anchor.wake_belt(b, u)
    end
  end
  if wake_k ~= false and O.det_split and O.det_backpressure and wake_upstream then
    wake_upstream(b, u, 4, wake_s, wake_k)
  end
  local c = storage.f3d and storage.f3d.client
  local no_win = O.anchor_no_win and c ~= nil and c.sp == true and c.ef == true
  local win = no_win and 0 or floor(tonumber(O.ins_window) or 0)
  if win > 0 and (not is_feeder or any_read) then
    b.iwin = b.iwin or {}
    b.iwin[u] = b.count + win
  end
  local extra = 0
  if not is_feeder then
    if O.quiet_pc then
      if wake034() then
        local ws = (wake_s == 0 or wake_s == 1) and wake_s or (ins_opt and only_lane and (only_lane - 1) % 2 or nil)
        wake_after(b, u, H.TAIL_DEPTH, ws, nil, trigger or "ins")
      else
        wake_after(b, u, H.TAIL_DEPTH)
      end
    end
    local do_tail = (ins_opt and any_read) or (not ins_opt and (not O.tail_lean or any_read))
    if do_tail and M.tails and H.extra_left(b) then
      local r0, c0 = M.counts.read, set_cause("tail")
      if wake034() then
        local now = game and game.tick or 0
        local wt = wake_seen[b]
        local ws = (wake_s == 0 or wake_s == 1) and wake_s or nil
        if ws == nil and wt and wt.tick == now and (wt.us[u] == 1 or wt.us[u] == 2) then
          ws = wt.us[u] - 1
        end
        local cur_dir = rec[25] or (belt.valid and belt.direction)
        local cur_sp = rec[14] == "splitter" or rec[14] == "lane-splitter"
        for _, w in ipairs(rec[7] or EMPTY_T) do
          local ns = ws ~= nil and next_catch_side(rec, b.belts[w], cur_dir, cur_sp, ws, w, true) or nil
          extra = extra + catch_up_fn(b, w, math.max(1, dt), p, H.CATCH_DEPTH - H.TAIL_DEPTH + 1, ns, true)
        end
      else
        for _, w in ipairs(rec[7] or EMPTY_T) do
          extra = extra + catch_up_fn(b, w, math.max(1, dt), p, H.CATCH_DEPTH - H.TAIL_DEPTH + 1, nil, true)
        end
      end
      set_cause(c0)
      M.counts.r_tail = (M.counts.r_tail or 0) + M.counts.read - r0
      H.extra_spend(b, extra)
    end
    if O.drift_ins_quiet then
      wake(rec)
    end
  end
  return units, extra
end

-- (ins_ho) Whether the client is told each item this inserter puts on a belt (inserters.lua's PLACED): a client
-- taking `ie` and `ho`, the inserter inside inserters.lua's square (the detail radius round the focus), no remote
-- view (inserters.lua leaves out what no radar sees). From storage and settings: the same on every peer.

function mod.reset()
  meta_cache = {}
  line_cache = {}
  sp_out_meta = setmetatable({}, { __mode = "k" })
  pulse_hit = {}
  for k in pairs(inv_cache) do
    inv_cache[k] = nil
  end
  if H then
    H.inv_cache = inv_cache
  end
  geom_cache = {}
  clear_tick_dc()
  for idx = 1, #topo_bump_list do
    topo_bump_tick[topo_bump_list[idx]] = nil
    topo_bump_list[idx] = nil
  end
  topo_bump_t = -1
  wake_seen = setmetatable({}, { __mode = "k" })
  wake_after_last_of = M and M.counts and (M.counts.of or 0) or 0
  heat_tick, heat_surf, heat_val = nil, nil, false
  read_cause = "other"
end

function mod.init(m, h)
  M, H = m, h
  M.WAKE_FLOW = WAKE_FLOW
  M.WAKE_COUNT = WAKE_COUNT
  M.WAKE_NONEMPTY = WAKE_NONEMPTY
  M.WAKE_SPACE = WAKE_SPACE
  M.WAKE_FULL_CLEAR = WAKE_FULL_CLEAR
  M.WAKE_ALL = WAKE_ALL
  H.WAKE_FLOW = WAKE_FLOW
  H.WAKE_COUNT = WAKE_COUNT
  H.WAKE_NONEMPTY = WAKE_NONEMPTY
  H.WAKE_SPACE = WAKE_SPACE
  H.WAKE_FULL_CLEAR = WAKE_FULL_CLEAR
  H.WAKE_ALL = WAKE_ALL
  M.get_dc = get_dc_public
  M.mark_wake_side = mark_wake_side
  wake_after_last_of = M and M.counts and (M.counts.of or 0) or 0
  clear_tick_dc()
  H.get_dc = get_dc_public
  H.share_open, H.share_close = share_open, share_close
  H.count_dc_api = count_dc_api
  H.clear_tick_dc = clear_tick_dc
  H.geom_of = geom_of
  H.viewer_meta = function(key) return meta_cache[key] end
  H.get_cb = FN.cb
  H.fns = fns
  H.inv_cache = inv_cache
  H.get_status = function(e) return e.status end
  H.get_products = function(e) return e.products_finished end
  H.get_inv_count = function(inv) return inv.get_item_count() end
  H.get_chest_inv = function(e) return e.get_inventory(defines.inventory.chest) end
  H.get_drop_target = function(e) return e.drop_target end
  H.get_pickup_target = function(e) return e.pickup_target end
  H.get_drop_pos = function(e) return e.drop_position end
  H.get_pickup_pos = function(e) return e.pickup_position end
  M.wake_unit = wake_unit
  H.PRIORITY = { none = 0, left = 1, right = 2 }
  H.TWO_CALL_FULL = 16
  M.two_call_line = two_call_line  -- (tests)
  M.line_fns = function(lines, i) return H.fns(lines, i) end  -- (tests)
  M.READ_CAUSES = { "load", "reload", "next", "exits", "catch", "run", "tail", "settle", "settled", "watched", "asked",
    "ins", "edge", "meta", "loader", "cert", "hrun", "split_wake", "group_read", "other" }
  for _, c in ipairs(M.READ_CAUSES) do
    RW_KEY[c] = "rw_" .. c
    RU_KEY[c] = "ru_" .. c
  end
  H.cur_topo_of = cur_topo_of
  H.dc_quick = dc_quick
  H.bump_belt_topo = bump_belt_topo
  H.mark_wake_side = mark_wake_side
  H.compute_belt_sig = compute_belt_sig
  H.CATCH_DEPTH = 8
  H.CATCH_MAX_VISITS = 64
  H.TAIL_DEPTH = 2
  H.belt_record = belt_record
  H.catch_up = catch_up_fn
  H.catch_up_fn = catch_up_fn
  H.check_line = check_line
  H.drop_belt = drop_belt
  H.event_belt = event_belt
  H.event_lane = event_lane
  H.exit_line = exit_line
  H.fixed = fixed
  H.is_frozen = is_frozen
  H.is_off = is_off
  H.req_heat = function() return requires_heating(world.surface()) end
  H.spoils_name = spoilage.spoils
  H.spoils_id = function(id)
    local nm = registry.item_name(id)
    return nm ~= nil and spoilage.spoils(nm)
  end
  H.kind_of = kind_of
  H.lane_out = lane_out
  H.lane_outs = lane_outs
  H.leads_in = leads_in
  H.leads_out = leads_out
  H.line_len = line_len
  H.lines_of = lines_of
  H.forget_lines = function(unit) line_cache[unit] = nil end
  H.cached_lines = function(unit) return line_cache[unit] end
  H.load_belt = load_belt
  H.new_payload = new_payload
  H.next_check = next_check
  H.next_of = next_of
  H.next_refresh = next_refresh
  H.off_status = off_status
  H.one_kind = one_kind
  H.line_kinds = line_kinds
  H.item_name = registry.item_name
  H.out_ahead = out_ahead
  H.payload = payload
  H.payload_of = payload_of
  -- (The shape of `b.round`: another one, from an older bridge's save, is started again.)
  H.ROUND_V = 3
  H.round_fields = round_fields
  H.read_exits = read_exits
  H.read_lane = read_lane
  H.set_cause = set_cause
  H.clear_marks = clear_marks
  H.splitter_extra = splitter_extra
  H.two_call_line = two_call_line
  H.wake = wake
  H.wake_after = wake_after
  H.wake_upstream = wake_upstream
  H.write_meta = write_meta
  mod.catch_up = catch_up_fn
end

return mod
