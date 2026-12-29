-- Deterministic active/sleeping watch schedule and pflow deferral helpers for `belt_sim_cert.lua` (`/f3d-bs cert_sched_034`).
-- All persisted state lives inside `b.cert.sched` with plain integer/array/map tables (zero `pairs()`, zero cycles).

local options = require("scripts.belt_sim_options")
local write = require("scripts.belt_sim_write")

local O = options.O
local LANE_KEYS = write.LANE_KEYS

local floor = math.floor
local math_max = math.max
local math_min = math.min

local ST_JAM = 1
local PFLOW_CERT_CEIL = 600

local M = {}

local H, BS
local cb_subjects_for_unit, cb_cert_high_val, cb_now_tick, cb_note_count

-- Module-local scratch tables cleared synchronously inside `filter_watch` (never stored in `storage`).
local SCR_IN_LIST = {}
local SCR_WOKE = {}
local SCR_WOKE_ARR = {}
local CTX = {}

function M.init(h, bs, subjects_fn, high_fn, now_fn, note_fn)
  H = h
  BS = bs
  cb_subjects_for_unit = subjects_fn
  cb_cert_high_val = high_fn
  cb_now_tick = now_fn
  cb_note_count = note_fn
end

local function note_count(name, delta)
  if cb_note_count then
    cb_note_count(name, delta)
  end
end

local function ensure_sched(cert)
  local sc = cert.sched
  if sc then
    return sc
  end
  sc = {
    sleep = {},
    sleep_kind = {},
    sleep_split = {},
    sleep_r9 = {},
    sleep_list = {},
    sleep_pos = {},
    sleep_n = 0,
    sleep_split_n = 0,
    heap_t = {},
    heap_u = {},
    heap_n = 0,
    active = {},
    active_pos = {},
    active_n = 0,
    pf_def = {},
    pf_def_pos = {},
    pf_def_due = {},
    pf_def_n = 0,
    pf_heap_t = {},
    pf_heap_s = {},
    pf_heap_n = 0,
    out = nil,
    out_buf = {},
    dirty = true,
    has_cache = false,
    wcache_mode = false,
    ver = nil,
    fe = nil,
    inf = nil,
    ins = nil,
    sr = nil,
    list_n = -1,
    f1 = nil,
    fn = nil,
    list_h = nil,
    prev_out_len = -1,
  }
  cert.sched = sc
  return sc
end

-- Deterministic min-heap ordered by `(due_t, unit)`.
local function heap_less(ht, hu, i, j)
  local ti, tj = ht[i], ht[j]
  if ti ~= tj then
    return ti < tj
  end
  return hu[i] < hu[j]
end

local function arr_heap_push(ht, hk, n, t, key)
  n = n + 1
  ht[n], hk[n] = t, key
  local i = n
  while i > 1 do
    local p = floor(i / 2)
    if heap_less(ht, hk, i, p) then
      ht[i], ht[p] = ht[p], ht[i]
      hk[i], hk[p] = hk[p], hk[i]
      i = p
    else
      break
    end
  end
  return n
end

local function arr_heap_pop(ht, hk, n)
  if n <= 0 then
    return nil, nil, 0
  end
  local top_t, top_k = ht[1], hk[1]
  if n == 1 then
    ht[1], hk[1] = nil, nil
    return top_t, top_k, 0
  end
  ht[1], hk[1] = ht[n], hk[n]
  ht[n], hk[n] = nil, nil
  n = n - 1
  local i = 1
  while true do
    local l = i * 2
    if l > n then
      break
    end
    local r = l + 1
    local best = l
    if r <= n and heap_less(ht, hk, r, l) then
      best = r
    end
    if heap_less(ht, hk, best, i) then
      ht[i], ht[best] = ht[best], ht[i]
      hk[i], hk[best] = hk[best], hk[i]
      i = best
    else
      break
    end
  end
  return top_t, top_k, n
end

local function heap_push(sc, t, u)
  sc.heap_n = arr_heap_push(sc.heap_t, sc.heap_u, sc.heap_n or 0, t, u)
end

local function heap_pop(sc)
  local t, u, n = arr_heap_pop(sc.heap_t, sc.heap_u, sc.heap_n or 0)
  sc.heap_n = n
  return t, u
end

local function heap_compact(sc)
  local ht, hu = sc.heap_t, sc.heap_u
  local old_n = sc.heap_n or 0
  local sl, sp = sc.sleep_list, sc.sleep
  local n = sc.sleep_n or 0
  for i = 1, n do
    local u = sl[i]
    ht[i], hu[i] = sp[u], u
  end
  for i = n + 1, old_n do
    ht[i], hu[i] = nil, nil
  end
  sc.heap_n = n
  for i = floor(n / 2), 1, -1 do
    local idx = i
    while true do
      local l = idx * 2
      if l > n then
        break
      end
      local r = l + 1
      local best = l
      if r <= n and heap_less(ht, hu, r, l) then
        best = r
      end
      if heap_less(ht, hu, best, idx) then
        ht[idx], ht[best] = ht[best], ht[idx]
        hu[idx], hu[best] = hu[best], hu[idx]
        idx = best
      else
        break
      end
    end
  end
end

local function active_add(sc, u)
  if sc.active_pos[u] then
    return
  end
  local n = (sc.active_n or 0) + 1
  sc.active_n = n
  sc.active[n] = u
  sc.active_pos[u] = n
end

local function active_remove(sc, u)
  local pos = sc.active_pos[u]
  if not pos then
    return
  end
  local n = sc.active_n
  if pos ~= n then
    local tail = sc.active[n]
    sc.active[pos] = tail
    sc.active_pos[tail] = pos
  end
  sc.active[n] = nil
  sc.active_pos[u] = nil
  sc.active_n = n - 1
end

local function sleep_add(sc, u, due_t, kind, is_split, r9)
  local was = sc.sleep[u] ~= nil
  sc.sleep[u] = due_t
  sc.sleep_kind[u] = kind
  sc.sleep_r9[u] = r9 or 0
  if not was then
    local n = (sc.sleep_n or 0) + 1
    sc.sleep_n = n
    sc.sleep_list[n] = u
    sc.sleep_pos[u] = n
    sc.sleep_split[u] = is_split and true or nil
    if is_split then
      sc.sleep_split_n = (sc.sleep_split_n or 0) + 1
    end
  end
  heap_push(sc, due_t, u)
  if sc.heap_n > math_max(128, (sc.sleep_n or 0) * 4) then
    heap_compact(sc)
  end
  sc.dirty = true
end

local function sleep_remove(sc, u)
  if sc.sleep[u] == nil then
    return false
  end
  sc.sleep[u] = nil
  sc.sleep_kind[u] = nil
  sc.sleep_r9[u] = nil
  if sc.sleep_split[u] then
    sc.sleep_split[u] = nil
    sc.sleep_split_n = math_max(0, (sc.sleep_split_n or 0) - 1)
  end
  local pos = sc.sleep_pos[u]
  if pos then
    local n = sc.sleep_n
    if pos ~= n then
      local tail = sc.sleep_list[n]
      sc.sleep_list[pos] = tail
      sc.sleep_pos[tail] = pos
    end
    sc.sleep_list[n] = nil
    sc.sleep_pos[u] = nil
    sc.sleep_n = n - 1
  end
  sc.dirty = true
  return true
end

function M.wake_unit(b, u)
  local cert = b and b.cert
  local sc = cert and cert.sched
  if not (sc and u) then
    return
  end
  if sleep_remove(sc, u) then
    active_add(sc, u)
  end
end

function M.drop_unit(b, u)
  local cert = b and b.cert
  local sc = cert and cert.sched
  if not (sc and u) then
    return
  end
  sleep_remove(sc, u)
  active_remove(sc, u)
  sc.has_cache = false
  sc.dirty = true
end

-- pflow deferral helpers (Requirement 3).
local function pf_def_add(sc, sid)
  if sc.pf_def_pos[sid] then
    return
  end
  local n = (sc.pf_def_n or 0) + 1
  sc.pf_def_n = n
  sc.pf_def[n] = sid
  sc.pf_def_pos[sid] = n
end

local function pf_def_remove(sc, sid)
  local pos = sc.pf_def_pos[sid]
  if not pos then
    return
  end
  local n = sc.pf_def_n
  if pos ~= n then
    local tail = sc.pf_def[n]
    sc.pf_def[pos] = tail
    sc.pf_def_pos[tail] = pos
  end
  sc.pf_def[n] = nil
  sc.pf_def_pos[sid] = nil
  if sc.pf_def_due then
    sc.pf_def_due[sid] = nil
  end
  sc.pf_def_n = n - 1
end

local function pf_heap_push(sc, key_t, sid)
  if not sc.pf_heap_t then
    sc.pf_heap_t, sc.pf_heap_s, sc.pf_heap_n, sc.pf_def_due = {}, {}, 0, {}
  end
  sc.pf_def_due[sid] = key_t
  sc.pf_heap_n = arr_heap_push(sc.pf_heap_t, sc.pf_heap_s, sc.pf_heap_n or 0, key_t, sid)
  if sc.pf_heap_n > math_max(64, (sc.pf_def_n or 0) * 4) then
    local ht, hs, due = sc.pf_heap_t, sc.pf_heap_s, sc.pf_def_due
    local list = sc.pf_def
    local dn = sc.pf_def_n or 0
    local old_n = sc.pf_heap_n
    for i = 1, dn do
      local id = list[i]
      ht[i], hs[i] = due[id] or 0, id
    end
    for i = dn + 1, old_n do
      ht[i], hs[i] = nil, nil
    end
    sc.pf_heap_n = dn
    for i = floor(dn / 2), 1, -1 do
      local idx = i
      while true do
        local l = idx * 2
        if l > dn then break end
        local r = l + 1
        local best = (r <= dn and heap_less(ht, hs, r, l)) and r or l
        if heap_less(ht, hs, best, idx) then
          ht[idx], ht[best] = ht[best], ht[idx]
          hs[idx], hs[best] = hs[best], hs[idx]
          idx = best
        else
          break
        end
      end
    end
  end
end

function M.pflow_due_for_sub(b, s, check_t, now, ceil_ticks)
  if not (s and s.sid < 0 and (s.fail_streak or 0) == 0 and (s.dirty_t or 0) == 0) then
    return nil
  end
  local u = -s.sid
  if (b.wake and b.wake[u]) or (b.dwake and b.dwake[u]) then
    return nil
  end
  if not (H and H.pflow and H.pflow.on and H.pflow.on() and H.pflow.steady and H.pflow.steady(b, u)) then
    return nil
  end
  local rec = b.belts and b.belts[u]
  local pf = b.pflow
  if not (rec and pf) then
    return nil
  end
  local sides = rec[14] == "lane-splitter" and 1 or 2
  local min_next = nil
  for side = 0, sides - 1 do
    local ps = pf[u * 2 + side]
    local nv = ps and ps.next_v
    if type(nv) ~= "number" then
      return nil
    end
    if min_next == nil or nv < min_next then
      min_next = nv
    end
  end
  if not min_next then
    return nil
  end
  local cap_t = (check_t or now) + math_max(ceil_ticks, PFLOW_CERT_CEIL)
  return math_min(min_next, cap_t)
end

function M.is_pflow_deferred(b, s, now, ceil_ticks)
  local pf_due = M.pflow_due_for_sub(b, s, s and s.check_t, now, ceil_ticks)
  return pf_due ~= nil and now < pf_due
end

function M.defer_sub(cert, s, new_key, unlink_age, _insert_age_sorted)
  local sc = ensure_sched(cert)
  if s.a_key == new_key and sc.pf_def_pos[s.sid] then
    return
  end
  s.a_key = new_key
  -- Remove deferred pflow subs from the age-sorted list so future `a_key` values never pile at `a_tail`.
  unlink_age(cert, s)
  pf_def_add(sc, s.sid)
  pf_heap_push(sc, new_key, s.sid)
end

function M.undefer_sub(cert, s, unlink_age, insert_age_sorted, skip_reinsert)
  if not s then
    return
  end
  local sc = cert and cert.sched
  local was_def = sc and sc.pf_def_pos[s.sid] ~= nil or false
  if sc then
    pf_def_remove(sc, s.sid)
  end
  if s.a_key ~= nil or was_def then
    s.a_key = nil
    if not skip_reinsert then
      unlink_age(cert, s)
      insert_age_sorted(cert, s)
    end
  end
end

function M.remove_sub(cert, s)
  local sc = cert and cert.sched
  if sc and s then
    pf_def_remove(sc, s.sid)
  end
end

function M.sync_pflow_deferred(b, cert, now, ceil_ticks, unlink_age, insert_age_sorted)
  local sc = cert and cert.sched
  if not sc or (sc.pf_def_n or 0) == 0 then
    return
  end
  if not sc.pf_heap_t then
    -- Migrate any pre-heap deferred entries saved cleanly.
    local list = sc.pf_def
    for i = 1, sc.pf_def_n do
      local sid = list[i]
      local s = cert.sub[sid]
      pf_heap_push(sc, (s and s.a_key) or 0, sid)
    end
  end
  local due_limit = now - ceil_ticks
  while (sc.pf_heap_n or 0) > 0 and sc.pf_heap_t[1] <= due_limit do
    local key_t, sid, nn = arr_heap_pop(sc.pf_heap_t, sc.pf_heap_s, sc.pf_heap_n)
    sc.pf_heap_n = nn
    if sc.pf_def_pos[sid] and sc.pf_def_due and sc.pf_def_due[sid] == key_t then
      local s = cert.sub[sid]
      if not s or s.pend_t ~= nil then
        if s and s.a_key ~= nil then
          s.a_key = nil
          unlink_age(cert, s)
          insert_age_sorted(cert, s)
        end
        pf_def_remove(sc, sid)
      else
        local pf_due = M.pflow_due_for_sub(b, s, s.check_t, now, ceil_ticks)
        if pf_due and now < pf_due and pf_due > (s.check_t or 0) + ceil_ticks then
          local target_key = pf_due - ceil_ticks
          s.a_key = target_key
          pf_heap_push(sc, target_key, sid)
        else
          s.a_key = nil
          unlink_age(cert, s)
          insert_age_sorted(cert, s)
          pf_def_remove(sc, sid)
        end
      end
    end
  end
end

function M.clear(b, unlink_age, insert_age_sorted)
  local cert = b and b.cert
  local sc = cert and cert.sched
  if not sc then
    return
  end
  if (sc.pf_def_n or 0) > 0 and unlink_age and insert_age_sorted then
    local list = sc.pf_def
    for i = sc.pf_def_n, 1, -1 do
      local sid = list[i]
      local s = cert.sub[sid]
      if s and s.a_key ~= nil then
        s.a_key = nil
        unlink_age(cert, s)
        insert_age_sorted(cert, s)
      end
    end
  end
  cert.sched = nil
end

-- Watch schedule predicates (Requirement 2).
local function make_ctx(b, cert, now, ceil_ticks)
  local f = storage and storage.f3d and storage.f3d.focus
  local fx = f and tonumber(f.x) or nil
  local fy = f and tonumber(f.y) or nil
  local fs_on = H and H.fs and true or false
  local fs_lim = nil
  if fs_on and options.fs_geometry and options.fs_tails_band then
    local near, width = options.fs_geometry()
    local tb = options.fs_tails_band()
    fs_lim = near + (tb - 1) * width
  end
  local far_edge = nil
  if not fs_on and options.effective_far_tier then
    local ft_on, edge = options.effective_far_tier()
    if ft_on and b.scan and b.scan.idx and b.scan.rings then
      far_edge = edge
    end
  end
  local high = cert.high or cb_cert_high_val()
  CTX.now = now
  CTX.ceil_ticks = ceil_ticks
  CTX.high = high
  CTX.drift_win = math_max(48, ceil_ticks)
  CTX.fx = fx
  CTX.fy = fy
  CTX.fs_lim = fs_lim
  CTX.far_edge = far_edge
  CTX.sp_tier = O.splitter_tier == true
  CTX.sp_near = options.splitter_near()
  CTX.pf_on = O.det_split == true and H ~= nil and H.pflow ~= nil and H.pflow.on ~= nil and H.pflow.on() == true
  CTX.sq_on = H ~= nil and H.splitq ~= nil and H.splitq.steady ~= nil
  return CTX
end

local function is_splitter_far(b, u, rec, ctx)
  if ctx.fs_lim == nil and H.ahead.has(b, u) then
    return false
  end
  if ctx.far_edge ~= nil then
    local j = b.scan.idx[u]
    if j and b.scan.rings[j] >= ctx.far_edge then
      return true
    end
  end
  if not (ctx.fx and ctx.fy and type(rec[2]) == "number" and type(rec[3]) == "number") then
    return false
  end
  local dx = rec[2] - ctx.fx
  if dx < 0 then dx = -dx end
  local dy = rec[3] - ctx.fy
  if dy < 0 then dy = -dy end
  local d = dx >= dy and dx or dy
  if ctx.fs_lim ~= nil then
    return d >= ctx.fs_lim
  end
  if ctx.sp_tier then
    return d > ctx.sp_near
  end
  return false
end

local function has_sxp_hold(b, u)
  local sxp = b.sxp
  if not sxp then
    return false
  end
  local sx0 = sxp[u * 2]
  if sx0 and ((sx0[1] or 0) ~= 0 or (sx0[2] or 0) ~= 0) then
    return true
  end
  local sx1 = sxp[u * 2 + 1]
  if sx1 and ((sx1[1] or 0) ~= 0 or (sx1[2] or 0) ~= 0) then
    return true
  end
  return false
end

local function is_pflow_jam_unit(b, u, rec, now)
  local pf = b.pflow
  if not pf then
    return false
  end
  local s0 = pf[u * 2]
  if not (s0 and s0.st == ST_JAM and now < (s0.next_v or 0)) then
    return false
  end
  if rec[14] ~= "lane-splitter" then
    local s1 = pf[u * 2 + 1]
    if not (s1 and s1.st == ST_JAM and now < (s1.next_v or 0)) then
      return false
    end
  end
  return true
end

local function upstream_splitter_steady(b, pu, pr, ctx)
  if pr.sh0 or pr.sh1 or has_sxp_hold(b, pu) or pr[19] or pr[5] or pr[18] then
    return false
  end
  if ctx.sq_on and H.splitq.steady(b, pu) then
    return not (H.splitq.due_ready and H.splitq.due_ready(pr, ctx.now))
  end
  if ctx.pf_on and not is_splitter_far(b, pu, pr, ctx) and is_pflow_jam_unit(b, pu, pr, ctx.now) then
    return true
  end
  return false
end

-- Inexpensive active/due predicate evaluated for sleeping units BEFORE touching lane data or cert subjects.
local function unit_must_wake_fast(b, sc, u, ctx)
  if (b.wake and b.wake[u]) or (b.dwake and b.dwake[u]) or (b.iwin and b.iwin[u])
      or (b.iset and b.iset[u]) or (b.oset and b.oset[u]) then
    return true
  end
  local rec = b.belts and b.belts[u]
  if not rec or rec[19] or rec[5] or rec[18] then
    return true
  end
  if sc.sleep_r9[u] ~= (rec[9] or 0) then
    return true
  end
  local bt = rec[14]
  local is_sp = bt == "splitter" or bt == "lane-splitter"
  local ins = rec[8]
  if ins then
    for j = 1, #ins do
      local pu = ins[j]
      if (b.wake and b.wake[pu]) or (b.dwake and b.dwake[pu]) then
        return true
      end
      if is_sp then
        local pr = b.belts[pu]
        if pr and (pr[14] == "splitter" or pr[14] == "lane-splitter") and not sc.sleep[pu] then
          if not upstream_splitter_steady(b, pu, pr, ctx) then
            return true
          end
        end
      end
    end
  end
  if is_sp then
    if rec.sh0 or rec.sh1 or has_sxp_hold(b, u) then
      return true
    end
    local sk = sc.sleep_kind[u]
    if sk == 1 then
      if not (ctx.sq_on and H.splitq.steady(b, u)) then
        return true
      end
      if H.splitq.due_ready and H.splitq.due_ready(rec, ctx.now) then
        return true
      end
    elseif sk == 2 then
      if not ctx.pf_on or is_splitter_far(b, u, rec, ctx) or not is_pflow_jam_unit(b, u, rec, ctx.now) then
        return true
      end
    end
  end
  return false
end

local function check_subjects_for_sleep(b, cert, u, ctx, raw_due, sk)
  local sids = cb_subjects_for_unit(b, cert, u)
  if #sids == 0 then
    return false, nil
  end
  local now = ctx.now
  local high = ctx.high
  local drift_win = ctx.drift_win
  local due_t = raw_due
  for _, sid in ipairs(sids) do
    local s = cert.sub[sid]
    if not s or s.score < high or s.cov ~= 1 or (s.fail_streak or 0) > 0
        or (s.dirty_t or 0) > 0 or s.pend_t ~= nil
        or (s.drift_t ~= nil and now - s.drift_t <= drift_win) then
      return false, nil
    end
    if sk == 2 then
      local cap = (s.check_t or now) + PFLOW_CERT_CEIL
      if cap <= now then
        return false, nil
      end
      if cap < due_t then
        due_t = cap
      end
    end
  end
  return true, due_t
end

-- Evaluates an active unit to decide if it can enter sleep and its deterministic `due_t`.
local function eval_unit_sleep(b, cert, u, ctx)
  if (b.wake and b.wake[u]) or (b.dwake and b.dwake[u]) or (b.iwin and b.iwin[u])
      or (b.iset and b.iset[u]) or (b.oset and b.oset[u]) then
    return false
  end
  local rec = b.belts and b.belts[u]
  if not rec or rec[19] or rec[5] or rec[18] then
    return false
  end
  local bt = rec[14]
  local is_sp = bt == "splitter" or bt == "lane-splitter"
  local sk = 0
  local now = ctx.now
  local due_t = nil
  if is_sp then
    if rec.sh0 or rec.sh1 or has_sxp_hold(b, u) then
      return false
    end
    if ctx.sq_on and H.splitq.steady(b, u) then
      if H.splitq.due_ready and H.splitq.due_ready(rec, now) then
        return false
      end
      sk = 1
      local sq = rec.sq
      local max_due = now + PFLOW_CERT_CEIL
      if O.split_learn and sq then
        local sides = bt == "lane-splitter" and 1 or 2
        local min_v = nil
        for side = 0, sides - 1 do
          local sv = sq[side + 1] and sq[side + 1].v
          if type(sv) == "number" and sv > now and (min_v == nil or sv < min_v) then
            min_v = sv
          end
        end
        due_t = min_v and math_min(min_v, max_due) or (now + math_max(24, ctx.ceil_ticks))
      else
        due_t = now + math_max(24, ctx.ceil_ticks)
      end
    elseif ctx.pf_on and not is_splitter_far(b, u, rec, ctx) and is_pflow_jam_unit(b, u, rec, now) then
      sk = 2
      local pf = b.pflow
      due_t = pf[u * 2].next_v
      if bt ~= "lane-splitter" then
        local nv1 = pf[u * 2 + 1].next_v
        if nv1 < due_t then
          due_t = nv1
        end
      end
      if due_t <= now then
        return false
      end
    else
      return false
    end
  else
    if (bt == "loader" or bt == "loader-1x1") and O.edge_flow_dead then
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
    due_t = now + math_max(24, ctx.ceil_ticks)
  end

  local ins = rec[8]
  if ins then
    for j = 1, #ins do
      local pu = ins[j]
      if (b.wake and b.wake[pu]) or (b.dwake and b.dwake[pu]) then
        return false
      end
      local pr = b.belts[pu]
      if pr and (pr[14] == "splitter" or pr[14] == "lane-splitter") then
        if not is_sp or not upstream_splitter_steady(b, pu, pr, ctx) then
          return false
        end
      end
    end
  end

  local base = u * LANE_KEYS
  local ef_lanes = b.ef and b.ef.lanes
  for i = 1, LANE_KEYS do
    local key = base + i
    if ef_lanes and ef_lanes[key] ~= nil then
      return false
    end
    local lr = b.lanes and b.lanes[key]
    if lr then
      if lr[16] or lr[8] then
        return false
      end
      if sk ~= 2 then
        if ((lr[1] or 0) > 0 and (lr[7] or 0) < 3) or (is_sp and i <= 4 and lr[14] and (lr[1] or 0) > 0) then
          return false
        end
      end
    end
  end

  local ok_sub, final_due = check_subjects_for_sleep(b, cert, u, ctx, due_t, sk)
  if not ok_sub then
    return false
  end
  return true, final_due, sk, is_sp, rec[9] or 0
end

function M.skip_watch(b, u)
  if not (O.cert_v2 and b and b.cert and u) then
    return false
  end
  local now = cb_now_tick()
  local ceil_ticks = math_max(1, floor(tonumber(O.cert_ceil) or 48))
  local ctx = make_ctx(b, b.cert, now, ceil_ticks)
  local ok = eval_unit_sleep(b, b.cert, u, ctx)
  return ok == true
end

local function list_changed_check(b, sc, list)
  local nosort = O.watch_nosort == true
  local ver = nosort and -(b.wlver or 0) - 1 or (b.wver or 0)
  local fe = O.feed_edges == true
  local inf = O.inputs_first == true
  local ins = options.ins_driven ~= nil and options.ins_driven() == true or false
  local wc = b.wcache
  local sr = wc and wc.sr or 0
  local n = #list
  local f1 = n > 0 and list[1] or nil
  local fn = n > 0 and list[n] or nil
  if wc and wc.list == list then
    if sc.has_cache and sc.wcache_mode == true and sc.ver == ver and sc.fe == fe and sc.inf == inf
        and sc.ins == ins and sc.sr == sr and sc.list_n == n and sc.f1 == f1 and sc.fn == fn then
      return false, true, ver, fe, inf, ins, sr, n, f1, fn, nil
    end
    return true, true, ver, fe, inf, ins, sr, n, f1, fn, nil
  end
  local h = 0
  for i = 1, n do
    h = (h * 131 + (list[i] or 0)) % 2147483647
  end
  if sc.has_cache and sc.wcache_mode == false and sc.ver == ver and sc.fe == fe and sc.inf == inf
      and sc.ins == ins and sc.sr == sr and sc.list_n == n and sc.f1 == f1 and sc.fn == fn and sc.list_h == h then
    return false, false, ver, fe, inf, ins, sr, n, f1, fn, h
  end
  return true, false, ver, fe, inf, ins, sr, n, f1, fn, h
end

local function reconcile_list(sc, list)
  local n = #list
  for i = 1, n do
    SCR_IN_LIST[list[i]] = true
  end
  for i = sc.sleep_n or 0, 1, -1 do
    local u = sc.sleep_list[i]
    if not SCR_IN_LIST[u] then
      sleep_remove(sc, u)
    end
  end
  local old_an = sc.active_n or 0
  local act = sc.active
  local apos = sc.active_pos
  for i = 1, old_an do
    apos[act[i]] = nil
  end
  local new_an = 0
  local sleep_t = sc.sleep
  for i = 1, n do
    local u = list[i]
    if sleep_t[u] == nil and not apos[u] then
      new_an = new_an + 1
      act[new_an] = u
      apos[u] = new_an
    end
  end
  for i = new_an + 1, old_an do
    act[i] = nil
  end
  sc.active_n = new_an
  for i = 1, n do
    SCR_IN_LIST[list[i]] = nil
  end
  sc.dirty = true
end

function M.reset()
  for i = 1, #SCR_WOKE_ARR do
    SCR_WOKE[SCR_WOKE_ARR[i]] = nil
    SCR_WOKE_ARR[i] = nil
  end
end

function M.filter_watch(b, cert, list)
  if #list == 0 then
    local sc = cert.sched
    if sc and ((sc.sleep_n or 0) > 0 or (sc.active_n or 0) > 0) then
      reconcile_list(sc, list)
      sc.out = nil
      sc.prev_out_len = 0
      sc.dirty = false
    end
    return list
  end
  local sc = ensure_sched(cert)
  local now = cb_now_tick()
  local ceil_ticks = math_max(1, floor(tonumber(O.cert_ceil) or 48))
  local ctx = make_ctx(b, cert, now, ceil_ticks)

  -- 1. Pop due sleepers from min-heap (periodic refreshes & pflow/splitq due ticks).
  local woke_n = 0
  while (sc.heap_n or 0) > 0 and sc.heap_t[1] <= now do
    local t, u = heap_pop(sc)
    if sc.sleep[u] == t then
      sleep_remove(sc, u)
      active_add(sc, u)
      if not SCR_WOKE[u] then
        SCR_WOKE[u] = true
        woke_n = woke_n + 1
        SCR_WOKE_ARR[woke_n] = u
      end
    else
      note_count("q_sched_stale", 1)
    end
  end

  -- 2. Reconcile membership if watch_order or caller list changed.
  local changed, wmode, ver, fe, inf, ins, sr, ln, f1, fn, lh = list_changed_check(b, sc, list)
  if changed then
    reconcile_list(sc, list)
    sc.has_cache = true
    sc.wcache_mode = wmode
    sc.ver, sc.fe, sc.inf, sc.ins, sc.sr = ver, fe, inf, ins, sr
    sc.list_n, sc.f1, sc.fn, sc.list_h = ln, f1, fn, lh
  end

  -- 3. Inexpensive wake check on sleeping units BEFORE lane data / cert checks.
  local sl = sc.sleep_list
  for i = sc.sleep_n or 0, 1, -1 do
    local u = sl[i]
    if unit_must_wake_fast(b, sc, u, ctx) then
      sleep_remove(sc, u)
      active_add(sc, u)
    end
  end

  -- 4. Check only active units (skipping just-popped periodic refreshes so they execute once).
  local act = sc.active
  for i = sc.active_n or 0, 1, -1 do
    local u = act[i]
    if not SCR_WOKE[u] then
      local can_sleep, due_t, sk, is_sp, r9 = eval_unit_sleep(b, cert, u, ctx)
      if can_sleep then
        active_remove(sc, u)
        sleep_add(sc, u, due_t, sk, is_sp, r9)
      end
    end
  end

  for i = 1, woke_n do
    SCR_WOKE[SCR_WOKE_ARR[i]] = nil
    SCR_WOKE_ARR[i] = nil
  end

  -- 5. Return cached output when unchanged (zero allocations); rebuild only on transition.
  local res
  if sc.dirty or ((sc.sleep_n or 0) > 0 and sc.out == nil) then
    local prev_len = sc.prev_out_len or -1
    if (sc.sleep_n or 0) == 0 then
      sc.out = nil
      sc.prev_out_len = ln
      res = list
    else
      local out = sc.out_buf
      if not out then
        out = {}
        sc.out_buf = out
      end
      local old_len = #out
      local m = 0
      local sleep_t = sc.sleep
      for i = 1, ln do
        local u = list[i]
        if sleep_t[u] == nil then
          m = m + 1
          out[m] = u
        end
      end
      for i = m + 1, old_len do
        out[i] = nil
      end
      sc.out = out
      sc.prev_out_len = m
      res = out
    end
    if b.fsb and sc.prev_out_len == prev_len then
      b.fsb = nil
    end
    sc.dirty = false
  else
    res = (sc.sleep_n or 0) == 0 and list or sc.out
  end

  local total_skipped = sc.sleep_n or 0
  if total_skipped > 0 and BS and BS.counts then
    BS.counts.cert_watch_skip = (BS.counts.cert_watch_skip or 0) + total_skipped
  end
  if (sc.sleep_split_n or 0) > 0 then
    note_count("q_split_skip_unit", sc.sleep_split_n)
  end
  return res
end

return M
