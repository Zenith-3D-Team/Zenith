-- Certainty-scored verification reads for belt_sim.lua (`/f3d-bs cert_reads`, off by default; client `hello` cr=1).
-- Tracks grouped (sid = gid > 0) and ungrouped (sid = -unit < 0) belt subjects per client in `storage.f3d.bs.cert`.
-- Uses integer-sid intrusive doubly-linked lists (bands 0..10 by score, FIFO by check_t, FIFO by pend_t) so scheduling
-- is 100% deterministic with zero `pairs()` iteration and zero cyclic Lua table references (`F_flatten` peer safe).

local budget = require("scripts.budget")
local options = require("scripts.belt_sim_options")
local write = require("scripts.belt_sim_write")
local registry = require("scripts.registry")
local cert_sched = require("scripts.belt_sim_cert_sched")

local O = options.O
local LANE_KEYS = write.LANE_KEYS
local UNITS_PER_BUDGET_UNIT = options.UNITS_PER_BUDGET_UNIT

local floor = math.floor
local math_max = math.max
local math_min = math.min

local CERT_INIT = 150
local SCORE_MAX = 1000
local LEAD_IN_CAP = 400
local UNCOVERED_CAP = 650
local DROP_BUILT = 150
local DROP_CONFIG = 50
local DROP_MISMATCH = 50
local DROP_SOFT = 300
local DROP_SOFT_FLOOR = 100
local SHAPE_CAP = 250
local LIFT_CONFIRM = 400
local CEIL_PER_TICK = 4

local M = {}

local H, BS, S
-- The inserters and drills of the belt `unit_coverage` looks at: refilled for each belt.
local belt_us = {}

local function cert034()
  return O.opt_034_master ~= false and O.cert_sched_034 == true
end

local function note_count(name, delta)
  local d = delta or 1
  if d == 0 then
    return
  end
  if H and H.note_count then
    H.note_count(name, d)
  elseif O.opt_034_master ~= false and BS and BS.counts then
    BS.counts[name] = (BS.counts[name] or 0) + d
  end
end

local function identity_fn(v)
  return v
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

local function stack_matches(st, exp_id, exp_cnt)
  if not (st and st.valid_for_read) then
    return false
  end
  if registry.item_id(st.name) ~= exp_id then
    return false
  end
  if type(exp_cnt) == "number" and exp_cnt > 0 and st.count ~= exp_cnt then
    return false
  end
  local okq, qn = pcall(get_stack_quality, st)
  if okq and qn ~= nil and qn ~= "normal" then
    return false
  end
  return true
end

local function now_tick()
  return game and game.tick or 0
end

local function pressure()
  local g = storage and storage.f3d_gov
  return g and g.p or 0
end

local function unit_of(key)
  return floor((key - 1) / LANE_KEYS)
end

local function band_of(score)
  if score <= 0 then
    return 0
  end
  if score >= SCORE_MAX then
    return 10
  end
  return floor(score / 100)
end

local function clamp(v, lo, hi)
  if v < lo then
    return lo
  end
  if v > hi then
    return hi
  end
  return v
end

local function cert_high_val()
  return clamp(tonumber(O.cert_high) or 850, 1, SCORE_MAX)
end

local function score_cap(s, high)
  if s.cov == 1 then
    return SCORE_MAX
  end
  local base = s.leads_in and LEAD_IN_CAP or UNCOVERED_CAP
  return math_min(base, math_max(0, high - 1))
end

local function sorted_keys(tbl)
  local out = {}
  if not tbl then
    return out
  end
  for k in pairs(tbl) do
    out[#out + 1] = k
  end
  table.sort(out)
  return out
end

local function count_bs(b, name)
  if M.on(b) and BS and BS.counts then
    BS.counts[name] = (BS.counts[name] or 0) + 1
  end
end

local function count_raw(name)
  if BS and BS.counts then
    BS.counts[name] = (BS.counts[name] or 0) + 1
  end
end

local function client_for(b)
  local f = storage and storage.f3d
  if not f then
    return nil
  end
  return f.client
end

function M.clear(b)
  if b then
    b.cert = nil
  end
end

function M.on(b)
  if O.cert_reads ~= true or not b then
    if b and b.cert ~= nil then
      M.clear(b)
    end
    return false
  end
  local c = client_for(b)
  if not (c and c.cr == true) then
    if b.cert ~= nil then
      M.clear(b)
    end
    return false
  end
  return true
end

function M.count(b, name)
  count_bs(b, name)
end

-- Intrusive doubly-linked list helpers (zero table references in links; integer sids only).
local function link_band(cert, s, band)
  s.band = band
  s.b_prev = cert.bands_t[band]
  s.b_next = nil
  if cert.bands_t[band] ~= nil then
    cert.sub[cert.bands_t[band]].b_next = s.sid
  else
    cert.bands_h[band] = s.sid
  end
  cert.bands_t[band] = s.sid
end

local function unlink_band(cert, s)
  local band = s.band
  if band == nil then
    return
  end
  local prev, next_s = s.b_prev, s.b_next
  if prev ~= nil then
    cert.sub[prev].b_next = next_s
  else
    cert.bands_h[band] = next_s
  end
  if next_s ~= nil then
    cert.sub[next_s].b_prev = prev
  else
    cert.bands_t[band] = prev
  end
  s.b_prev, s.b_next, s.band = nil, nil, nil
end

local function unlink_age(cert, s)
  local prev, next_s = s.a_prev, s.a_next
  if prev ~= nil then
    cert.sub[prev].a_next = next_s
  elseif cert.a_head == s.sid then
    cert.a_head = next_s
  end
  if next_s ~= nil then
    cert.sub[next_s].a_prev = prev
  elseif cert.a_tail == s.sid then
    cert.a_tail = prev
  end
  s.a_prev, s.a_next = nil, nil
end

-- Maintains non-decreasing `check_t` invariant from `a_head` to `a_tail`.
local function insert_age_sorted(cert, s)
  local t = s.check_t or 0
  if cert.a_tail == nil then
    s.a_prev, s.a_next = nil, nil
    cert.a_head, cert.a_tail = s.sid, s.sid
    return
  end
  local cur = cert.a_tail
  while cur ~= nil do
    local cs = cert.sub[cur]
    local ct = cs.check_t or 0
    if ct <= t then
      break
    end
    cur = cs.a_prev
  end
  if cur == nil then
    s.a_prev = nil
    s.a_next = cert.a_head
    cert.sub[cert.a_head].a_prev = s.sid
    cert.a_head = s.sid
  elseif cur == cert.a_tail then
    s.a_prev = cur
    s.a_next = nil
    cert.sub[cur].a_next = s.sid
    cert.a_tail = s.sid
  else
    local after = cert.sub[cur].a_next
    s.a_prev = cur
    s.a_next = after
    cert.sub[cur].a_next = s.sid
    if after ~= nil then
      cert.sub[after].a_prev = s.sid
    end
  end
end

local function move_age_tail(cert, s)
  if cert.a_tail == s.sid and (s.a_next == nil) then
    return
  end
  unlink_age(cert, s)
  insert_age_sorted(cert, s)
end

local function link_pend(cert, s)
  if s.p_prev ~= nil or s.p_next ~= nil or cert.p_head == s.sid then
    return
  end
  local t = s.pend_t or 0
  if cert.p_tail == nil then
    s.p_prev, s.p_next = nil, nil
    cert.p_head, cert.p_tail = s.sid, s.sid
    return
  end
  local cur = cert.p_tail
  while cur ~= nil and (cert.sub[cur].pend_t or 0) > t do
    cur = cert.sub[cur].p_prev
  end
  if cur == nil then
    s.p_prev = nil
    s.p_next = cert.p_head
    cert.sub[cert.p_head].p_prev = s.sid
    cert.p_head = s.sid
  elseif cur == cert.p_tail then
    s.p_prev = cur
    s.p_next = nil
    cert.sub[cur].p_next = s.sid
    cert.p_tail = s.sid
  else
    local after = cert.sub[cur].p_next
    s.p_prev = cur
    s.p_next = after
    cert.sub[cur].p_next = s.sid
    if after ~= nil then
      cert.sub[after].p_prev = s.sid
    end
  end
end

local function unlink_pend(cert, s)
  if s.p_prev == nil and s.p_next == nil and cert.p_head ~= s.sid then
    return
  end
  local prev, next_s = s.p_prev, s.p_next
  if prev ~= nil then
    cert.sub[prev].p_next = next_s
  elseif cert.p_head == s.sid then
    cert.p_head = next_s
  end
  if next_s ~= nil then
    cert.sub[next_s].p_prev = prev
  elseif cert.p_tail == s.sid then
    cert.p_tail = prev
  end
  s.p_prev, s.p_next = nil, nil
end

local function is_unused_ug_back(b, g, u, i, key)
  local rec = b.belts and b.belts[u]
  if not (rec and rec[14] == "underground-belt") then
    return false
  end
  local ln = g and g.ln and g.ln[key]
  if ln then
    return ln[1] == 8
  end
  return i >= 3 and rec[1] and rec[1].valid and rec[1].belt_to_ground_type == "output"
end

local function lane_count_of(b, sid)
  if sid > 0 then
    local g = b.grp
    local keys = g and g.mem[sid]
    return keys and #keys or 0
  end
  local u = -sid
  local g = b.grp
  local base = u * LANE_KEYS
  local n = 0
  for i = 1, LANE_KEYS do
    local key = base + i
    if b.lanes[key] and not (g and g.gid and g.gid[key]) and not is_unused_ug_back(b, g, u, i, key) then
      n = n + 1
    end
  end
  return n
end

local function is_unc(score, high)
  return score < high
end

local function apply_unc_delta(cert, sid, old_u, old_lanes, new_u, new_lanes)
  if old_u then
    cert.unc_lanes = math_max(0, (cert.unc_lanes or 0) - old_lanes)
    if sid > 0 then
      cert.unc_grp = math_max(0, (cert.unc_grp or 0) - 1)
    end
  end
  if new_u then
    cert.unc_lanes = (cert.unc_lanes or 0) + new_lanes
    if sid > 0 then
      cert.unc_grp = (cert.unc_grp or 0) + 1
    end
  end
end

local function set_score(cert, s, new_score, high)
  high = high or cert.high or cert_high_val()
  local clamped = clamp(floor(new_score), 0, SCORE_MAX)
  local old_score = s.score
  local old_u = is_unc(old_score, high)
  local new_u = is_unc(clamped, high)
  if old_u ~= new_u then
    apply_unc_delta(cert, s.sid, old_u, s.lanes or 0, new_u, s.lanes or 0)
  end
  s.score = clamped
  local nb = band_of(clamped)
  if nb ~= s.band then
    unlink_band(cert, s)
    link_band(cert, s, nb)
  end
end

local function update_lanes(b, cert, s, high)
  high = high or cert.high or cert_high_val()
  local new_lanes = lane_count_of(b, s.sid)
  local old_lanes = s.lanes or 0
  if new_lanes == old_lanes then
    return
  end
  local unc = is_unc(s.score, high)
  if unc then
    apply_unc_delta(cert, s.sid, true, old_lanes, true, new_lanes)
  end
  s.lanes = new_lanes
end

local function remove_sub(cert, sid)
  local s = cert.sub[sid]
  if not s then
    return
  end
  local high = cert.high or cert_high_val()
  if is_unc(s.score, high) then
    apply_unc_delta(cert, sid, true, s.lanes or 0, false, 0)
  end
  cert_sched.remove_sub(cert, s)
  unlink_pend(cert, s)
  unlink_age(cert, s)
  unlink_band(cert, s)
  cert.sub[sid] = nil
end

local function clear_pend(cert, s)
  unlink_pend(cert, s)
  s.pend_t = nil
  s.pend_dirty_t = nil
end

local function wake_sched_unit(b, u)
  if cert034() and b and b.cert and b.cert.sched then
    cert_sched.wake_unit(b, u)
  end
end

local function wake_sched_sub(b, s)
  if not (cert034() and b and s and b.cert and b.cert.sched) then
    return
  end
  if s.sid < 0 then
    cert_sched.wake_unit(b, -s.sid)
    return
  end
  local g = b.grp
  local keys = g and g.mem and g.mem[s.sid]
  if not keys then
    return
  end
  for i = 1, #keys do
    cert_sched.wake_unit(b, unit_of(keys[i]))
  end
end

local function recount_uncertain(b, cert, high)
  cert.high = high
  local ug, ul = 0, 0
  local use_sched = cert034() and cert.sched ~= nil
  local cur = cert.a_head
  while cur ~= nil do
    local s = cert.sub[cur]
    if s then
      s.lanes = lane_count_of(b, s.sid)
      if is_unc(s.score, high) then
        ul = ul + s.lanes
        if s.sid > 0 then
          ug = ug + 1
        end
        if use_sched then
          wake_sched_sub(b, s)
        end
      end
      cur = s.a_next
    else
      break
    end
  end
  cert.unc_grp = ug
  cert.unc_lanes = ul
end

-- `b.belt_actors[belt_u]` in `belt_us`, sorted (no `pairs()` order in what follows); returns how many. That
-- index is kept as inserters come and go. A list made anew from every inserter after each change cost
-- about 300 ms in the tick a belt of a large base was turned.
local function belt_actor_units(b, belt_u)
  local ba = H.ensure_belt_actors(b)
  local map = ba and ba[belt_u]
  local n = 0
  if map then
    for au in pairs(map) do
      n = n + 1
      belt_us[n] = au
    end
  end
  for i = #belt_us, n + 1, -1 do
    belt_us[i] = nil
  end
  if n > 1 then
    table.sort(belt_us)
  end
  return n
end

local function actor_covered_for_unit(b, au, a, belt_u)
  if O.cert_v2 then
    if H.anchor and H.anchor.covered and H.anchor.covered(b, au) then
      return true
    end
    if H.hand and H.hand.covered and H.hand.covered(b, au) then
      return true
    end
  end
  if a[4] then
    return H.sched ~= nil and H.sched.on() and H.sched.has(b, au)
  end
  if H.sched and H.sched.mach_has(b, au) then
    return true
  end
  if H.put_told and H.put_told(a) then
    return true
  end
  if not (H.hand and H.hand.on()) then
    return false
  end
  if a.hg == false or a.sp == false then
    return false
  end
  local takes_u = (a[2] == belt_u)
  if takes_u and O.hand_takes == false then
    return false
  end
  -- An inserter holding an item without a live tracked swing (`a.hs`) cannot predict its drop reliably.
  if (a[5] or 0) > 0 and not a.hs then
    return false
  end
  return true
end

local function unit_coverage(b, u)
  local rec = b.belts and b.belts[u]
  if not rec then
    return false, false
  end
  if b.iset and b.iset[u] then
    return false, true
  end
  if b.cset and b.cset[u] then
    return false, false
  end
  local t = rec[14]
  if t == "loader" or t == "loader-1x1" then
    if not (H.sched and H.sched.on() and H.sched.loader_skip(b, u, rec)) then
      return false, false
    end
  elseif t == "splitter" or t == "lane-splitter" then
    if H.pflow and H.pflow.on() and H.pflow.steady(b, u) then
      -- Covered by pflow steady packed prediction.
    elseif not (H.splitq and H.splitq.on()) then
      return false, false
    elseif O.cert_v2 and H.splitq.steady then
      if not H.splitq.steady(b, u) then
        return false, false
      end
    else
      local max_side = (t == "lane-splitter") and 0 or 1
      for side = 0, max_side do
        if not H.splitq.quiet_side(b, u, rec, side) then
          return false, false
        end
      end
    end
  end
  local actors = b.actors
  for i = 1, belt_actor_units(b, u) do
    local au = belt_us[i]
    local a = actors[au]
    if a and a[1] and a[1].valid and not actor_covered_for_unit(b, au, a, u) then
      return false, false
    end
  end
  return true, false
end

local function check_unit_with_ins(b, u, skip_u)
  local cov, leads_in = unit_coverage(b, u)
  local rec = b.belts and b.belts[u]
  local ins = rec and rec[8]
  if ins then
    for j = 1, #ins do
      local iu = ins[j]
      if not (skip_u and skip_u[iu]) then
        local irec = b.belts[iu]
        if not irec then
          leads_in = true
          cov = false
        else
          local uok = unit_coverage(b, iu)
          if not uok then
            cov = false
          end
        end
      end
    end
  end
  return cov, leads_in
end

local function eval_coverage(b, cert, s)
  local high = cert.high or cert_high_val()
  local cov = true
  local leads_in = false
  if s.sid > 0 then
    local g = b.grp
    local keys = g and g.mem[s.sid]
    if not keys or #keys == 0 then
      cov = false
    elseif O.cert_v2 and O.hrun_compress and H.group_sum and H.group_sum.hrun_active and H.group_sum.hrun_active(b, s.sid) then
      local back_u = unit_of(keys[#keys])
      if b.iset and b.iset[back_u] then
        cov = false
        leads_in = true
      else
        cov = true
      end
    else
      local seen_u = {}
      for i = 1, #keys do
        local u = unit_of(keys[i])
        if not seen_u[u] then
          seen_u[u] = true
        end
      end
      local checked_u = {}
      for i = 1, #keys do
        local u = unit_of(keys[i])
        if not checked_u[u] then
          checked_u[u] = true
          local ucov, uli = check_unit_with_ins(b, u, seen_u)
          if uli then
            leads_in = true
          end
          if not ucov then
            cov = false
            if leads_in then
              break
            end
          end
        end
      end
    end
  else
    cov, leads_in = check_unit_with_ins(b, -s.sid, nil)
  end
  s.cov = cov and 1 or 0
  s.leads_in = leads_in or false
  if not cov then
    wake_sched_sub(b, s)
  end
  local cap = score_cap(s, high)
  if s.score > cap then
    set_score(cert, s, cap, high)
  end
end

local function ensure_sub(b, cert, sid, now, init_score)
  local s = cert.sub[sid]
  local high = cert.high or cert_high_val()
  if s then
    update_lanes(b, cert, s, high)
    return s, false
  end
  local lanes = lane_count_of(b, sid)
  local sc = clamp(floor(init_score or CERT_INIT), 0, SCORE_MAX)
  local b_idx = band_of(sc)
  s = {
    sid = sid,
    score = sc,
    cov = 0,
    band = b_idx,
    b_prev = nil,
    b_next = nil,
    a_prev = nil,
    a_next = nil,
    p_prev = nil,
    p_next = nil,
    load_t = now,
    check_t = now,
    ok_t = 0,
    dirty_t = now,
    pend_t = nil,
    pend_dirty_t = nil,
    fail_streak = 0,
    leads_in = false,
    lanes = lanes,
    iv = 24,
  }
  cert.sub[sid] = s
  link_band(cert, s, b_idx)
  insert_age_sorted(cert, s)
  if is_unc(sc, high) then
    apply_unc_delta(cert, sid, false, 0, true, lanes)
  end
  eval_coverage(b, cert, s)
  return s, true
end

local function new_cert_state(high)
  return {
    sub = {},
    bands_h = {},
    bands_t = {},
    a_head = nil,
    a_tail = nil,
    p_head = nil,
    p_tail = nil,
    drift_q = {},
    dq_h = 1,
    unc_grp = 0,
    unc_lanes = 0,
    checks = 0,
    ok = 0,
    drift = 0,
    lat_max = 0,
    high = high,
  }
end

local function ensure_cert(b)
  local high = cert_high_val()
  if b.cert then
    if b.cert.high ~= high then
      recount_uncertain(b, b.cert, high)
    end
    return b.cert
  end
  local cert = new_cert_state(high)
  b.cert = cert
  local now = now_tick()
  -- Backfill deterministically if enabled mid-run with belts already loaded.
  local g = b.grp
  if g and g.mem then
    for _, id in ipairs(sorted_keys(g.mem)) do
      ensure_sub(b, cert, id, now, CERT_INIT)
    end
  end
  if b.belts then
    for _, u in ipairs(sorted_keys(b.belts)) do
      local need = false
      local base = u * LANE_KEYS
      for i = 1, LANE_KEYS do
        local key = base + i
        if b.lanes[key] and not is_unused_ug_back(b, g, u, i, key) and not (g and g.gid and g.gid[key]) then
          need = true
          break
        end
      end
      if need then
        ensure_sub(b, cert, -u, now, CERT_INIT)
      end
    end
  end
  return cert
end

local function all_lanes_grouped(b, u)
  local g = b.grp
  if not (g and g.gid) then
    return false
  end
  local base = u * LANE_KEYS
  local any = false
  for i = 1, LANE_KEYS do
    local key = base + i
    if b.lanes[key] and not is_unused_ug_back(b, g, u, i, key) then
      any = true
      if not g.gid[key] then
        return false
      end
    end
  end
  return any
end

-- Collect unique affected subject ids (`gid` for grouped lanes + `-u` if ungrouped) deterministically.
local cert_sub_out = {}
local cert_sub_seen = {}
local function subjects_for_unit(b, cert, u)
  local n = 0
  local g = b.grp
  local base = u * LANE_KEYS
  for i = 1, LANE_KEYS do
    local key = base + i
    local gid = g and g.gid and g.gid[key]
    if gid and cert.sub[gid] and not cert_sub_seen[gid] then
      cert_sub_seen[gid] = true
      n = n + 1
      cert_sub_out[n] = gid
    end
  end
  for i = 1, n do
    cert_sub_seen[cert_sub_out[i]] = nil
  end
  if cert.sub[-u] then
    n = n + 1
    cert_sub_out[n] = -u
  end
  for i = #cert_sub_out, n + 1, -1 do
    cert_sub_out[i] = nil
  end
  return cert_sub_out
end

local function refresh_unit_and_downstream(b, cert, u)
  local sids = subjects_for_unit(b, cert, u)
  for _, sid in ipairs(sids) do
    eval_coverage(b, cert, cert.sub[sid])
  end
  local rec = b.belts and b.belts[u]
  for _, du in ipairs(rec and rec[7] or {}) do
    for _, sid in ipairs(subjects_for_unit(b, cert, du)) do
      eval_coverage(b, cert, cert.sub[sid])
    end
  end
end

local function wake_unit_now(b, u, side)
  if not (b and u) then
    return
  end
  wake_sched_unit(b, u)
  if b.wake then
    if cert034() and side ~= nil and O.det_split then
      if H.mark_wake_side then
        H.mark_wake_side(b, u, side, "bre")
      else
        b.wake[u] = true
        local br = b.belts and b.belts[u]
        if not br or br[14] == "splitter" or br[14] == "lane-splitter" then
          b.wake_side = b.wake_side or {}
          local bit = side == 0 and 1 or 2
          local prev = b.wake_side[u] or 0
          if prev == 0 then
            b.wake_side[u] = bit
          elseif prev ~= bit then
            b.wake_side[u] = 3
          end
        elseif b.wake_side then
          b.wake_side[u] = nil
        end
      end
    else
      b.wake[u] = true
      if b.wake_side then b.wake_side[u] = nil end
    end
  end
  local rec = b.belts and b.belts[u]
  if rec then
    rec[13] = nil
  end
end

local function wake_subject_belts(b, s, scope_u, scope_side)
  if not (b and s) then
    return
  end
  if s.sid < 0 then
    local u = -s.sid
    wake_unit_now(b, u, (scope_u == nil or scope_u == u) and scope_side or nil)
    return
  end
  local g = b.grp
  local keys = g and g.mem and g.mem[s.sid]
  if not keys then
    return
  end
  local seen = {}
  for i = 1, #keys do
    local u = unit_of(keys[i])
    if not seen[u] then
      seen[u] = true
      wake_unit_now(b, u, (scope_u == u) and scope_side or nil)
    end
  end
end

local function queue_drift_check(cert, s, now)
  if not (cert and s) then
    return
  end
  local due = now + 6
  if not s.drift_due or due < s.drift_due then
    s.drift_due = due
  end
  if not s.in_dq then
    local dq = cert.drift_q
    if not dq then
      dq = {}
      cert.drift_q = dq
      cert.dq_h = 1
    end
    dq[#dq + 1] = s.sid
    s.in_dq = true
  end
end

local function soft_drop_sub(b, cert, s, now)
  if cert034() then
    cert_sched.undefer_sub(cert, s, unlink_age, insert_age_sorted)
    wake_sched_sub(b, s)
  end
  local high = cert.high or cert_high_val()
  clear_pend(cert, s)
  s.grp_i = nil
  s.cov = 0
  s.iv = 12
  local cap = score_cap(s, high)
  local next_s = math_max(DROP_SOFT_FLOOR, s.score - DROP_SOFT)
  if next_s > cap then
    next_s = cap
  end
  set_score(cert, s, next_s, high)
  if (s.dirty_t or 0) == 0 then
    s.dirty_t = now
  end
end

local function hard_drop_sub(b, cert, s, cap_score, now, streak, scope_u, scope_side)
  if cert034() then
    cert_sched.undefer_sub(cert, s, unlink_age, insert_age_sorted)
    wake_sched_sub(b, s)
  end
  clear_pend(cert, s)
  s.grp_i = nil
  s.iv = 12
  set_score(cert, s, math_min(s.score, cap_score), cert.high)
  if (s.dirty_t or 0) == 0 then
    s.dirty_t = now
  end
  if streak then
    s.fail_streak = (s.fail_streak or 0) + 1
    s.drift_t = now
    queue_drift_check(cert, s, now)
    wake_subject_belts(b, s, scope_u, scope_side)
  end
end

local function propagate_downstream(b, cert, src_u, now)
  if not (O.cert_v2 and cert and src_u) then
    return
  end
  local rec = b.belts and b.belts[src_u]
  if not (rec and rec[7]) then
    return
  end
  local high = cert.high or cert_high_val()
  local seen_sid = {}
  local targets = {}
  for _, du in ipairs(rec[7]) do
    wake_sched_unit(b, du)
    for _, dsid in ipairs(subjects_for_unit(b, cert, du)) do
      if not seen_sid[dsid] then
        seen_sid[dsid] = true
        targets[#targets + 1] = dsid
      end
    end
  end
  table.sort(targets)
  for i = 1, #targets do
    local ds = cert.sub[targets[i]]
    if ds then
      if cert034() then
        cert_sched.undefer_sub(cert, ds, unlink_age, insert_age_sorted)
      end
      clear_pend(cert, ds)
      ds.grp_i = nil
      ds.iv = 12
      set_score(cert, ds, math_max(0, (ds.score or 0) - 250), high)
      if (ds.dirty_t or 0) == 0 then
        ds.dirty_t = now
      end
      eval_coverage(b, cert, ds)
      wake_subject_belts(b, ds)
    end
  end
end

function M.begin(b)
  if not M.on(b) then
    return false
  end
  ensure_cert(b)
  return true
end

function M.reset()
  cert_sched.reset()
end

function M.on_load_belt(b, unit, rec, had_old, cfg_changed)
  if not M.on(b) then
    return
  end
  local cert = ensure_cert(b)
  wake_sched_unit(b, unit)
  local now = now_tick()
  local high = cert.high or cert_high_val()
  if not all_lanes_grouped(b, unit) then
    local s, is_new = ensure_sub(b, cert, -unit, now, CERT_INIT)
    if not is_new and had_old then
      hard_drop_sub(b, cert, s, DROP_BUILT, now, false)
    end
    eval_coverage(b, cert, s)
  end
  if cfg_changed then
    M.on_configured(b, unit)
  end
  -- Upstream load may clear `leads_in` or make downstream belts dirty.
  for _, du in ipairs(rec and rec[7] or {}) do
    wake_sched_unit(b, du)
    for _, sid in ipairs(subjects_for_unit(b, cert, du)) do
      local ds = cert.sub[sid]
      if ds then
        eval_coverage(b, cert, ds)
        if not had_old then
          hard_drop_sub(b, cert, ds, DROP_BUILT, now, false)
        end
      end
    end
  end
  -- If an already-grouped lane reloaded in place, update its group coverage too.
  for _, sid in ipairs(subjects_for_unit(b, cert, unit)) do
    if sid > 0 then
      local gs = cert.sub[sid]
      update_lanes(b, cert, gs, high)
      if had_old then
        hard_drop_sub(b, cert, gs, DROP_BUILT, now, false)
      end
      eval_coverage(b, cert, gs)
    end
  end
end

function M.on_drop_belt(b, unit, rec)
  if not M.on(b) or not b.cert then
    return
  end
  local cert = b.cert
  if cert.sched then
    cert_sched.drop_unit(b, unit)
  end
  remove_sub(cert, -unit)
  local now = now_tick()
  for _, du in ipairs(rec and rec[7] or {}) do
    wake_sched_unit(b, du)
    for _, sid in ipairs(subjects_for_unit(b, cert, du)) do
      local ds = cert.sub[sid]
      if ds then
        hard_drop_sub(b, cert, ds, DROP_BUILT, now, false)
        eval_coverage(b, cert, ds)
      end
    end
  end
  for _, pu in ipairs(rec and rec[8] or {}) do
    wake_sched_unit(b, pu)
  end
end

function M.group_dissolved(b, g, id)
  if not M.on(b) or not b.cert then
    return
  end
  local cert = b.cert
  local gs = cert.sub[id]
  if not gs then
    return
  end
  local now = now_tick()
  local keys = g and g.mem[id]
  local snap_score = math_min(gs.score, SHAPE_CAP)
  local snap_load = gs.load_t
  local snap_check = gs.check_t
  local snap_ok = gs.ok_t
  local snap_dirty = gs.dirty_t or 0
  local snap_fail = gs.fail_streak or 0
  remove_sub(cert, id)
  -- Move live surviving belts whose lanes are no longer all grouped back into `sub[-u]` preserving earliest `dirty_t`.
  if keys then
    local seen_u = {}
    for i = 1, #keys do
      local key = keys[i]
      local u = unit_of(key)
      if not seen_u[u] and b.belts[u] and not all_lanes_grouped(b, u) then
        seen_u[u] = true
        local us, is_new = ensure_sub(b, cert, -u, now, snap_score)
        if is_new then
          us.load_t = snap_load
          us.check_t = snap_check
          unlink_age(cert, us)
          insert_age_sorted(cert, us)
          us.ok_t = snap_ok
          us.dirty_t = snap_dirty > 0 and snap_dirty or now
          us.fail_streak = snap_fail
        else
          hard_drop_sub(b, cert, us, math_min(us.score, snap_score), now, false)
          us.load_t = math_min(us.load_t, snap_load)
          if snap_check < us.check_t then
            us.check_t = snap_check
            unlink_age(cert, us)
            insert_age_sorted(cert, us)
          end
          if snap_dirty > 0 and ((us.dirty_t or 0) == 0 or snap_dirty < us.dirty_t) then
            us.dirty_t = snap_dirty
          end
          us.fail_streak = math_max(us.fail_streak or 0, snap_fail)
        end
        eval_coverage(b, cert, us)
      end
    end
  end
end

function M.group_formed(b, g, id)
  if not M.on(b) then
    return
  end
  local keys = g and g.mem[id]
  if not keys or #keys == 0 then
    return
  end
  local cert = ensure_cert(b)
  local now = now_tick()
  local high = cert.high or cert_high_val()
  local existing = cert.sub[id]
  local min_score = existing and existing.score or SCORE_MAX
  local min_load = existing and existing.load_t or now
  local min_check = existing and existing.check_t or now
  local min_ok = existing and (existing.ok_t or 0) or 0
  local min_dirty = existing and existing.dirty_t or 0
  local max_fail = existing and existing.fail_streak or 0
  local any_source = existing ~= nil

  local seen_u = {}
  local absorb_u = {}
  for i = 1, #keys do
    local u = unit_of(keys[i])
    if not seen_u[u] then
      seen_u[u] = true
      local us = cert.sub[-u]
      if us then
        any_source = true
        if us.score < min_score then
          min_score = us.score
        end
        if us.load_t < min_load then
          min_load = us.load_t
        end
        if us.check_t < min_check then
          min_check = us.check_t
        end
        local uo = us.ok_t or 0
        if uo > 0 and (min_ok == 0 or uo < min_ok) then
          min_ok = uo
        end
        local ud = us.dirty_t or 0
        if ud > 0 and (min_dirty == 0 or ud < min_dirty) then
          min_dirty = ud
        end
        if (us.fail_streak or 0) > max_fail then
          max_fail = us.fail_streak or 0
        end
        if all_lanes_grouped(b, u) then
          absorb_u[#absorb_u + 1] = -u
        else
          update_lanes(b, cert, us, high)
        end
      end
    end
  end
  for i = 1, #absorb_u do
    remove_sub(cert, absorb_u[i])
  end
  local init_score = any_source and math_min(min_score, SHAPE_CAP) or CERT_INIT
  local gs = ensure_sub(b, cert, id, now, init_score)
  clear_pend(cert, gs)
  gs.grp_i = nil
  if any_source then
    set_score(cert, gs, init_score, high)
    gs.load_t = min_load
    gs.check_t = min_check
    unlink_age(cert, gs)
    insert_age_sorted(cert, gs)
    gs.ok_t = min_ok
    gs.dirty_t = min_dirty > 0 and min_dirty or now
    gs.fail_streak = max_fail
  end
  update_lanes(b, cert, gs, high)
  eval_coverage(b, cert, gs)
end

function M.on_built(b, unit)
  if not M.on(b) then
    return
  end
  local cert = ensure_cert(b)
  wake_sched_unit(b, unit)
  local now = now_tick()
  for _, sid in ipairs(subjects_for_unit(b, cert, unit)) do
    local s = cert.sub[sid]
    if s then
      hard_drop_sub(b, cert, s, DROP_BUILT, now, false)
      eval_coverage(b, cert, s)
    end
  end
end

function M.on_configured(b, unit)
  if not M.on(b) then
    return
  end
  local cert = ensure_cert(b)
  wake_sched_unit(b, unit)
  local now = now_tick()
  for _, sid in ipairs(subjects_for_unit(b, cert, unit)) do
    hard_drop_sub(b, cert, cert.sub[sid], DROP_CONFIG, now, false)
  end
  local rec = b.belts and b.belts[unit]
  for _, du in ipairs(rec and rec[7] or {}) do
    wake_sched_unit(b, du)
    for _, sid in ipairs(subjects_for_unit(b, cert, du)) do
      hard_drop_sub(b, cert, cert.sub[sid], DROP_CONFIG, now, false)
    end
  end
end

function M.on_circuit_toggle(b, unit)
  if not M.on(b) then
    return
  end
  local cert = ensure_cert(b)
  wake_sched_unit(b, unit)
  local now = now_tick()
  for _, sid in ipairs(subjects_for_unit(b, cert, unit)) do
    local s = cert.sub[sid]
    if s then
      hard_drop_sub(b, cert, s, DROP_BUILT, now, false)
      eval_coverage(b, cert, s)
    end
  end
end

local function record_drift_sub(b, cert, s, now, scope_u, scope_side)
  if cert034() then
    cert_sched.undefer_sub(cert, s, unlink_age, insert_age_sorted)
    wake_sched_sub(b, s)
  end
  local was_pend = s.pend_t ~= nil
  clear_pend(cert, s)
  s.grp_i = nil
  cert.drift = (cert.drift or 0) + 1
  count_raw("cert_drift")
  -- Preserve `ok + drift <= checks` invariant even when another pending subject later confirms.
  if not was_pend or (cert.ok or 0) + (cert.drift or 0) > (cert.checks or 0) then
    cert.checks = (cert.checks or 0) + 1
    count_raw("cert_checks")
  end
  local origin = (s.dirty_t or 0) > 0 and s.dirty_t
    or ((s.ok_t or 0) > 0 and s.ok_t or (s.load_t or now))
  local lat = math_max(0, now - origin)
  if lat > (cert.lat_max or 0) then
    cert.lat_max = lat
  end
  s.cov = 0
  s.iv = 12
  set_score(cert, s, DROP_MISMATCH, cert.high)
  s.fail_streak = (s.fail_streak or 0) + 1
  s.drift_t = now
  if (s.dirty_t or 0) == 0 then
    s.dirty_t = now
  end
  queue_drift_check(cert, s, now)
  wake_subject_belts(b, s, scope_u, scope_side)
end

function M.on_bre(b, unit, key)
  if not M.on(b) or not b.cert then
    return
  end
  local cert = b.cert
  local now = now_tick()
  local bre_side = nil
  if cert034() and O.det_split and key ~= nil then
    local rec = b.belts and b.belts[unit]
    local bt = rec and rec[14]
    if bt == "lane-splitter" then
      bre_side = 0
    elseif not rec or bt == "splitter" then
      bre_side = ((key - 1) % LANE_KEYS) % 2
    end
  end
  wake_sched_unit(b, unit)
  if O.det_split and O.det_fullread_opt and key ~= nil then
    local g = b.grp
    local gid = g and g.gid and g.gid[key]
    if gid and cert.sub[gid] then
      record_drift_sub(b, cert, cert.sub[gid], now, unit, bre_side)
    elseif cert.sub[-unit] then
      record_drift_sub(b, cert, cert.sub[-unit], now, unit, bre_side)
    end
  else
    for _, sid in ipairs(subjects_for_unit(b, cert, unit)) do
      local s = cert.sub[sid]
      if s then
        record_drift_sub(b, cert, s, now, unit, bre_side)
      end
    end
  end
  propagate_downstream(b, cert, unit, now)
end

function M.on_gre(b, id, cmd_u)
  if cmd_u == 1 then
    return
  end
  if not M.on(b) or not b.cert then
    return
  end
  local cert = b.cert
  local s = id and cert.sub[id]
  if s then
    local now = now_tick()
    record_drift_sub(b, cert, s, now)
    local keys = b.grp and b.grp.mem and b.grp.mem[id]
    if keys and keys[1] then
      propagate_downstream(b, cert, unit_of(keys[1]), now)
    end
  end
end

function M.on_hrun_change(b, id, _active)
  if not M.on(b) or not b.cert or not id then
    return
  end
  local s = b.cert.sub[id]
  if s then
    eval_coverage(b, b.cert, s)
  end
end

function M.on_hrun_break(b, id)
  if not M.on(b) or not b.cert or not id then
    return
  end
  local cert = b.cert
  local s = cert.sub[id]
  local now = now_tick()
  if s then
    hard_drop_sub(b, cert, s, DROP_MISMATCH, now, true)
    eval_coverage(b, cert, s)
  end
  local keys = b.grp and b.grp.mem and b.grp.mem[id]
  if keys and keys[1] then
    propagate_downstream(b, cert, unit_of(keys[1]), now)
  end
end

function M.on_actor_wake(b, belt_unit)
  if not (O.cert_v2 and M.on(b) and b.cert and belt_unit and belt_unit ~= false) then
    return
  end
  local cert = b.cert
  local now = now_tick()
  for _, sid in ipairs(subjects_for_unit(b, cert, belt_unit)) do
    local s = cert.sub[sid]
    if s then
      eval_coverage(b, cert, s)
      if s.cov == 0 then
        s.iv = math_min(s.iv or 24, 24)
        soft_drop_sub(b, cert, s, now)
      end
    end
  end
end

local function soft_drop_belt(b, unit)
  if not M.on(b) or not unit or unit == false then
    return
  end
  local cert = ensure_cert(b)
  wake_sched_unit(b, unit)
  local now = now_tick()
  for _, sid in ipairs(subjects_for_unit(b, cert, unit)) do
    soft_drop_sub(b, cert, cert.sub[sid], now)
  end
end

function M.on_uncovered_actor(b, belt_unit)
  soft_drop_belt(b, belt_unit)
end

function M.on_hand_miss(b, belt_unit)
  soft_drop_belt(b, belt_unit)
  if b.cert then
    propagate_downstream(b, b.cert, belt_unit, now_tick())
  end
end

function M.on_sched_miss(b, belt_unit)
  soft_drop_belt(b, belt_unit)
  if b.cert then
    propagate_downstream(b, b.cert, belt_unit, now_tick())
  end
end

function M.on_splitq_unsettle(b, unit)
  soft_drop_belt(b, unit)
end

function M.on_sig_changed(b, unit)
  soft_drop_belt(b, unit)
end

function M.on_read_put(b, belt_unit)
  if not M.on(b) or not belt_unit or belt_unit == false then
    return
  end
  local cert = ensure_cert(b)
  refresh_unit_and_downstream(b, cert, belt_unit)
end

function M.on_splitq_settled(b, unit)
  if not M.on(b) or not unit then
    return
  end
  local cert = ensure_cert(b)
  refresh_unit_and_downstream(b, cert, unit)
end

function M.on_actor_change(b, pick, drop)
  if not M.on(b) then
    return
  end
  local cert = ensure_cert(b)
  if pick and pick ~= false then
    refresh_unit_and_downstream(b, cert, pick)
  end
  if drop and drop ~= false and drop ~= pick then
    refresh_unit_and_downstream(b, cert, drop)
  end
end

local function apply_confirm(b, cert, s, now)
  local high = cert.high or cert_high_val()
  local pt = s.pend_t or now
  local pdt = s.pend_dirty_t or 0
  clear_pend(cert, s)
  eval_coverage(b, cert, s)
  local cap = score_cap(s, high)
  set_score(cert, s, math_min(cap, s.score + LIFT_CONFIRM), high)
  s.ok_t = now
  s.fail_streak = 0
  local ceil_ticks = math_max(1, floor(tonumber(O.cert_ceil) or 48))
  s.iv = math_min(ceil_ticks, math_max(24, (s.iv or 24) * 2))
  if pdt > 0 then
    local lat = math_max(0, pt - pdt)
    if lat > (cert.lat_max or 0) then
      cert.lat_max = lat
    end
  end
  s.dirty_t = 0
  cert.ok = (cert.ok or 0) + 1
  count_raw("cert_ok")
end

-- Dispatches exact verification read for `s`. Returns `{checked, units, alive}`.
local function mark_checked(cert, s, now, inc_checks)
  if cert034() then
    cert_sched.undefer_sub(cert, s, unlink_age, insert_age_sorted, true)
  end
  s.pend_t = now
  s.pend_dirty_t = s.dirty_t or 0
  s.check_t = now
  s.drift_due = nil
  link_pend(cert, s)
  move_age_tail(cert, s)
  -- Move to tail of its score band so repeated spare-budget checks advance cleanly past pending subjects.
  local band = s.band
  if band ~= nil and cert.bands_t[band] ~= s.sid then
    unlink_band(cert, s)
    link_band(cert, s, band)
  end
  if inc_checks then
    cert.checks = (cert.checks or 0) + 1
    count_raw("cert_checks")
  end
end

local function emit_cert_pc(p, key, now, n, p1, pn, total, fu, bu, mid_pos, hash, S_fn)
  if not (p and (not p.sent or p.sent[key] ~= now) and p.pc) then
    return
  end
  if O.det_dedup_reads and p.sent_sl and p.sent_sl[key] == now then
    return
  end
  local pc = p.pc
  local m = #pc
  pc[m + 1], pc[m + 2], pc[m + 3], pc[m + 4], pc[m + 5], pc[m + 6], pc[m + 7] =
    S_fn(key), S_fn(now), S_fn(n), S_fn(p1), S_fn(pn), fu or 0, bu or 0
  if p.pf then
    local pf = p.pf
    local pm = #pf
    pf[pm + 1], pf[pm + 2], pf[pm + 3], pf[pm + 4], pf[pm + 5] =
      S_fn(key), S_fn(now), S_fn(total or 0), S_fn(mid_pos or -1), S_fn(hash or 0)
  end
  if BS and BS.counts then
    BS.counts.pc = (BS.counts.pc or 0) + 1
  end
end

local function emit_unwatched_pc(line, f, key, now, n, p1, pn, total, p, S_fn)
  local units = 0
  local fu, bu = 0, 0
  local mid_pos, hash = -1, 0
  local packed = (n or 0) > 0 and (n == 1 or pn - p1 == 64 * (n - 1))
  if packed and BS and BS.identity then
    local contents
    if H.get_dc then
      contents = H.get_dc(key, line, f, "cert")
    else
      if O.det_dedup_reads and H.count_dc_api then H.count_dc_api(key, "cert") end
      contents = f and f[3]() or line.get_detailed_contents()
    end
    units = units + n * (H.ITEM_UNITS or 4)
    local cn = contents and #contents or 0
    local first = cn > 0 and contents[1] or nil
    local last = cn > 0 and contents[cn] or nil
    local cfu = first and first.unique_id or nil
    local cbu = last and last.unique_id or nil
    fu = cfu and S_fn(cfu) or 0
    bu = cbu and S_fn(cbu) or 0
    if p and p.pf and H.fixed and cn >= 3 then
      local mid_idx = 2 + ((now + key) % (cn - 2))
      mid_pos = H.fixed(contents[mid_idx].position)
    end
  elseif p and p.pf and H.fixed and (n or 0) >= 3 then
    units = units + 1
    local gip = f and f[2] or line.get_item_position
    local mid_idx = 2 + ((now + key) % (n - 2))
    mid_pos = H.fixed(gip(mid_idx))
  end
  emit_cert_pc(p, key, now, n, p1, pn, total, fu, bu, mid_pos, hash, S_fn)
  return units
end

local function verify_belt_tiered(b, cert, belt, unit, rec, p, now, s)
  if not O.cert_v2 or (s.fail_streak or 0) > 0 or (b.wake and b.wake[unit]) or (b.iset and b.iset[unit]) or (b.oset and b.oset[unit]) then
    return H.drift_check(b, belt, unit, p, true) or 0, false
  end
  local use_034 = cert034()
  local lines = H.lines_of(belt, unit)
  local units = 0
  local any_non_empty = false
  local any_changed = false
  local chg_mask = 0
  local function mark_changed(lane_i)
    any_changed = true
    local bit = ((lane_i - 1) % 2 == 0) and 1 or 2
    if chg_mask == 0 then
      chg_mask = bit
    elseif chg_mask ~= bit then
      chg_mask = 3
    end
  end
  local ins_opt = O.det_split and O.det_fullread_opt and O.det_ins_opt
  if use_034 and not ins_opt and rec and rec[23] and H.next_check then
    units = units + (H.next_check(b, unit, p, "next_fix") or 0)
  end
  local unwatched = use_034 and not (b.wset and b.wset[unit])
  local cur_topo = O.det_split and ((H.cur_topo_of and H.cur_topo_of(b, rec)) or (b.topo_gen or 0)) or nil
  local S_fn = S or identity_fn
  for i = 1, #lines do
    local key = unit * LANE_KEYS + i
    local lr = b.lanes[key]
    if lr then
      if (ins_opt or use_034) and lr[5] == now then
        -- Already read in full this tick.
      else
        local line = lines[i]
        local f = H.fns(lines, i)
        local n, p1, pn, total = H.check_line(line, f)
        if H.mark then H.mark(key, "certainty", n) end
        units = units + 2
        if n ~= (lr[1] or 0) or p1 ~= (lr[2] or -1) or pn ~= (lr[3] or -1) or total ~= (lr[4] or 0) then
          if unwatched then
            -- Normal phase/count motion on unwatched belts: emit pc/pu drift check and let client `bre` report genuine drift.
            lr[6] = now
            units = units + emit_unwatched_pc(line, f, key, now, n, p1, pn, total, p, S_fn)
          else
            mark_changed(i)
            units = units + H.read_lane(b, belt, unit, i, lines, false, p, n, p1, pn, total, "cert")
          end
        elseif ins_opt then
          lr[6] = now
          local lane_escalated = false
          local fu, bu = 0, 0
          local mid_pos, hash = -1, 0
          if (n or 0) > 0 then
            local packed = (n == 1 or pn - p1 == 64 * (n - 1))
            if packed and BS and BS.identity then
              local contents
              if H.get_dc then
                contents = H.get_dc(key, line, f, "cert")
              else
                if O.det_dedup_reads and H.count_dc_api then H.count_dc_api(key, "cert") end
                contents = f and f[3]() or line.get_detailed_contents()
              end
              units = units + n * (H.ITEM_UNITS or 4)
              local cn = contents and #contents or 0
              local first = cn > 0 and contents[1] or nil
              local last = cn > 0 and contents[cn] or nil
              local cfu = first and first.unique_id or nil
              local cbu = last and last.unique_id or nil
              if cn ~= n or (lr[10] ~= nil and cfu ~= lr[10]) or (lr[11] ~= nil and cbu ~= lr[11]) then
                lane_escalated = true
              elseif O.det_graduated_verify and type(lr[17]) == "number" and lr[17] > 0 then
                if not stack_matches(first and first.stack, lr[17], lr[18])
                    or (n > 1 and not stack_matches(last and last.stack, lr[17], lr[18])) then
                  lane_escalated = true
                end
              end
              if lane_escalated then
                mark_changed(i)
                units = units + H.read_lane(b, belt, unit, i, lines, false, p, n, p1, pn, total, "cert", contents)
              else
                fu = cfu and S_fn(cfu) or 0
                bu = cbu and S_fn(cbu) or 0
                if p and p.pf and cn >= 3 then
                  local mid_idx = 2 + ((now + key) % (cn - 2))
                  mid_pos = H.fixed(contents[mid_idx].position)
                end
              end
            else
              if O.det_graduated_verify and H.grad then
                local ok3, f_name, f_cnt, b_name, b_cnt = H.grad.probe_l3_ends(line, n, true, f, total)
                if not ok3 then
                  lane_escalated = true
                elseif type(lr[17]) == "number" and lr[17] > 0 then
                  if registry.item_id(f_name) ~= lr[17] or registry.item_id(b_name) ~= lr[17] then
                    lane_escalated = true
                  elseif type(lr[18]) == "number" and lr[18] > 0 and (f_cnt ~= lr[18] or b_cnt ~= lr[18]) then
                    lane_escalated = true
                  end
                end
              end
              if lane_escalated then
                mark_changed(i)
                units = units + H.read_lane(b, belt, unit, i, lines, false, p, n, p1, pn, total, "cert")
              elseif p and p.pf and n >= 3 then
                units = units + 1
                local gip = f and f[2] or line.get_item_position
                local mid_idx = 2 + ((now + key) % (n - 2))
                mid_pos = H.fixed(gip(mid_idx))
              end
            end
          end
          if not lane_escalated then
            if cur_topo ~= nil and lr._topo ~= cur_topo then
              lr._topo = cur_topo
            end
            if p and p.sent[key] ~= now and not (O.det_dedup_reads and p.sent_sl and p.sent_sl[key] == now) and p.pc then
            local pc = p.pc
            local m = #pc
            pc[m + 1], pc[m + 2], pc[m + 3], pc[m + 4], pc[m + 5], pc[m + 6], pc[m + 7] =
              S_fn(key), S_fn(now), S_fn(n), S_fn(p1), S_fn(pn), fu, bu
            if p.pf then
              local pf = p.pf
              local pm = #pf
              pf[pm + 1], pf[pm + 2], pf[pm + 3], pf[pm + 4], pf[pm + 5] =
                S_fn(key), S_fn(now), S_fn(total or 0), S_fn(mid_pos), S_fn(hash)
            end
            if BS and BS.counts then
              BS.counts.pc = (BS.counts.pc or 0) + 1
              BS.counts.det_pc_sent = (BS.counts.det_pc_sent or 0) + 1
            end
          end
          end -- not lane_escalated
        elseif use_034 then
          lr[6] = now
          if (n or 0) > 0 then
            any_non_empty = true
          else
            emit_cert_pc(p, key, now, n, p1, pn, total, 0, 0, -1, 0, S_fn)
          end
        else
          lr[6] = now
          if (n or 0) > 0 then
            any_non_empty = true
          elseif p and p.sent[key] ~= now and p.pc then
            local pc = p.pc
            local m = #pc
            pc[m + 1], pc[m + 2], pc[m + 3], pc[m + 4], pc[m + 5], pc[m + 6], pc[m + 7] =
              S_fn(key), S_fn(now), S_fn(n), S_fn(p1), S_fn(pn), 0, 0
            if p.pf then
              local pf = p.pf
              local pm = #pf
              pf[pm + 1], pf[pm + 2], pf[pm + 3], pf[pm + 4], pf[pm + 5] =
                S_fn(key), S_fn(now), S_fn(total or 0), S_fn(-1), S_fn(0)
            end
            if BS and BS.counts then
              BS.counts.pc = (BS.counts.pc or 0) + 1
            end
          end
        end
      end
    end
  end
  if any_changed then
    local scope_u, scope_side
    if use_034 and O.det_split and lines.input > 0 and (chg_mask == 1 or chg_mask == 2) then
      scope_u, scope_side = unit, (chg_mask == 1 and 0 or 1)
    end
    hard_drop_sub(b, cert, s, DROP_MISMATCH, now, true, scope_u, scope_side)
    propagate_downstream(b, cert, unit, now)
    return units, true
  end
  if any_non_empty and not ins_opt then
    local du = H.drift_check(b, belt, unit, p, true) or 0
    return units + du, false
  end
  return units, false
end

local function dispatch_check(b, cert, s, p, now, max_u)
  local c = client_for(b)
  local units = 0
  local finished = true
  local broke = false
  if s.sid > 0 then
    local id = s.sid
    local g = b.grp
    local keys = g and g.mem[id]
    if not (keys and #keys > 0) then
      remove_sub(cert, id)
      return false, 0, false
    end
    eval_coverage(b, cert, s)
    if (s.fail_streak or 0) > 0 and O.grp_read and c and c.gr and H.group_read and H.group_read.emit_one
        and not (O.det_split and O.det_fullread_opt and O.det_ins_opt and O.det_graduated_verify and (s.fail_streak or 0) == 1) then
      units = H.group_read.emit_one(b, id, p) or 0
    elseif O.cert_v2 and O.hrun_compress and H.group_sum and H.group_sum.hrun_active and H.group_sum.hrun_active(b, id) then
      local ok_hr, u_hr = H.group_sum.hrun_check(b, id, p, now, true)
      units = u_hr or 0
      broke = not ok_hr
    elseif O.grp_sum and c and c.gs and g.sent and g.sent[id] and (s.fail_streak or 0) == 0 then
      units = H.group_sum.check_one(b, id, p, false) or 0
    else
      local seen_u = {}
      local start_i = s.grp_i or 1
      if start_i > #keys then
        start_i = 1
      end
      for i = start_i, #keys do
        local u = unit_of(keys[i])
        if not seen_u[u] then
          if max_u and units >= max_u then
            s.grp_i = i
            finished = false
            break
          end
          seen_u[u] = true
          local rec = b.belts and b.belts[u]
          if rec and rec[1] and rec[1].valid then
            local bu, bb = verify_belt_tiered(b, cert, rec[1], u, rec, p, now, s)
            units = units + bu
            if bb then
              broke = true
            end
          end
        end
      end
      if finished then
        s.grp_i = nil
      end
    end
  else
    local u = -s.sid
    local rec = b.belts and b.belts[u]
    if not (rec and rec[1] and rec[1].valid) then
      remove_sub(cert, s.sid)
      return false, 0, false
    end
    eval_coverage(b, cert, s)
    if O.cert_v2 and (rec[14] == "splitter" or rec[14] == "lane-splitter") and (s.fail_streak or 0) == 0 then
      if H.splitq and H.splitq.steady and H.splitq.steady(b, u) and rec.sq and rec.sq[1] and rec.sq[1].st ~= nil then
        local ok_sq, u_sq = H.splitq.checkpoint(b, u, rec, nil, H.lines_of(rec[1], u), now, p, true)
        units = u_sq or 0
        broke = not ok_sq
      elseif H.pflow and H.pflow.on() and H.pflow.steady(b, u) then
        local ok_pf, u_pf = H.pflow.checkpoint(b, u, rec, H.lines_of(rec[1], u), now, p)
        units = u_pf or 0
        broke = not ok_pf
      else
        units, broke = verify_belt_tiered(b, cert, rec[1], u, rec, p, now, s)
      end
    else
      units, broke = verify_belt_tiered(b, cert, rec[1], u, rec, p, now, s)
    end
  end
  if finished and not broke then
    mark_checked(cert, s, now, true)
  elseif finished and broke then
    if cert034() then
      cert_sched.undefer_sub(cert, s, unlink_age, insert_age_sorted, true)
      wake_sched_sub(b, s)
    end
    s.check_t = now
    move_age_tail(cert, s)
  end
  note_count("corr_cert_audit", 1)
  return true, units, true
end

function M.on_gr_served(b, id)
  if not M.on(b) or not b.cert or not id then
    return
  end
  local cert = b.cert
  local s = cert.sub[id]
  local now = now_tick()
  if not s or s.pend_t == now then
    return
  end
  local was_pend = s.pend_t ~= nil
  clear_pend(cert, s)
  mark_checked(cert, s, now, not was_pend)
end

local function is_loading(b)
  if b.scanning then
    return true
  end
  if b.load and #b.load > 0 then
    return true
  end
  if b.reload and #b.reload > 0 then
    return true
  end
  local sc = b.scan
  if sc and (b.load_i or 1) <= (sc.n or 0) and not (b.edge and (sc.rings[b.load_i or 1] or 0) >= b.edge) then
    return true
  end
  return false
end

local function has_pending_asks(b)
  if b.breq and (b.breh or 1) <= #b.breq then
    return true
  end
  if b.bre and next(b.bre) ~= nil then
    return true
  end
  if b.req and next(b.req) ~= nil then
    return true
  end
  local f = storage and storage.f3d
  if f and f.reqs and #f.reqs > 0 then
    return true
  end
  if b.grp and b.grp.grq and #b.grp.grq > 0 then
    return true
  end
  return false
end

local function next_band_candidate(b, cert, high, now, ceil_ticks, confirm)
  local use_034 = cert034()
  local max_band = band_of(math_max(0, high - 1))
  for bi = 0, max_band do
    local sid = cert.bands_h[bi]
    while sid ~= nil do
      local s = cert.sub[sid]
      local nxt = s and s.b_next or nil
      if s and s.score < high and s.pend_t == nil then
        if use_034 and cert_sched.is_pflow_deferred(b, s, now, ceil_ticks) then
          -- Respect pflow adaptive next_v while steady and fail_streak == 0.
        elseif O.cert_v2 and (s.fail_streak or 0) == 0 and (s.dirty_t or 0) == 0 and s.score >= score_cap(s, high) then
          if now - (s.cov_t or s.check_t or 0) >= confirm then
            s.cov_t = now
            eval_coverage(b, cert, s)
          end
          if s.score < score_cap(s, high) or now - (s.check_t or 0) >= math_min(ceil_ticks, s.iv or 24) then
            return s
          end
        else
          return s
        end
      end
      sid = nxt
    end
  end
  return nil
end

local function next_due_certified(b, cert, high, now, max_iv)
  local use_034 = cert034()
  local cur = cert.a_head
  while cur ~= nil do
    local s = cert.sub[cur]
    if not s then
      break
    end
    if s.pend_t == nil and s.score >= high then
      if use_034 and cert_sched.is_pflow_deferred(b, s, now, max_iv) then
        -- Respect pflow adaptive next_v while steady and fail_streak == 0.
      else
        local iv = math_min(max_iv, math_max(24, s.iv or 24))
        if now - (s.check_t or 0) >= iv then
          return s
        end
      end
    end
    cur = s.a_next
  end
  return nil
end

local function subjects_steady(b, cert, u)
  local high = cert.high or cert_high_val()
  local now = now_tick()
  local ceil_ticks = math_max(1, floor(tonumber(O.cert_ceil) or 48))
  local drift_win = math_max(48, ceil_ticks)
  local sids = subjects_for_unit(b, cert, u)
  if #sids == 0 then
    return false
  end
  for _, sid in ipairs(sids) do
    local s = cert.sub[sid]
    if not s or s.score < high or s.cov ~= 1 or (s.fail_streak or 0) > 0
        or (s.dirty_t or 0) > 0 or s.pend_t ~= nil
        or (s.drift_t ~= nil and now - s.drift_t <= drift_win) then
      return false
    end
  end
  return true
end

function M.unit_steady(b, u)
  if not (M.on(b) and b.cert and u) then
    return false
  end
  if (b.wake and b.wake[u]) or (b.iset and b.iset[u]) or (b.oset and b.oset[u]) then
    return false
  end
  return subjects_steady(b, b.cert, u)
end

function M.skip_watch(b, u)
  if not (O.cert_v2 and M.on(b) and b.cert and u) then
    return false
  end
  if cert034() then
    return cert_sched.skip_watch(b, u)
  end
  if (b.wake and b.wake[u]) or (b.iset and b.iset[u]) or (b.oset and b.oset[u]) then
    return false
  end
  local rec = b.belts and b.belts[u]
  if not rec or rec[19] or rec[5] or rec[18] then
    return false
  end
  local ins = rec[8]
  if ins then
    for j = 1, #ins do
      local pr = b.belts[ins[j]]
      if pr and (pr[14] == "splitter" or pr[14] == "lane-splitter") then
        return false
      end
    end
  end
  local bt = rec[14]
  if bt == "splitter" or bt == "lane-splitter" then
    if rec.sh0 or rec.sh1 then
      return false
    end
    local sx0 = b.sxp and b.sxp[u * 2]
    local sx1 = b.sxp and b.sxp[u * 2 + 1]
    if (sx0 and ((sx0[1] or 0) ~= 0 or (sx0[2] or 0) ~= 0))
        or (sx1 and ((sx1[1] or 0) ~= 0 or (sx1[2] or 0) ~= 0)) then
      return false
    end
    if H.splitq and H.splitq.due_ready and H.splitq.due_ready(rec, now_tick()) then
      return false
    end
    if not (H.splitq and H.splitq.steady and H.splitq.steady(b, u)) then
      return false
    end
  elseif (bt == "loader" or bt == "loader-1x1") and O.edge_flow_dead then
    local per = rec[15]
    if per then
      for i = 1, LANE_KEYS do
        local nu = per[i]
        if nu ~= nil and (nu == 0 or not b.belts[nu]) then
          return false
        end
      end
    end
  end
  local base = u * LANE_KEYS
  local ef_lanes = b.ef and b.ef.lanes
  local is_sp = bt == "splitter" or bt == "lane-splitter"
  for i = 1, LANE_KEYS do
    local key = base + i
    if ef_lanes and ef_lanes[key] ~= nil then
      return false
    end
    local lr = b.lanes and b.lanes[key]
    if lr and (lr[16] or lr[8] or ((lr[1] or 0) > 0 and (lr[7] or 0) < 3) or (is_sp and i <= 4 and lr[14] and (lr[1] or 0) > 0)) then
      return false
    end
  end
  return subjects_steady(b, b.cert, u)
end

function M.clear_sched(b)
  if b and b.cert and b.cert.sched then
    cert_sched.clear(b, unlink_age, insert_age_sorted)
  end
end

function M.filter_watch(b, list)
  if not (O.cert_v2 and M.on(b) and b.cert and list) then
    return list
  end
  if cert034() then
    return cert_sched.filter_watch(b, b.cert, list)
  end
  if b.cert.sched then
    cert_sched.clear(b, unlink_age, insert_age_sorted)
  end
  local out = {}
  local skipped = 0
  for i = 1, #list do
    local u = list[i]
    if M.skip_watch(b, u) then
      skipped = skipped + 1
    else
      out[#out + 1] = u
    end
  end
  if skipped > 0 and BS and BS.counts then
    BS.counts.cert_watch_skip = (BS.counts.cert_watch_skip or 0) + skipped
  end
  return out
end

-- (cert_view) The belts on screen, each checked again once nothing was read from it for `every` ticks: a few an update round
-- whatever else waits. The passes below take the oldest of the whole area first and stop when the work budget is spent, so
-- with a large belt distance or a busy game a belt in view could go unread for minutes, and what the client had wrong there
-- stayed. Twice as long apart from pace level 1 on. Its units are its own: not in the update's work, which the bound cuts
-- the area by.
-- (view_turn) Whose turn it is goes by when each belt was last confirmed (read or checked), oldest first: a queue of
-- units in storage, one list a slot of VIEW_SLOT ticks (cert.vb[slot], cert.vt[unit] = the unit is in it, cert.vh = the
-- oldest slot that may hold one). Taken from the oldest slot: one read since it was filed moves to the slot of that read,
-- unchecked and not counted; else it is checked and filed at now. The scan's belts in view that aren't in it yet are
-- added a slice an update, once per scan. So none waits much over a round, however the scan's list is made anew.
-- view_turn off: a cursor by number round the scan's list, and a belt read lately skipped until the next round: a walking
-- player's belts were passed over, and some waited two rounds and more.
-- (cert_whole) A lane full from end to end is sent whole then, at every rate level, not by its count and ends: an item too few
-- in the client leaves a hole, which moves up a full line to the first splitter whose input the client rightly holds, and
-- stands behind it. A held input lets nothing through until it is told, so nothing but the lane's own content fills it.
local VIEW_PER_UPDATE = 48
local VIEW_SLOT = 8     -- ticks a slot of the queue
local VIEW_ADD = 256    -- the scan's entries looked at an update for belts not in the queue
local VIEW_SLOTS = 512  -- empty slots passed an update, after a long pause
local view_sids = {}

-- Whether the lane was full when last read: its items a gap apart from its front to its back.
local function lane_full(lr)
  local n, p1, pn = lr[1], lr[2], lr[3]
  return type(n) == "number" and n >= 2 and type(p1) == "number" and type(pn) == "number"
    and pn - p1 == 64 * (n - 1) and p1 < 64 and pn + 64 >= (lr[9] or 256) - 8
end

-- One belt's turn: its full lanes not read for `fresh` ticks sent whole (cert_whole), then its subjects not checked for
-- `gap` ticks checked. Returns the units spent.
local function view_belt(b, cert, u, rec, p, now, fresh, gap, max_u)
  local spent = 0
  if O.cert_whole and rec[1] and rec[1].valid and rec[14] ~= "splitter" then
    local lines = nil
    for i = 1, LANE_KEYS - 1 do
      local lr = b.lanes[u * LANE_KEYS + i]
      if lr and now - (lr[5] or 0) >= fresh and lane_full(lr) then
        lines = lines or H.lines_of(rec[1], u)
        if lines[i] then
          spent = spent + H.read_lane(b, rec[1], u, i, lines, false, p, nil, nil, nil, nil, "cert")
          count_raw("cert_whole")
        end
      end
    end
  end
  local sids = subjects_for_unit(b, cert, u)
  local n = #sids
  for k = 1, n do
    view_sids[k] = sids[k]
  end
  for k = 1, n do
    local s = cert.sub[view_sids[k]]
    if s and s.pend_t == nil and now - (s.check_t or 0) >= gap then
      local did, units, alive = dispatch_check(b, cert, s, p, now, max_u)
      if alive and did then
        spent = spent + units
        count_raw("cert_view")
      end
    end
  end
  return spent
end

-- (view_turn) When the belt was last confirmed: the oldest read of its lanes, or the oldest check of its subjects,
-- whichever is later (cert_whole: the reads alone, a check by count leaves a hole). nil: nothing to confirm it by.
local function view_confirmed(b, cert, u)
  local read = nil
  for k = u * LANE_KEYS + 1, u * LANE_KEYS + LANE_KEYS - 1 do
    local lr = b.lanes[k]
    if lr then
      local t = lr[5] or 0
      if not read or t < read then
        read = t
      end
    end
  end
  if O.cert_whole and read then
    return read
  end
  local checked = nil
  local sids = subjects_for_unit(b, cert, u)
  for k = 1, #sids do
    local s = cert.sub[sids[k]]
    if s then
      local t = s.check_t or 0
      if not checked or t < checked then
        checked = t
      end
    end
  end
  if checked and (not read or checked > read) then
    return checked
  end
  return read
end

local function view_file(cert, u, slot)
  local q = cert.vb[slot]
  if not q then
    q = {}
    cert.vb[slot] = q
  end
  q[#q + 1] = u
  cert.vt[u] = true
  if slot < cert.vh then
    cert.vh = slot
  end
end

-- (view_turn) The scan's belts in view that aren't in the queue: VIEW_ADD of its entries an update, from the start again
-- for a new scan or a changed view once the last pass is through.
local function view_add(cert, sc, last, slot)
  local i = cert.va
  if not i or i > last then
    if i and cert.vsc == sc.tick and cert.vlast == last then
      return
    end
    i = 1
    cert.vsc, cert.vlast = sc.tick, last
  end
  local to = math_min(last, i + VIEW_ADD - 1)
  local units, vt = sc.units, cert.vt
  for j = i, to do
    local u = units[j]
    if not vt[u] then
      view_file(cert, u, slot)
    end
  end
  cert.va = to + 1
end

local function view_clear(cert)
  cert.vb, cert.vt, cert.vh, cert.va, cert.vsc, cert.vlast, cert.vacc = nil, nil, nil, nil, nil, nil, nil
end

local function view_turn(b, cert, p, now, sc, last, every, period, fresh, gap, max_u)
  local cur = floor(now / VIEW_SLOT)
  if not cert.vb then
    cert.vb, cert.vt, cert.vh, cert.vi = {}, {}, cur, nil
  end
  view_add(cert, sc, last, cur)
  -- (As many belts an update as a round of `every` ticks takes, the fraction carried over.)
  local acc = (cert.vacc or 0) + last * period
  local quota = floor(acc / every)
  cert.vacc = acc - quota * every
  quota = math_min(VIEW_PER_UPDATE, quota)
  local spent, visits = 0, 0
  -- (Taken out or moved on without a visit: no more than twice the quota and a few.)
  local takes = 3 * quota + 8
  local slots = VIEW_SLOTS
  local idx, units, vb = sc.idx, sc.units, cert.vb
  while visits < quota and takes > 0 and cert.vh < cur do  -- (not the slot being filed into)
    local h = cert.vh
    local q = vb[h]
    local m = q and #q or 0
    if m == 0 then
      vb[h] = nil
      if slots <= 0 then
        break
      end
      slots = slots - 1
      cert.vh = h + 1
    else
      local u = q[m]
      q[m] = nil
      takes = takes - 1
      local j = idx[u]
      if not (j and j <= last and units[j] == u) then
        cert.vt[u] = nil  -- (out of view: in again when the scan has it there)
      else
        local rec = b.belts and b.belts[u]
        local t = rec and view_confirmed(b, cert, u)
        if not t then
          view_file(cert, u, cur)  -- (not loaded, or nothing on it to confirm)
        elseif floor(t / VIEW_SLOT) > h then
          view_file(cert, u, math_min(cur, floor(t / VIEW_SLOT)))
          count_raw("cert_view_later")
        else
          visits = visits + 1
          view_file(cert, u, cur)
          spent = spent + view_belt(b, cert, u, rec, p, now, fresh, gap, max_u)
        end
      end
    end
  end
  return spent
end

-- (view_turn off) The cursor is in storage (cert.vi).
local function view_round(b, cert, p, now, sc, last, every, period, fresh, again, max_u)
  local spent = 0
  for _ = 1, math_min(VIEW_PER_UPDATE, math.ceil(last * period / every)) do
    local i = cert.vi or 1
    if i > last then
      i = 1
    end
    cert.vi = i + 1
    local u = sc.units[i]
    local rec = b.belts and b.belts[u]
    if rec then
      -- (Every lane sent whole lately, as a watched belt's in motion are: nothing to do.)
      local told = true
      for k = u * LANE_KEYS + 1, u * LANE_KEYS + LANE_KEYS - 1 do
        local lr = b.lanes[k]
        if lr and now - (lr[5] or 0) >= fresh then
          told = false
          break
        end
      end
      if not told then
        spent = spent + view_belt(b, cert, u, rec, p, now, fresh, math_max(fresh, again), max_u)
      end
    end
  end
  return spent
end

local function view_step(b, cert, p, now, every, period, max_u)
  local sc = b.scan
  if not (sc and sc.first and sc.units) then
    return
  end
  local last = (sc.first[math_min(options.screen_ring(), (sc.top or 0) + 1)] or 1) - 1
  if last < 1 then
    return
  end
  local whole = O.cert_whole
  local fresh = math.floor(every / 2)
  local again = options.pace_level() >= 1 and every or fresh  -- (the checks by count: half as often from level 1 on)
  if not whole and again > fresh then
    every, fresh = every * 2, every
  end
  local spent
  if O.view_turn and sc.idx then
    -- (Its turn checks it, however lately: the queue's order keeps the rounds apart. With cert_whole the counts keep
    -- their longer time.)
    spent = view_turn(b, cert, p, now, sc, last, every, period, fresh, whole and again > fresh and again or 0, max_u)
  else
    if cert.vb then
      view_clear(cert)
    end
    spent = view_round(b, cert, p, now, sc, last, every, period, fresh, again, max_u)
  end
  if spent > 0 then
    budget.spend(spent / UNITS_PER_BUDGET_UNIT, "bs_cert")
  end
end

function M.step(b, p, round, period)
  if not M.on(b) then
    return 0
  end
  local cert = ensure_cert(b)
  local now = now_tick()
  local high = cert.high or cert_high_val()
  local confirm = math_max(1, floor(tonumber(O.cert_confirm) or 20))
  local ceil_ticks = math_max(1, floor(tonumber(O.cert_ceil) or 48))
  local spent_units = 0
  local use_034 = cert034()
  if use_034 then
    cert_sched.sync_pflow_deferred(b, cert, now, ceil_ticks, unlink_age, insert_age_sorted)
  elseif cert.sched then
    cert_sched.clear(b, unlink_age, insert_age_sorted)
  end

  -- 1. Resolve matured pending confirmations whose `cert_confirm` window elapsed without `bre`/`gre`.
  while cert.p_head ~= nil do
    local ps = cert.sub[cert.p_head]
    if not ps or ps.pend_t == nil then
      if ps then
        clear_pend(cert, ps)
      else
        cert.p_head = nil
      end
    elseif now - ps.pend_t >= confirm then
      apply_confirm(b, cert, ps, now)
    else
      break
    end
  end

  local unit_budget = math_max(1, floor(tonumber(O.cert_units) or 60))
  local view_every = floor(tonumber(O.cert_view) or 0)
  if view_every > 0 then
    -- (Also with nothing to send, p nil: every peer keeps the same storage.)
    view_step(b, cert, p, now, view_every, math_max(1, tonumber(period) or 1), unit_budget)
  end

  -- 2. Hard ceiling (`now - age_head.check_t >= O.cert_ceil`): regardless of `b.quiet`, <= 4/tick while budget & gov<14.
  local ceil_did = 0
  local cur_sid = cert.a_head
  while cur_sid ~= nil and ceil_did < CEIL_PER_TICK do
    local s = cert.sub[cur_sid]
    if not s then
      break
    end
    local next_sid = s.a_next
    local eff_ceil = ceil_ticks
    local key_t = use_034 and (s.a_key or s.check_t or 0) or (s.check_t or 0)
    if now - key_t < eff_ceil then
      break
    end
    if s.pend_t == nil then
      local deferred = false
      if use_034 then
        local pf_due = cert_sched.pflow_due_for_sub(b, s, s.check_t, now, eff_ceil)
        if pf_due and now < pf_due and pf_due > (s.check_t or 0) + eff_ceil then
          cert_sched.defer_sub(cert, s, pf_due - eff_ceil, unlink_age, insert_age_sorted)
          deferred = true
        end
      end
      if not deferred then
        if not budget.can(1) or pressure() >= 14 then
          break
        end
        local did, units, alive = dispatch_check(b, cert, s, p, now, unit_budget)
        if alive and did then
          if units > 0 then
            spent_units = spent_units + units
            budget.spend(units / UNITS_PER_BUDGET_UNIT, "bs_cert")
          end
          ceil_did = ceil_did + 1
          count_raw("cert_ceil")
          if units >= unit_budget then
            break
          end
        end
      end
    end
    cur_sid = next_sid
  end

  -- 2b. Fast re-verification of drifted/demoted subjects within `<= 12` ticks regardless of load/ask backlog.
  local dq = cert.drift_q
  local dq_h = cert.dq_h or 1
  if dq then
    local dq_did = 0
    while dq_h <= #dq and dq_did < CEIL_PER_TICK do
      local sid = dq[dq_h]
      local s = cert.sub[sid]
      if not s or not s.drift_due then
        if s then
          s.in_dq = nil
        end
        dq_h = dq_h + 1
      elseif now < s.drift_due then
        break
      elseif s.pend_t ~= nil then
        s.drift_due = nil
        s.in_dq = nil
        dq_h = dq_h + 1
      else
        if not budget.can(1) or pressure() >= 14 then
          break
        end
        s.drift_due = nil
        s.in_dq = nil
        dq_h = dq_h + 1
        local did, units, alive = dispatch_check(b, cert, s, p, now, unit_budget)
        if alive and did then
          if units > 0 then
            spent_units = spent_units + units
            budget.spend(units / UNITS_PER_BUDGET_UNIT, "bs_cert")
          end
          dq_did = dq_did + 1
          if units >= unit_budget then
            break
          end
        end
      end
    end
    if dq_h > #dq then
      cert.drift_q, cert.dq_h = {}, 1
    elseif dq_h > 32 and dq_h * 2 > #dq then
      local next_dq = {}
      for idx = dq_h, #dq do
        next_dq[#next_dq + 1] = dq[idx]
      end
      cert.drift_q, cert.dq_h = next_dq, 1
    else
      cert.dq_h = dq_h
    end
  end

  -- 3. Spare-budget lowest-certainty-first checks below `cert_high`.
  local cert_p = tonumber(O.cert_p) or 6
  if pressure() >= cert_p then
    count_raw("cert_gov_skip")
    return spent_units
  end
  if b.fresh or b.dirty or is_loading(b) then
    return spent_units
  end
  if round and round.q and (round.i or 1) <= #round.q then
    return spent_units
  end
  if has_pending_asks(b) then
    return spent_units
  end
  local reserve = tonumber(O.cert_reserve) or 40
  if budget.left() <= reserve then
    return spent_units
  end
  local p_len = math_max(1, tonumber(period) or 1)
  local round_work = round and ((round.units or 0) - (round.loaded or 0)) or 0
  local bound_cap = 0.8 * options.bound_units(BS and BS.bound) * p_len
  if round and round_work >= bound_cap then
    return spent_units
  end

  local spare_u = 0
  while spare_u < unit_budget and budget.left() > reserve do
    local s = next_band_candidate(b, cert, high, now, ceil_ticks, confirm)
    if not s and O.cert_v2 then
      s = next_due_certified(b, cert, high, now, ceil_ticks)
    end
    if not s then
      break
    end
    local did, units, alive = dispatch_check(b, cert, s, p, now, math_max(1, unit_budget - spare_u))
    if alive and did then
      spare_u = spare_u + math_max(1, units)
      spent_units = spent_units + units
      if units > 0 then
        budget.spend(units / UNITS_PER_BUDGET_UNIT, "bs_cert")
      end
    end
  end
  return spent_units
end

function M.wb_summary(b)
  if not M.on(b) then
    return nil
  end
  local cert = b.cert
  if not cert then
    return { 0, 0, 0, 0, 0, 0, 0, SCORE_MAX }
  end
  local high = cert_high_val()
  if cert.high ~= high then
    recount_uncertain(b, cert, high)
  end
  local now = now_tick()
  local stale_max = 0
  if cert.a_head ~= nil and cert.sub[cert.a_head] then
    stale_max = math_max(0, now - (cert.sub[cert.a_head].check_t or now))
  end
  local min_score = SCORE_MAX
  for bi = 0, 10 do
    local sid = cert.bands_h[bi]
    if sid ~= nil then
      while sid ~= nil do
        local s = cert.sub[sid]
        if s and s.score < min_score then
          min_score = s.score
        end
        sid = s and s.b_next or nil
      end
      break
    end
  end
  return {
    cert.unc_grp or 0,
    cert.unc_lanes or 0,
    cert.checks or 0,
    cert.ok or 0,
    cert.drift or 0,
    stale_max,
    cert.lat_max or 0,
    clamp(min_score, 0, SCORE_MAX),
  }
end

function M.report(b)
  local s = M.wb_summary(b)
  local c = BS and BS.counts or {}
  if not s then
    return string.format(
      "cert=%s active=false unc_grp=0 unc_lanes=0 checks=0 ok=0 drift=0 stale=0 lat=0 min=%d ceil=%d gov_skip=%d",
      tostring(O.cert_reads == true), SCORE_MAX, c.cert_ceil or 0, c.cert_gov_skip or 0)
  end
  return string.format(
    "cert=%s active=true unc_grp=%d unc_lanes=%d checks=%d ok=%d drift=%d stale=%d lat=%d min=%d ceil=%d gov_skip=%d",
    tostring(O.cert_reads == true), s[1], s[2], s[3], s[4], s[5], s[6], s[7], s[8],
    c.cert_ceil or 0, c.cert_gov_skip or 0)
end

cert_sched.init(H, BS, subjects_for_unit, cert_high_val, now_tick, note_count)

function M.init(h, bs, s_fn)
  H, BS, S = h, bs, s_fn
  cert_sched.init(H, BS, subjects_for_unit, cert_high_val, now_tick, note_count)
end

return M
