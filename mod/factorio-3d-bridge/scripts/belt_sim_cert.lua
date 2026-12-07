-- Certainty-scored verification reads for belt_sim.lua (`/f3d-bs cert_reads`, off by default; client `hello` cr=1).
-- Tracks grouped (sid = gid > 0) and ungrouped (sid = -unit < 0) belt subjects per client in `storage.f3d.bs.cert`.
-- Uses integer-sid intrusive doubly-linked lists (bands 0..10 by score, FIFO by check_t, FIFO by pend_t) so scheduling
-- is 100% deterministic with zero `pairs()` iteration and zero cyclic Lua table references (`F_flatten` peer safe).

local budget = require("scripts.budget")
local options = require("scripts.belt_sim_options")
local write = require("scripts.belt_sim_write")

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
-- Module-local derived actor index keyed by client `bs` table (`ver`, `len`, `by_u`).
-- Never stored in `storage` and built deterministically from `ipairs(b.alist)`.
local actor_idx = {}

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
    actor_idx[b] = nil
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
  while cur ~= nil and (cert.sub[cur].check_t or 0) > t do
    cur = cert.sub[cur].a_prev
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

local function recount_uncertain(b, cert, high)
  cert.high = high
  local ug, ul = 0, 0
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
      end
      cur = s.a_next
    else
      break
    end
  end
  cert.unc_grp = ug
  cert.unc_lanes = ul
end

-- Deterministic module-local index from actor entities -> belt units (from ipairs(b.alist)).
local function actor_map(b)
  local ver = b.aver or 0
  local len = b.alist and #b.alist or 0
  local cache = actor_idx[b]
  if cache and cache.ver == ver and cache.len == len then
    return cache.by_u
  end
  local by_u = {}
  local actors = b.actors
  local alist = b.alist
  if actors and alist then
    for _, au in ipairs(alist) do
      local a = actors[au]
      if a and a[1] and a[1].valid then
        local pu, du = a[2], a[3]
        if pu and pu ~= false then
          local list = by_u[pu]
          if not list then
            list = {}
            by_u[pu] = list
          end
          list[#list + 1] = au
        end
        if du and du ~= false and du ~= pu then
          local list = by_u[du]
          if not list then
            list = {}
            by_u[du] = list
          end
          list[#list + 1] = au
        end
      end
    end
  end
  actor_idx[b] = { ver = ver, len = len, by_u = by_u }
  return by_u
end

local function actor_covered_for_unit(b, au, a, belt_u)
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

local function unit_coverage(b, u, by_u)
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
    if not (H.splitq and H.splitq.on()) then
      return false, false
    end
    local max_side = (t == "lane-splitter") and 0 or 1
    for side = 0, max_side do
      if not H.splitq.quiet_side(b, u, rec, side) then
        return false, false
      end
    end
  end
  local alist_u = by_u[u]
  if alist_u then
    local actors = b.actors
    for _, au in ipairs(alist_u) do
      local a = actors[au]
      if a and a[1] and a[1].valid then
        if not actor_covered_for_unit(b, au, a, u) then
          return false, false
        end
      end
    end
  end
  return true, false
end

local function check_unit_with_ins(b, u, by_u, skip_u)
  local cov, leads_in = unit_coverage(b, u, by_u)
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
          local uok = unit_coverage(b, iu, by_u)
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
  local by_u = actor_map(b)
  local cov = true
  local leads_in = false
  if s.sid > 0 then
    local g = b.grp
    local keys = g and g.mem[s.sid]
    if not keys or #keys == 0 then
      cov = false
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
          local ucov, uli = check_unit_with_ins(b, u, by_u, seen_u)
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
    cov, leads_in = check_unit_with_ins(b, -s.sid, by_u, nil)
  end
  s.cov = cov and 1 or 0
  s.leads_in = leads_in or false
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
local function subjects_for_unit(b, cert, u)
  local out = {}
  local seen = {}
  local g = b.grp
  local base = u * LANE_KEYS
  for i = 1, LANE_KEYS do
    local key = base + i
    local gid = g and g.gid and g.gid[key]
    if gid and cert.sub[gid] and not seen[gid] then
      seen[gid] = true
      out[#out + 1] = gid
    end
  end
  if cert.sub[-u] then
    out[#out + 1] = -u
  end
  return out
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

local function soft_drop_sub(b, cert, s, now)
  local high = cert.high or cert_high_val()
  clear_pend(cert, s)
  s.cov = 0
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

local function hard_drop_sub(b, cert, s, cap_score, now, streak)
  clear_pend(cert, s)
  set_score(cert, s, math_min(s.score, cap_score), cert.high)
  if (s.dirty_t or 0) == 0 then
    s.dirty_t = now
  end
  if streak then
    s.fail_streak = (s.fail_streak or 0) + 1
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
  actor_idx = {}
end

function M.on_load_belt(b, unit, rec, had_old, cfg_changed)
  if not M.on(b) then
    return
  end
  local cert = ensure_cert(b)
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
  remove_sub(cert, -unit)
  local now = now_tick()
  for _, du in ipairs(rec and rec[7] or {}) do
    for _, sid in ipairs(subjects_for_unit(b, cert, du)) do
      local ds = cert.sub[sid]
      if ds then
        hard_drop_sub(b, cert, ds, DROP_BUILT, now, false)
        eval_coverage(b, cert, ds)
      end
    end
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
  local now = now_tick()
  for _, sid in ipairs(subjects_for_unit(b, cert, unit)) do
    hard_drop_sub(b, cert, cert.sub[sid], DROP_CONFIG, now, false)
  end
  local rec = b.belts and b.belts[unit]
  for _, du in ipairs(rec and rec[7] or {}) do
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
  local now = now_tick()
  for _, sid in ipairs(subjects_for_unit(b, cert, unit)) do
    local s = cert.sub[sid]
    if s then
      hard_drop_sub(b, cert, s, DROP_BUILT, now, false)
      eval_coverage(b, cert, s)
    end
  end
end

local function record_drift_sub(cert, s, now)
  local was_pend = s.pend_t ~= nil
  clear_pend(cert, s)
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
  set_score(cert, s, DROP_MISMATCH, cert.high)
  s.fail_streak = (s.fail_streak or 0) + 1
  if (s.dirty_t or 0) == 0 then
    s.dirty_t = now
  end
end

function M.on_bre(b, unit)
  if not M.on(b) or not b.cert then
    return
  end
  local cert = b.cert
  local now = now_tick()
  for _, sid in ipairs(subjects_for_unit(b, cert, unit)) do
    local s = cert.sub[sid]
    if s then
      record_drift_sub(cert, s, now)
    end
  end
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
    record_drift_sub(cert, s, now_tick())
  end
end

local function soft_drop_belt(b, unit)
  if not M.on(b) or not unit or unit == false then
    return
  end
  local cert = ensure_cert(b)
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
end

function M.on_sched_miss(b, belt_unit)
  soft_drop_belt(b, belt_unit)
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
  actor_idx[b] = nil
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
  s.pend_t = now
  s.pend_dirty_t = s.dirty_t or 0
  s.check_t = now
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

local function dispatch_check(b, cert, s, p, now)
  local c = client_for(b)
  local units = 0
  if s.sid > 0 then
    local id = s.sid
    local g = b.grp
    local keys = g and g.mem[id]
    if not (keys and #keys > 0) then
      remove_sub(cert, id)
      return false, 0, false
    end
    eval_coverage(b, cert, s)
    if O.grp_sum and c and c.gs and g.sent and g.sent[id] and (s.fail_streak or 0) == 0 then
      units = H.group_sum.check_one(b, id, p, false) or 0
    elseif (s.fail_streak or 0) > 0 and O.grp_read and c and c.gr and H.group_read and H.group_read.emit_one then
      units = H.group_read.emit_one(b, id, p) or 0
    else
      local seen_u = {}
      for i = 1, #keys do
        local u = unit_of(keys[i])
        if not seen_u[u] then
          seen_u[u] = true
          local rec = b.belts and b.belts[u]
          if rec and rec[1] and rec[1].valid then
            units = units + (H.drift_check(b, rec[1], u, p, true) or 0)
          end
        end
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
    units = H.drift_check(b, rec[1], u, p, true) or 0
  end
  mark_checked(cert, s, now, true)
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

local function next_band_candidate(cert, high)
  local max_band = band_of(math_max(0, high - 1))
  for bi = 0, max_band do
    local sid = cert.bands_h[bi]
    while sid ~= nil do
      local s = cert.sub[sid]
      local nxt = s and s.b_next or nil
      if s and s.score < high and s.pend_t == nil then
        return s
      end
      sid = nxt
    end
  end
  return nil
end

function M.step(b, p, round, period)
  if not M.on(b) then
    return 0
  end
  local cert = ensure_cert(b)
  local now = now_tick()
  local high = cert.high or cert_high_val()
  local confirm = math_max(1, floor(tonumber(O.cert_confirm) or 20))
  local ceil_ticks = math_max(1, floor(tonumber(O.cert_ceil) or 900))
  local spent_units = 0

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

  -- 2. Hard ceiling (`now - age_head.check_t >= O.cert_ceil`): regardless of `b.quiet`, <= 4/tick while budget & gov<14.
  local ceil_did = 0
  local cur_sid = cert.a_head
  while cur_sid ~= nil and ceil_did < CEIL_PER_TICK do
    local s = cert.sub[cur_sid]
    if not s then
      break
    end
    local next_sid = s.a_next
    if now - (s.check_t or 0) < ceil_ticks then
      break
    end
    if s.pend_t == nil then
      if not budget.can(1) or pressure() >= 14 then
        break
      end
      local did, units, alive = dispatch_check(b, cert, s, p, now)
      if alive and did then
        if units > 0 then
          spent_units = spent_units + units
          budget.spend(units / UNITS_PER_BUDGET_UNIT, "bs_cert")
        end
        ceil_did = ceil_did + 1
        count_raw("cert_ceil")
      end
    end
    cur_sid = next_sid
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

  local unit_budget = math_max(1, floor(tonumber(O.cert_units) or 60))
  local spare_u = 0
  while spare_u < unit_budget and budget.left() > reserve do
    local s = next_band_candidate(cert, high)
    if not s then
      break
    end
    local did, units, alive = dispatch_check(b, cert, s, p, now)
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

function M.init(h, bs, s_fn)
  H, BS, S = h, bs, s_fn
end

return M
