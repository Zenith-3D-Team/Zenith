-- Phase 10.3 Graduated Verification (Levels 0-5) for deterministic full-read elimination.
-- Shares `BS` and `H` via `init(m, h)`. Pure Lua 5.2; only calls `LuaTransportLine` keys
-- supported by both Factorio 2.1 and `tools/mod_tests/fake_factorio.lua`.

local floor = math.floor

local M = {}

M.L0_PREDICT = 0
M.L1_COUNT = 1
M.L2_ENDS = 2
M.L3_END_IDS = 3
M.L4_INTERIOR = 4
M.L5_FULL = 5
M.GAP = 64

local BS, H

local NECESSARY_CAUSES = {
  load = true,
  meta = true,
  catch = true,
  next = true,
}

local REDUNDANT_CAUSES = {
  watched = true,
  settled = true,
  reload = true,
  asked = true,
  tail = true,
  settle = true,
  run = true,
}

local function fixed_pos(v)
  if H and H.fixed then
    return H.fixed(v)
  end
  return floor(v * 256 + 0.5)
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

-- Reads only `.valid_for_read`, `.name`, `.count` (safe under `fake_factorio.lua` strict LuaItemStack).
local function read_end_stack(line, k, plain)
  local st = line[k]
  if st and st.valid_for_read then
    if plain then
      return st.name, st.count
    end
    local okq, qn = pcall(get_stack_quality, st)
    if okq and qn ~= nil and qn ~= "normal" then
      return nil, 0
    end
    return st.name, st.count
  end
  return nil, 0
end

function M.init(m, h)
  BS, H = m, h
end

-- Level 1: `#line` (0 alloc) + `get_item_count()` only when `n > 0`.
function M.probe_l1(line, f)
  if not line then
    return 0, 0
  end
  local n = #line
  if n <= 0 then
    return 0, 0
  end
  local gic = f and f[1] or line.get_item_count
  local ok, total = pcall(gic)
  if not ok then
    return n, 0
  end
  return n, total or 0
end

-- Level 2: end positions and counts via `H.check_line(line, f)`.
function M.probe_l2(line, f)
  if not line then
    return 0, -1, -1, 0
  end
  if H and H.check_line then
    return H.check_line(line, f)
  end
  local n = #line
  if n <= 0 then
    return 0, -1, -1, 0
  end
  local gip = f and f[2] or line.get_item_position
  local gic = f and f[1] or line.get_item_count
  local ok1, raw1 = pcall(gip, 1)
  if not ok1 or type(raw1) ~= "number" then
    return 0, -1, -1, 0
  end
  local p1 = fixed_pos(raw1)
  local pn = p1
  if n > 1 then
    local okn, rawn = pcall(gip, n)
    if not okn or type(rawn) ~= "number" then
      return 0, -1, -1, 0
    end
    pn = fixed_pos(rawn)
  end
  local okc, total = pcall(gic)
  return n, p1, pn, (okc and total) or 0
end

-- Level 3: end stack names and counts via `pcall` on `line[1]` and (when `n > 1`) `line[n]`.
-- With the line's functions `f` and its item count `total` (kind_lean) the names come from one call that makes no game
-- objects, and the ends' own stacks are asked only where that leaves something open (stacks, several kinds). Sixth value:
-- the one kind all of the line's items are, when that call told it.
function M.probe_l3_ends(line, n, skip_len, f, total)
  if not n or n <= 0 then
    return true, nil, 0, nil, 0
  end
  if not line then
    return false, nil, 0, nil, 0
  end
  if not skip_len and #line < n then
    return false, nil, 0, nil, 0
  end
  local uni, plain
  if f and H and H.line_kinds then
    uni, plain = H.line_kinds(line, f)
    if uni and total == n then
      local name = H.item_name(uni)
      return true, name, 1, name, 1, uni
    end
  end
  local ok1, f_name, f_cnt = pcall(read_end_stack, line, 1, plain)
  if not ok1 or f_name == nil then
    return false, nil, 0, nil, 0
  end
  if n == 1 then
    return true, f_name, f_cnt or 0, f_name, f_cnt or 0, uni
  end
  local okn, b_name, b_cnt = pcall(read_end_stack, line, n, plain)
  if not okn or b_name == nil then
    return false, f_name, f_cnt or 0, nil, 0
  end
  return true, f_name, f_cnt or 0, b_name, b_cnt or 0, uni
end

-- Level 4: deterministic interior spot-check at `mid = 2 + ((game.tick + key) % (n - 2))`.
function M.probe_l4_interior(line, f, key, n, p1, gap, front_name)
  if not n or n < 3 then
    return true, -1
  end
  if not line or p1 == nil then
    return false, -1
  end
  if #line < n then
    return false, -1
  end
  local tick = game and game.tick or 0
  local mid = 2 + ((tick + (key or 0)) % (n - 2))
  local gip = f and f[2] or line.get_item_position
  local ok_pos, pos = pcall(gip, mid)
  if not ok_pos or type(pos) ~= "number" then
    return false, -1
  end
  local pos_mid = fixed_pos(pos)
  if pos_mid ~= p1 + (mid - 1) * (gap or M.GAP) then
    return false, pos_mid
  end
  if front_name then
    local ok_st, mid_name = pcall(read_end_stack, line, mid)
    if not ok_st or mid_name ~= front_name then
      return false, pos_mid
    end
  end
  return true, pos_mid
end

-- Certifies all items (including interior items) on `line` match `expected_kind` via `H.one_kind` (`get_contents()`).
function M.verify_uniform_kind(line, f, expected_kind)
  if not line or type(expected_kind) ~= "number" or expected_kind <= 0 then
    return false
  end
  if H and H.one_kind then
    local k = H.one_kind(line, f)
    return k == expected_kind
  end
  return false
end

function M.topo_matches(rec, b, brec)
  if not (rec and b) then
    return false
  end
  local cur = (H and H.cur_topo_of) and H.cur_topo_of(b, brec) or (b.topo_gen or 0)
  return (rec._topo or 0) == cur
end

-- Prediction check for stationary or uniformly packed single-kind non-spoiling lanes.
-- Rejects stale topology predictions, mixed/spoiling lanes, and unverified whole-gap (`speed * dt % 64 == 0`) steps.
function M.predict_packed_match(rec, n, p1, pn, total, speed, dt, len, topo_gen, uid_verified)
  if rec == nil or dt == nil or dt < 0 or len == nil or n == nil then
    return false, nil
  end
  if topo_gen ~= nil and (rec._topo or 0) ~= topo_gen then
    return false, "topo_mismatch"
  end
  if n > 0 and (type(rec[17]) ~= "number" or rec[17] <= 0 or type(rec[18]) ~= "number" or rec[18] <= 0) then
    return false, "mixed_or_spoiling"
  end
  if n > 0 and speed ~= nil and speed > 0 and dt > 0 and (speed * dt) % M.GAP == 0 and not uid_verified then
    return false, "whole_gap_ambiguous"
  end
  if n == (rec[1] or 0) and p1 == (rec[2] or -1) and pn == (rec[3] or -1) and total == (rec[4] or 0) then
    return true, "stationary"
  end
  if n > 0
      and total == n * rec[18]
      and (rec[1] or 0) >= 2
      and p1 ~= nil and p1 >= 0 and p1 < M.GAP
      and pn ~= nil and (pn - p1) == M.GAP * (n - 1)
      and (len or 256) - pn <= 65
      and dt > 0
      and speed ~= nil and speed > 0
      and p1 == ((rec[2] or 0) - speed * dt) % M.GAP then
    return true, "packed_flow"
  end
  return false, nil
end

-- Classifies whether a lane read is necessary, redundant, or unclassified.
function M.classify_necessity(cause, rec, changed, dup_same_tick)
  if dup_same_tick then
    return "redundant"
  end
  if NECESSARY_CAUSES[cause] or changed then
    return "necessary"
  end
  if rec and REDUNDANT_CAUSES[cause] then
    return "redundant"
  end
  return "unclassified"
end

-- Estimates read work units for budget accounting.
function M.est_cost_units(n, used_dc)
  return (H and H.CHECK_UNITS or 2) + (used_dc and ((n or 0) * (H and H.ITEM_UNITS or 0.5)) or 0)
end

return M
