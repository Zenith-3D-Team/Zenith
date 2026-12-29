-- Read-only lane telemetry for the dev menu. No entity reads, simulation writes or
-- reliable queue traffic. Only the session that opted in gets a short-lived stream.
local options = require("scripts.belt_sim_options")
local transport = require("scripts.transport")
local perf = require("scripts.perf")
local profile = require("scripts.profile")
local loaded = require("scripts.loaded")
local M = {}
local sessions = setmetatable({}, {__mode = "k"})
local hooked = false
local active
local PART = 40

local C1_COUNT_KEYS = {
  "dc_api_total", "dc_items_sum", "dc_cache_hit", "dc_cache_miss", "dc_topo_evict",
  "occ_check_line", "occ_two_call_try", "occ_two_call_hit", "occ_l3_probe", "occ_one_kind",
  "id_front_moved", "id_sxp", "id_hold", "id_pflow", "id_asked", "id_event",
  "meta_cache_hit", "meta_cache_miss", "meta_split_extra", "meta_topo_hit", "meta_topo_fail",
  "q_split_visit", "q_split_skip_side", "q_split_skip_unit", "q_actq_stale", "q_anchor_stale", "q_sched_stale",
  "sxp_fresh_hit", "sxp_blocked_skip", "sxp_meta_snap",
  "rd_sl_emit", "rd_already_tick", "rd_empty_fast", "rd_reused_items",
  "wake_flow_filtered", "wake_coalesced", "wake_up_hops",
  "corr_bre_light", "corr_bre_full", "corr_cert_audit",
  "cb_craft_total", "cb_craft_tracked", "cb_craft_offview",
  "sched_slow", "sched_blocked", "sched_unblocked", "sched_late", "sched_lost",
}

local C1_MAX_KEYS = {
  "age_sched_max", "age_bre_max", "age_scan_max",
}

M.C1_COUNT_KEYS = C1_COUNT_KEYS
M.C1_MAX_KEYS = C1_MAX_KEYS

local PERF_STATE_KEYS = {
  "bfar_rounds", "bs_budget_yield", "budget_account", "far_lanes", "mp_phase", "splitter_fix", "spread_bursts",
  "opt_034_master", "prof_034", "obs_cache_034", "lod_opt_034", "map_inval_034", "circuit_ev_034",
}

local bound_counts = nil
local prev_c1 = {}
local prev_c1_max = {}
local synced_epoch = -1
local viewer_stats = { active_ticks = 0, rows = 0, lost = 0, missing = 0, last_tick = 0, last_rows = 0 }

local function resolve_counts(h)
  if h and h.counts then
    return h.counts
  end
  if bound_counts then
    return bound_counts
  end
  local bs = loaded.get("belt_sim")
  if bs and bs.counts then
    bound_counts = bs.counts
    return bound_counts
  end
  return nil
end

function M.bind_counts(counts)
  bound_counts = counts
end

function M.register_c1_key(key, is_max)
  if type(key) ~= "string" or key == "" then
    return
  end
  local list = is_max and C1_MAX_KEYS or C1_COUNT_KEYS
  for i = 1, #list do
    if list[i] == key then
      return
    end
  end
  list[#list + 1] = key
end

local function reset_c1_baseline(src)
  local counts = src or resolve_counts(nil)
  for i = 1, #C1_COUNT_KEYS do
    local k = C1_COUNT_KEYS[i]
    prev_c1[k] = counts and counts[k] or 0
  end
  for i = 1, #C1_MAX_KEYS do
    local k = C1_MAX_KEYS[i]
    prev_c1_max[k] = 0
  end
  viewer_stats.active_ticks = 0
  viewer_stats.rows = 0
  viewer_stats.lost = 0
  viewer_stats.missing = 0
  viewer_stats.last_rows = 0
  synced_epoch = profile.window_epoch()
end

function M.snapshot_c1(counts)
  local src = counts or resolve_counts(nil)
  local out = {}
  for i = 1, #C1_COUNT_KEYS do
    local k = C1_COUNT_KEYS[i]
    out[k] = src and src[k] or 0
  end
  for i = 1, #C1_MAX_KEYS do
    local k = C1_MAX_KEYS[i]
    out[k] = src and src[k] or 0
  end
  return out
end

function M.viewer_snapshot()
  return {
    hooked = hooked,
    active_ticks = viewer_stats.active_ticks,
    rows = viewer_stats.rows,
    lost = viewer_stats.lost,
    missing = viewer_stats.missing,
    last_tick = viewer_stats.last_tick,
    last_rows = viewer_stats.last_rows,
  }
end

-- Zero-alloc per-tick sync of C1 counters/maxima from bs.counts into profile when prof034_on().
function M.sync_c1(counts)
  if not profile.prof034_on() then
    return false
  end
  local src = counts or resolve_counts(nil)
  if not src then
    return false
  end
  local ep = profile.window_epoch()
  if synced_epoch ~= ep then
    reset_c1_baseline(src)
  end
  for i = 1, #C1_COUNT_KEYS do
    local k = C1_COUNT_KEYS[i]
    local v = src[k]
    if v ~= nil then
      local prev = prev_c1[k] or 0
      if v > prev then
        profile.note_bs_count(k, v - prev)
        prev_c1[k] = v
      elseif v < prev then
        prev_c1[k] = v
      end
    end
  end
  for i = 1, #C1_MAX_KEYS do
    local k = C1_MAX_KEYS[i]
    local v = src[k]
    if v ~= nil and v > 0 then
      local prev = prev_c1_max[k] or 0
      if v > prev then
        profile.note_bs_max(k, v)
        prev_c1_max[k] = v
      elseif v < prev then
        prev_c1_max[k] = v
      end
    end
  end
  return true
end

local function sync_tick_end()
  M.sync_c1(resolve_counts(nil))
end

profile.on_reset(reset_c1_baseline)
profile.on_tick_end(sync_tick_end)

function M.command(param)
  local cmd, radius = param:match("^viewer%s+([%a%d_]+)%s*(%d*)$")
  if cmd == "counts" or cmd == "c1" then
    return {helpers.table_to_json({
      tick = game.tick,
      prof034 = profile.prof034_on(),
      hooked = hooked,
      counts = M.snapshot_c1(),
      viewer = M.viewer_snapshot(),
    })}
  end
  local c = storage.f3d.client
  if not c then return { "No connected viewer" } end
  if cmd == "state" then
    local flags, overrides = {}, storage.f3d_bs or {}
    for k, default in pairs(options.OPTIONS) do
      local v = overrides[k]
      if v == nil then v = default end
      flags[k] = v
    end
    local performance = {}
    for _, k in ipairs(PERF_STATE_KEYS) do
      if perf.OPTIONS[k] ~= nil then performance[k] = perf.on(k) end
    end
    local payload = {flags=flags, perf=performance, tick=game.tick, speed=game.speed}
    if profile.prof034_on() or hooked then
      payload.c1 = M.snapshot_c1()
      payload.viewer = M.viewer_snapshot()
    end
    return {helpers.table_to_json(payload)}
  end
  if cmd == "off" then
    sessions[c] = nil
    return {"viewer off"}
  end
  if cmd == "on" then
    sessions[c] = {until_tick=game.tick + 360, radius=math.min(48, math.max(3, tonumber(radius) or 14))}
    hooked = true
    return {"viewer on"}
  end
  return {"viewer state | on [radius] | off"}
end

local function in_radius(key)
  local a = active
  if not a or not key or not a.meta then return false end
  local m = a.meta(key)
  if not m then return false end
  local x, y = tonumber(m[7]), tonumber(m[8])
  return x ~= nil and y ~= nil and math.abs(x - a.x) <= a.r and math.abs(y - a.y) <= a.r
end

local function ensure_cause(a, cause)
  local key = tostring(cause or "unknown")
  local c = a.by_cause[key]
  if not c then
    c = { ev = 0, uniq = {}, uniq_count = 0, dc = 0, cached = 0, dup = 0, avoid = 0, redun = 0, est_cost = 0 }
    a.by_cause[key] = c
  end
  return c
end

local function add_chain(key, step_label)
  local a = active
  if not a or not key or not step_label then return end
  local ch = a.chains[key]
  if not ch then
    if a.chain_lanes >= 40 or not in_radius(key) then return end
    ch = {}
    a.chains[key] = ch
    a.chain_lanes = a.chain_lanes + 1
  end
  if #ch < 6 then
    ch[#ch + 1] = tostring(step_label)
  end
end

-- m is the same fixed-point start / midpoint / end record as bs.lm.
-- Preserve multiple causes in order, even for the same lane within one tick.
local function mark(key, cause, count)
  local a = active
  a.totals[cause] = (a.totals[cause] or 0) + 1
  local m = a.meta(key)
  if not m then
    a.missing = a.missing + 1
    return
  end
  local x, y = tonumber(m[7]), tonumber(m[8])
  if math.abs(x-a.x) > a.r or math.abs(y-a.y) > a.r then return end
  local n = #a.rows
  if n >= a.limit then
    a.omitted = a.omitted + 1
    return
  end
  a.rows[n+1] = {key, cause, count or -1, tonumber(m[2]), tonumber(m[5]), tonumber(m[6]),
    x, y, tonumber(m[9]), tonumber(m[10])}
end

local function viewer_read(key, cause, count, used_dc, necessity, est_units)
  local a = active
  if not a then return end
  local cname = tostring(cause or "unknown")
  local c = ensure_cause(a, cname)
  c.ev = c.ev + 1
  if key and not c.uniq[key] then
    c.uniq[key] = true
    c.uniq_count = c.uniq_count + 1
  end
  if used_dc and not (key and a.dc_seen[key]) then
    c.dc = c.dc + 1
  end
  if necessity == "redundant" then
    c.redun = c.redun + 1
  end
  c.est_cost = c.est_cost + (tonumber(est_units) or 0)
  if key then
    add_chain(key, "Full read (" .. cname .. ")")
  end
end

local function viewer_dc(key, is_hit, cause)
  local a = active
  if not a then return end
  if key then
    a.dc_seen[key] = true
  end
  if is_hit then
    a.dc_reused = a.dc_reused + 1
    if cause ~= nil then
      local c = ensure_cause(a, cause)
      c.cached = c.cached + 1
    end
  else
    a.dc_total = a.dc_total + 1
    if cause ~= nil then
      local c = ensure_cause(a, cause)
      c.dc = c.dc + 1
    end
  end
end

local function viewer_dup(key, cause)
  local a = active
  if not a then return end
  local cname = tostring(cause or "unknown")
  a.dup_suppressed = a.dup_suppressed + 1
  local c = ensure_cause(a, cname)
  c.dup = c.dup + 1
  if key then
    add_chain(key, "Dup suppressed (" .. cname .. ")")
    if in_radius(key) then
      mark(key, "fr_dedup", -1)
    end
  end
end

local function viewer_avoid(key, cause, count)
  local a = active
  if not a then return end
  local cname = tostring(cause or "unknown")
  a.reads_avoided = a.reads_avoided + 1
  local c = ensure_cause(a, cname)
  c.avoid = c.avoid + 1
  if key and in_radius(key) then
    mark(key, "fr_avoid", count or -1)
  end
end

local function viewer_cause(key, step_label)
  add_chain(key, step_label)
end

local function viewer_sp(unit, checks_avoided_delta, reason_str)
  local a = active
  if not a or unit == nil then return end
  local delta = math.max(0, math.floor(tonumber(checks_avoided_delta) or 0))
  a.sp_checks_avoided = a.sp_checks_avoided + delta
  local uk = tostring(unit)
  local entry = a.sp_by_unit[uk]
  if not entry then
    if a.sp_units_n >= 128 then return end
    entry = { 0, tostring(reason_str or "") }
    a.sp_by_unit[uk] = entry
    a.sp_units_n = a.sp_units_n + 1
  end
  entry[1] = entry[1] + delta
  if reason_str ~= nil and reason_str ~= "" then
    entry[2] = tostring(reason_str)
  end
end

function M.skipped(b, unit, cause)
  local base = unit * 8
  for i = 1, 8 do
    if b.lanes[base+i] then mark(base+i, cause) end
  end
end

function M.start(h)
  if not hooked then
    return false
  end
  local tv = profile.prof034_on() and profile.accum_start("bs.viewer") or nil
  h.mark, h.viewer_read, h.viewer_dc, h.viewer_dup, h.viewer_avoid, h.viewer_cause, h.viewer_sp, active =
    nil, nil, nil, nil, nil, nil, nil, nil
  local s = storage.f3d
  local c, f = s.client, s.focus
  local cfg = sessions[c]
  if not cfg or not f then
    if next(sessions) == nil then
      hooked = false
    end
    if tv then profile.accum_stop("bs.viewer", tv) end
    return false
  end
  if cfg.until_tick < game.tick then
    sessions[c] = nil
    if next(sessions) == nil then
      hooked = false
    end
    if tv then profile.accum_stop("bs.viewer", tv) end
    return false
  end
  active = {
    x = f.x * 256, y = f.y * 256, r = cfg.radius * 256, rows = {}, totals = {}, omitted = 0, missing = 0,
    meta = h.viewer_meta, limit = game.speed <= 0.1 and 1600 or 360,
    by_cause = {}, dc_total = 0, dc_reused = 0, dc_seen = {}, dup_suppressed = 0, reads_avoided = 0,
    chains = {}, chain_lanes = 0, sp_checks_avoided = 0, sp_by_unit = {}, sp_units_n = 0,
  }
  h.mark = mark
  h.viewer_read = viewer_read
  h.viewer_dc = viewer_dc
  h.viewer_dup = viewer_dup
  h.viewer_avoid = viewer_avoid
  h.viewer_cause = viewer_cause
  h.viewer_sp = viewer_sp
  if tv then
    profile.note_count("viewer_active_ticks", 1)
    profile.accum_stop("bs.viewer", tv)
  end
  return true
end

function M.finish(h)
  local tv = (active or hooked) and profile.prof034_on() and profile.accum_start("bs.viewer") or nil
  local a = active
  active, h.mark, h.viewer_read, h.viewer_dc, h.viewer_dup, h.viewer_avoid, h.viewer_cause, h.viewer_sp =
    nil, nil, nil, nil, nil, nil, nil, nil
  if not a then
    if tv then profile.accum_stop("bs.viewer", tv) end
    return
  end
  local nrows = #a.rows
  viewer_stats.active_ticks = viewer_stats.active_ticks + 1
  viewer_stats.rows = viewer_stats.rows + nrows
  viewer_stats.lost = viewer_stats.lost + a.omitted
  viewer_stats.missing = viewer_stats.missing + a.missing
  viewer_stats.last_tick = game.tick
  viewer_stats.last_rows = nrows
  local by_cause = {}
  for cause, c in pairs(a.by_cause) do
    by_cause[cause] = {
      c.ev, c.uniq_count, c.dc, c.cached, c.dup, c.avoid, c.redun, math.floor(c.est_cost + 0.5)
    }
  end
  local chains = {}
  for k, steps in pairs(a.chains) do
    if #steps > 0 then
      chains[tostring(k)] = table.concat(steps, " → ")
    end
  end
  local fr_meta
  if next(by_cause) ~= nil or a.dc_total > 0 or a.dc_reused > 0 or a.dup_suppressed > 0 or a.reads_avoided > 0 or next(chains) ~= nil then
    fr_meta = {
      by_cause = next(by_cause) ~= nil and by_cause or nil,
      dc_total = a.dc_total,
      dc_reused = a.dc_reused,
      dup_suppressed = a.dup_suppressed,
      reads_avoided = a.reads_avoided,
      chains = next(chains) ~= nil and chains or nil,
    }
  end
  local sp_bridge
  if a.sp_checks_avoided > 0 or next(a.sp_by_unit) ~= nil then
    sp_bridge = {
      checks_avoided = a.sp_checks_avoided,
      by_unit = next(a.sp_by_unit) ~= nil and a.sp_by_unit or nil,
    }
  end
  local parts = math.max(1, math.ceil(nrows/PART))
  for part = 1, parts do
    local rows = {}
    for j = (part-1)*PART+1, math.min(part*PART, nrows) do
      rows[#rows+1] = a.rows[j]
    end
    transport.send_now({t="btrace", k=game.tick, si=storage.f3d.surface_index, sp=game.speed,
      part=part, parts=parts, lost=a.omitted, missing=a.missing,
      totals=part == 1 and a.totals or nil,
      fr_meta=part == 1 and fr_meta or nil,
      sp_bridge=part == 1 and sp_bridge or nil,
      rows=rows})
  end
  if tv then
    if nrows > 0 then profile.note_count("viewer_rows", nrows) end
    if a.omitted > 0 then profile.note_count("viewer_lost", a.omitted) end
    if a.missing > 0 then profile.note_count("viewer_missing", a.missing) end
    M.sync_c1(resolve_counts(h))
    profile.accum_stop("bs.viewer", tv)
  end
end

return M
