-- Run-time switches (`/f3d-bs`) and derived area/budget/rate helpers for belt_sim.lua.
-- `storage.f3d_bs` is mutated only from `option_command`; `storage.f3d.bs` bound fields only from `bound` (on_tick).

local budget = require("scripts.budget")
local perf = require("scripts.perf")
local mp = require("scripts.mp")
local rate = require("scripts.rate")
local write = require("scripts.belt_sim_write")
local launch = require("scripts.launch_session")
local loaded = require("scripts.loaded")

local M = {}

local floor = math.floor

-- Belt units per work-budget unit (belt_items.lua's).
local UNITS_PER_BUDGET_UNIT = 20
M.UNITS_PER_BUDGET_UNIT = UNITS_PER_BUDGET_UNIT

-- Numbers a `bs` part holds, about (a lane's items are never split); fewer under a small send_cap.
local PART_NUMBERS = 4000

-- The bridge's own bound constants (see `bound`).
local BOUND_SHARE = 0.6
local BOUND_OVER, BOUND_UNDER = 3, 30
local BOUND_CUT, BOUND_ROOM = 0.85, 0.6

M.OPTIONS = { feed_edges = true, full_area = true, inputs_first = true, line_rereads = true, bound = 0.6,
  actor_backoff = true, drift_far = true, bre_cap = 192, quiet_backoff = true, pc_ids = false, hold_inputs = true,
  area = "square", trace_near = 48, trace_hops = 200, trace_down = 8, checkpoints = false, crossings = "hints",
  own_rate = true, period_max = 6, drift_watched = false, walk_load = 1200, walk_near = 96, send_cap = 30000,
  extra_spread = true, quiet_first = true, watch_nosort = true, scan_step = true, scan_step_wide = true,
  scan_step_min = 12, scan_step_near = 0, drop_margin = 16, take_slice = true, load_budget = true, edge_budget = true,
  far_load_cap = true, two_call = true,
  far_tier = false, far_ring = 96, far_units = 1200, target_spots = true, drill_tails = true, built_now = true,
  lane_next = true, near_spool = true,
  ins_driven = true, ins_ho = true, ins_window = 4, quiet_pc = true, quiet_pc_max = 3600,
  two_call_full = 16, settled_flow_only = true, watch_lean = true, scan_incremental = true, wake_strict = true,
  bre_bump = true, dl_repeat = 2, drift_quiet = true, machine_sleep = true, splitter_sleep = true,
  drift_ins_quiet = true, splitter_tier = true, splitter_near = 56, splitter_far_skip = 3, splitter_screen = true,
  step_dc = true, spool_clients = true,
  fs_bands = true, fs_near = 64, fs_band = 48, fs_growth = 2, fs_max = 3600, fs_tails_band = 2, fs_squeeze_max = 8,
  fs_cap = 200000, fs_parts = 4, fs_reload_far = 64, fs_subs = true, grp = false, sx_packed = true, sx_beat = 300, sx_units = 3000,
  -- Belt v2 scheduling defaults (E1): drills scheduled on shared world state; `sched_mach` Deprecated (replaced by `mach_anchor`).
  sched = true, sched_send = true, sched_cap = 256, sched_verify_max = 16, grp_beat = 300,
  grp_sum = false, grp_sum_sched = false, grp_sum_units = 2000, sched_mach = false,
  grp_sum_min = 60, grp_read = false, sched_loader = false,
  grp_nopc = false, grp_norun = false, sched_noread = true,
  sched_seek_lean = true, sched_shed = true, sched_shed_p = 12, sched_plain_reads = true, sched_world = true,
  sched_hold_prog = true, sched_find_newest = true, sched_observe = false, sched_status_lazy = true,
  put_log = false, walk_far_fix = true, walk_load_prio = false,
  hand_puts = true, hand_takes = true, hand_held = true, hand_verify = 600, hand_p = 6,
  split_quiet = false, split_quiet_packed = true, split_teach = 2, split_verify = 300, split_verify_max = 3600, split_hold = 1800, split_p = 6,
  sxp_fix = false, sxp_fine = 0, sxp_fine_units = 600, sx_turns = 6, view_pace = 1, sx_leave_now = true, anchor_view = 2,
  cert_reads = true, cert_ceil = 48, cert_p = 6, cert_confirm = 20, cert_high = 850, cert_units = 60, cert_reserve = 40, cert_view = 300, view_turn = true,
  edge_flow = true, edge_flow_cap = 512, edge_flow_open = 1, edge_flow_dead = true,  -- edge flow on by default (owner)
  edge_flow_lean = true, edge_flow_late = 300, edge_flow_flush_even = true, edge_watch_lean = true, edge_next_dirty = true, edge_flow_list = true,
  ins_eager = false, event_lean = false, cert_whole = false, dc_lean = true, kind_lean = true, id_handles = true, id_handles_check = false, hand_keep = true, edge_keep = 128, edge_keep_ids = true, edge_empty_free = true,
  let_repeat = 2, bre_keep_left = true, bre_gone = true, prune_carry = true, edge_gap_tick = true,
  mach_anchor = true, anchor_cap = 256, anchor_swing_sleep = true, anchor_pnet = true, anchor_no_win = true, anchor_put_ir = false,
  sxp_stand_skip = false, sxp_stand_sleep = false, bre_run_v2 = true, tail_lean = true,
  pace = true, freeze_watch = true, walk_lead = 0, walk_scan_finds = 2,
  drop_ttl = 0, drop_ttl_margin = 0, cache_ttl = 0, scan_tick_cap = 0, reload_cap = 0, pf_verify = true,
  scan_delta = true, tick_dc = true, geom_cache = true, warm_from_bs = true, bre_single_lane = true, split_learn = true,
  hrun_compress = true, cert_v2 = true,
  det_split = true, det_adaptive_verify = true, det_backpressure = true, det_equiv_flow = true,
  det_fullread_opt = true, det_graduated_verify = true, det_dedup_reads = true, det_watched_opt = true,
  det_tail_opt = true, det_ins_opt = false, det_audit_cap = 16,
  opt_034_master = true, cert_sched_034 = true, split_evid_034 = true, lane_wake_034 = true,
  scan_retain_034 = true, anchor_034 = true, anchor_chest_034 = true,
  craft_events_034 = true, craft_events_count_only = false, hand_geom_034 = true, drill_sched_034 = true,
  settled_packed_noread = true,
  edge_heartbeat = true,
  -- (belt_sim_edge.lua, belt_sim_ahead.lua: Experimental, owner belts, off, graduation 0.3.4)
  edge_flow_end = false, splitter_ahead = 0,
  -- (belt_playback.lua: Experimental, owner belts, off, graduation 0.3.5)
  playback = false, playback_every = 6, playback_lanes = 900, playback_lanes_1 = 450, playback_lanes_2 = 0 }
M.OPTION_ORDER = { "feed_edges", "full_area", "inputs_first", "line_rereads", "bound", "actor_backoff", "drift_far",
  "bre_cap", "quiet_backoff", "pc_ids", "hold_inputs", "area", "trace_near", "trace_hops", "trace_down",
  "checkpoints", "crossings", "own_rate", "period_max", "drift_watched", "walk_load", "walk_near", "send_cap",
  "extra_spread", "quiet_first", "watch_nosort", "scan_step", "scan_step_wide", "scan_step_min", "scan_step_near", "drop_margin",
  "take_slice", "load_budget", "edge_budget", "far_load_cap", "two_call", "far_tier", "far_ring",
  "far_units", "target_spots", "drill_tails", "built_now", "lane_next", "near_spool", "ins_driven", "ins_ho",
  "ins_window", "quiet_pc", "quiet_pc_max", "two_call_full", "settled_flow_only", "watch_lean", "scan_incremental",
  "wake_strict", "bre_bump", "dl_repeat", "drift_quiet", "machine_sleep", "splitter_sleep",
  "drift_ins_quiet", "splitter_tier", "splitter_near", "splitter_far_skip", "splitter_screen", "step_dc", "spool_clients",
  "fs_bands", "fs_near", "fs_band", "fs_growth", "fs_max", "fs_tails_band", "fs_squeeze_max",
  "fs_cap", "fs_parts", "fs_reload_far", "fs_subs", "grp", "sx_packed", "sx_beat", "sx_units",
  "sched", "sched_send", "sched_cap", "sched_verify_max", "grp_beat",
  "grp_sum", "grp_sum_sched", "grp_sum_units", "sched_mach",
  "grp_sum_min", "grp_read", "sched_loader",
  "grp_nopc", "grp_norun", "sched_noread",
  "sched_seek_lean", "sched_shed", "sched_shed_p", "sched_plain_reads", "sched_world",
  "sched_hold_prog", "sched_find_newest", "sched_observe", "sched_status_lazy", "put_log", "walk_far_fix",
  "walk_load_prio", "hand_puts", "hand_takes", "hand_held", "hand_verify", "hand_p",
  "split_quiet", "split_quiet_packed", "split_teach", "split_verify", "split_verify_max", "split_hold", "split_p",
  "sxp_fix", "sxp_fine", "sxp_fine_units", "sx_turns", "view_pace", "sx_leave_now", "anchor_view",
  "cert_reads", "cert_ceil", "cert_p", "cert_confirm", "cert_high", "cert_units", "cert_reserve", "cert_view", "view_turn",
  "edge_flow", "edge_flow_cap", "edge_flow_open", "edge_flow_dead",
  "edge_flow_lean", "edge_flow_late", "edge_flow_flush_even", "edge_watch_lean", "edge_next_dirty", "edge_flow_list",
  "ins_eager", "event_lean", "cert_whole", "dc_lean", "kind_lean", "id_handles", "id_handles_check", "hand_keep", "edge_keep", "edge_keep_ids", "edge_empty_free",
  "let_repeat", "bre_keep_left", "bre_gone", "prune_carry", "edge_gap_tick",
  "mach_anchor", "anchor_cap", "anchor_swing_sleep", "anchor_pnet", "anchor_no_win", "anchor_put_ir",
  "sxp_stand_skip", "sxp_stand_sleep", "bre_run_v2", "tail_lean",
  "pace", "freeze_watch", "walk_lead", "walk_scan_finds",
  "drop_ttl", "drop_ttl_margin", "cache_ttl", "scan_tick_cap", "reload_cap", "pf_verify",
  "scan_delta", "tick_dc", "geom_cache", "warm_from_bs", "bre_single_lane", "split_learn", "hrun_compress", "cert_v2",
  "det_split", "det_adaptive_verify", "det_backpressure", "det_equiv_flow",
  "det_fullread_opt", "det_graduated_verify", "det_dedup_reads", "det_watched_opt",
  "det_tail_opt", "det_ins_opt", "det_audit_cap",
  "opt_034_master", "cert_sched_034", "split_evid_034", "lane_wake_034",
  "scan_retain_034", "anchor_034", "anchor_chest_034",
  "craft_events_034", "craft_events_count_only", "hand_geom_034", "drill_sched_034",
  "settled_packed_noread",
  "edge_heartbeat", "edge_flow_end", "splitter_ahead",
  "playback", "playback_every", "playback_lanes", "playback_lanes_1", "playback_lanes_2" }
-- The values a word switch takes.
M.OPTION_VALUES = { area = { square = true, trace = true }, crossings = { sim = true, game = true, hints = true } }
-- Numbers allowed past the usual 100000 (`/f3d-bs`).
M.OPTION_MAX = { fs_cap = 10000000 }

local O = {}
M.O = O
write.O = O -- belt_sim_write.lua reads the switches through this (it can't require this module back)

local EMPTY_T = {}
local defaults_loaded = false
local opt_dirty = true
local last_tbl = nil
local last_has_keys = false
local last_order_n = 0

function M.mark_dirty()
  opt_dirty = true
end

function M.read_options()
  local raw = storage and storage.f3d_bs
  local n_order = #M.OPTION_ORDER
  local has_keys = raw ~= nil and next(raw) ~= nil
  if not opt_dirty and defaults_loaded and last_order_n == n_order then
    if raw == nil and last_tbl == nil and not last_has_keys then
      return
    end
    if raw == last_tbl and not has_keys and not last_has_keys then
      return
    end
  end
  local set = raw or EMPTY_T
  for i = 1, n_order do
    local k = M.OPTION_ORDER[i]
    local v = set[k]
    if v == nil then
      v = M.OPTIONS[k]
    end
    O[k] = v
  end
  defaults_loaded = true
  opt_dirty = false
  last_tbl = raw
  last_has_keys = has_keys
  last_order_n = n_order
end

-- (ins_driven) Whether inserters' belts are read on their hands' takes and puts: it needs the actors' checks.
function M.ins_driven()
  return O.ins_driven and O.inputs_first and not O.checkpoints
end

-- Master toggle for deterministic splitter & Phase 10 full-read elimination (OFF = exact legacy fallback).
function M.det_on()
  return O.det_split == true
end

-- Master toggle for Phase 10 full-read elimination (requires det_split on).
function M.det_fr_on()
  return O.det_split == true and O.det_fullread_opt == true
end

-- Master runtime gate for the 0.3.3 bridge optimizations (default on from 0.3.3; off for a session with the
-- "Zenith (belt v1)" launch file; opt_034_master=off forces all off).
function M.exp(name)
  return O.opt_034_master == true and O[name] == true
end

-- Numbers a part holds under the send_cap in force (O is read at each tick's start).
function M.part_numbers()
  local cap = tonumber(O.send_cap) or 0
  if cap > 0 and cap < 30000 then
    return math.max(400, floor(cap / 7.5))
  end
  return PART_NUMBERS
end

-- The bytes a tick send_cap allows (no cap: everything at once).
function M.send_cap()
  local cap = tonumber(O.send_cap) or 0
  return cap > 0 and cap or math.huge
end

-- The counters of every client that `/f3d-bs bytes` gives a rate a second of (belt_sim.lua's M.counts, the same
-- for all clients): drift checks, far checks, `bre` lanes, builds, actors, splitter hints.
local BYTES_GLOBAL = { "read", "pc", "pc_watched", "pc_quiet", "far_checks", "bre_lanes", "bre_now", "built_loaded",
  "built_units", "actors", "acted", "mach_checks", "r_drill", "r_tail", "r_settle", "r_edges", "sx_sides", "sx_hinted",
  "sx_packed", "ins_takes", "ins_puts",
  "cert_checks", "cert_ok", "cert_drift", "cert_ceil", "cert_gov_skip", "cert_pc_skip", "cert_run_skip",
  "cert_settle_skip", "cert_tail_skip",
  "det_reads_avoided", "det_dup_suppressed", "det_dc_reused", "det_sp_checks_avoided" }

local function rate_list(t, secs, scale, fmt)
  local keys, total = {}, 0
  for k, v in pairs(t) do
    keys[#keys + 1] = k
    total = total + v
  end
  table.sort(keys, function(a, b)
    if t[a] ~= t[b] then
      return t[a] > t[b]
    end
    return a < b
  end)
  local parts = {}
  for _, k in ipairs(keys) do
    parts[#parts + 1] = k .. "=" .. string.format(fmt, t[k] / scale / secs)
  end
  return string.format(fmt, total / scale / secs), table.concat(parts, " ")
end

-- `/f3d-bs bytes [on|off]` (option_command).
function M.bytes_command(word, bs)
  local BY = write.bytes
  if word == "on" then
    BY.on, BY.t0, BY.per, BY.causes = true, game.tick, {}, {}
    BY.base = {}
    for _, k in ipairs(BYTES_GLOBAL) do
      BY.base[k] = bs.counts[k] or 0
    end
    return { "[Zenith] bs bytes on at " .. game.tick }
  elseif word == "off" then
    BY.on = false
    BY.t1 = game.tick
    return { "[Zenith] bs bytes off at " .. game.tick }
  elseif word ~= "" then
    return { "[Zenith] /f3d-bs bytes: on, off, or nothing to print" }
  end
  if not BY.base then
    return { "[Zenith] bs bytes: never on (/f3d-bs bytes on)" }
  end
  local secs = math.max(1, ((BY.on and game.tick or BY.t1 or game.tick) - BY.t0)) / 60
  local out = {}
  local ports = {}
  for port in pairs(BY.per) do
    ports[#ports + 1] = port
  end
  table.sort(ports)
  for _, port in ipairs(ports) do
    local per = BY.per[port]
    local kb, blocks = rate_list(per.b, secs, 1024, "%.2f")
    local rd, causes = rate_list(per.r, secs, 1, "%.1f")
    out[#out + 1] = string.format("[Zenith] bs bytes client %s over %.1f s: parts/s=%.1f KB/s=%s (%s); reads/s=%s (%s)",
      tostring(port), secs, per.parts / secs, kb, blocks, rd, causes)
    if per.g then
      -- (grp_sum: the lane groups' summaries a second by cause, belt_sim_group_sum.lua; their bytes are gs above.)
      local gn, gc = rate_list(per.g, secs, 1, "%.2f")
      out[#out] = out[#out] .. string.format("; gs/s=%s (%s)", gn, gc)
    end
  end
  local g = {}
  for _, k in ipairs(BYTES_GLOBAL) do
    local d = (bs.counts[k] or 0) - (BY.base[k] or 0)
    if d > 0 then
      g[#g + 1] = k .. "=" .. string.format("%.1f", d / secs)
    end
  end
  local line = string.format("[Zenith] bs bytes all clients over %.1f s, a second: %s%s", secs, table.concat(g, " "),
    BY.on and "" or " (off)")
  if BY.causes and write.CAUSE_KEYS then
    local cp = {}
    for _, ck in ipairs(write.CAUSE_KEYS) do
      local cv = BY.causes[ck]
      if cv and cv > 0 then
        cp[#cp + 1] = ck .. "=" .. tostring(cv)
      end
    end
    if #cp > 0 then
      line = line .. "; causes: " .. table.concat(cp, " ")
    end
  end
  out[#out + 1] = line
  return out
end

-- `/f3d-bs [name value]`: sets a switch (on/off, a number for bound, `default` for its default) and
-- says them all. Returns the lines to print.
local in_launch = false  -- (a `launch` pair is being set: launch_session.lua keeps its record)

function M.option_command(param, bs)
  -- (`/f3d-bs launch <name> <value>`: set for this session only (launch_session.lua); `launch reset` puts back what
  -- the launch pairs changed. Zenith sends the reset at each join, then its launcher's pairs.)
  local lrest = launch.match(param)
  if lrest then
    if lrest == "reset" then
      local n = launch.reset("f3d_bs", "f3d_bs_launch")
      opt_dirty = true
      M.read_options()
      return { "[Zenith] /f3d-bs launch reset: " .. n .. " put back" }
    end
    local lname = lrest:match("^([%w_]+)%s+%S+")
    if lname == nil or M.OPTIONS[lname] == nil then
      return { "[Zenith] /f3d-bs launch: no switch " .. tostring(lname or lrest) }
    end
    in_launch = true
    local ok, out = pcall(launch.apply, "f3d_bs", "f3d_bs_launch", lname, function()
      return M.option_command(lrest, bs)
    end)
    in_launch = false
    if not ok then
      error(out)
    end
    return out
  end
  -- (`/f3d-bs counts`: what has been read and checked since loading, bs.counts, for measuring.)
  if tostring(param or ""):match("^%s*counts%s*$") then
    local keys = {}
    for k in pairs(bs.counts) do
      keys[#keys + 1] = k
    end
    table.sort(keys)
    local parts = {}
    for _, k in ipairs(keys) do
      parts[#parts + 1] = k .. "=" .. tostring(bs.counts[k])
    end
    return { "[Zenith] bs counts " .. game.tick .. ": " .. table.concat(parts, " ") }
  end
  -- (`/f3d-bs reads`: the full lane reads by cause since loading, watched belts' and the rest's, and drift checks.)
  if tostring(param or ""):match("^%s*reads%s*$") then
    local parts = {}
    for _, c in ipairs(bs.READ_CAUSES) do
      local w, u = bs.counts["rw_" .. c] or 0, bs.counts["ru_" .. c] or 0
      if w + u > 0 then
        parts[#parts + 1] = c .. "=" .. w .. "/" .. u
      end
    end
    return { "[Zenith] bs reads " .. game.tick .. " (watched/unwatched): " .. table.concat(parts, " ")
      .. "; pc=" .. bs.counts.pc .. " pc_quiet=" .. (bs.counts.pc_quiet or 0) .. " woken=" .. (bs.counts.woken or 0) }
  end
  -- (`/f3d-bs bytes [on|off]`: where the belt traffic goes, per client, since `on`: belt_sim_write.lua's BY. `on` starts
  -- (again) from nothing, `off` stops counting, no word prints.)
  local bword = tostring(param or ""):match("^%s*bytes%s*(%a*)%s*$")
  if bword then
    return M.bytes_command(bword, bs)
  end
  -- (`/f3d-bs bands`: full-view's bands, belt_sim_watch.lua fs_report.)
  if tostring(param or ""):match("^%s*bands%s*$") then
    M.read_options()
    local period = rate.period(M.rate_job(), settings.global["f3d-detail-interval"].value, nil, M.rate_cap())
    return bs.fs_report(period)
  end
  -- (`/f3d-bs groups`: lane groups (grp, belt_sim_group.lua) for this client: groups, lanes grouped, lanes loaded.)
  if tostring(param or ""):match("^%s*groups%s*$") then
    local b = storage.f3d and storage.f3d.bs
    local ng, nl = bs.group.counts(b)
    local loaded = 0
    for _ in pairs(b and b.lanes or {}) do
      loaded = loaded + 1
    end
    return { "[Zenith] bs groups " .. game.tick .. ": grp=" .. tostring(b and b.grp ~= nil) .. " groups=" .. ng
      .. " lanes=" .. nl .. " loaded=" .. loaded .. (bs.group_sum and bs.group_sum.report(b) or "")
      .. (bs.group_read_mod and bs.group_read_mod.report(b) or "") }
  end
  -- (`/f3d-bs putlog`: the put log's latencies since the last time (`put_log on`, belt_sim_putlog.lua), as JSON, then
  -- emptied.)
  if tostring(param or ""):match("^%s*putlog%s*$") then
    return { helpers.table_to_json(bs.putlog.report_and_clear()) }
  end
  -- (`/f3d-bs sched` alone: the drills' schedule for this client, belt_sim_sched.lua: sources, hits, misses, checks.)
  if tostring(param or ""):match("^%s*sched%s*$") then
    M.read_options()
    return { bs.sched.report(storage.f3d and storage.f3d.bs), bs.sched.report_mach(storage.f3d and storage.f3d.bs),
      bs.sched.report_loader(storage.f3d and storage.f3d.bs) }
  end
  if tostring(param or ""):match("^%s*cert%s*$") then
    M.read_options()
    return { bs.cert.report(storage.f3d and storage.f3d.bs) }
  end
  if tostring(param or ""):match("^%s*anchor%s*$") then
    M.read_options()
    return { bs.anchor.report(storage.f3d and storage.f3d.bs) }
  end
  local name, value = tostring(param or ""):match("^%s*([%w_]+)%s+(%S+)")
  local out = {}
  if name then
    if M.OPTIONS[name] == nil then
      out[#out + 1] = "[Zenith] /f3d-bs: no switch " .. name
    else
      local v
      if value == "default" then
        v = nil
      elseif type(M.OPTIONS[name]) == "string" then
        if M.OPTION_VALUES[name][value] then
          v = value
        else
          local words = {}
          for w in pairs(M.OPTION_VALUES[name]) do
            words[#words + 1] = w
          end
          table.sort(words)
          out[#out + 1] = "[Zenith] /f3d-bs " .. name .. ": " .. table.concat(words, ", ") .. " or default"
          value = nil
        end
      elseif type(M.OPTIONS[name]) == "number" then
        v = tonumber(value) or (value == "off" and 0) or nil
        if v == nil then
          out[#out + 1] = "[Zenith] /f3d-bs " .. name .. ": a number, off or default"
        else
          v = math.max(0, math.min(name == "bound" and 10 or M.OPTION_MAX[name] or 100000, floor(v * 1000 + 0.5) / 1000))
        end
      elseif value == "on" or value == "1" or value == "true" then
        v = true
      elseif value == "off" or value == "0" or value == "false" then
        v = false
      else
        out[#out + 1] = "[Zenith] /f3d-bs " .. name .. ": on, off or default"
        value = nil
      end
      if value and (v ~= nil or value == "default") then
        storage.f3d_bs = storage.f3d_bs or {}
        storage.f3d_bs[name] = v
        opt_dirty = true
        if not in_launch then
          launch.forget("f3d_bs_launch", name)
        end
      end
    end
  end
  M.read_options()
  local parts = {}
  local raw_bs = storage.f3d_bs or EMPTY_T
  for _, k in ipairs(M.OPTION_ORDER) do
    local v = O[k]
    parts[#parts + 1] = k .. " " .. (v == true and "on" or v == false and "off" or tostring(v))
      .. (raw_bs[k] == nil and "" or " (set)")
  end
  out[#out + 1] = "[Zenith] belt simulation switches: " .. table.concat(parts, ", ")
  local rev = loaded.get("recipe_events")
  if O.craft_events_034 == true and rev and rev.enabled and not rev.enabled() then
    out[#out + 1] = "[Zenith] note: craft_events_034 is on, but startup setting f3d-craft-events is off"
  end
  return out
end

-- The client's belt item distance (`bfar` n), else the map setting: every belt within it is
-- simulated, whatever the client's Belt updates (`bfar` m) or its entity distance (the focus radius).
-- Under full-view simulation (M.fs_on) this is the draw window, the simulated square being larger.
function M.draw_radius()
  local s = storage.f3d
  if s.near_r then
    return mp.item_r(s.near_r)
  end
  if not O.full_area then
    return math.min(settings.global["f3d-detail-radius"].value, s.focus.r)
  end
  return settings.global["f3d-detail-radius"].value
end

-- Full-view belt simulation (`--belt-fullsim`, docs/BELT-SIM-PLAN.md's belt-fullsim plan): the client's
-- simulated radius (storage.f3d.fs_r, from `bfar` fs), or nil when off. Off: everything as before.
M.FS_MAX_R = 640
function M.fs_on()
  local r = storage.f3d and storage.f3d.fs_r
  return type(r) == "number" and r > 0 or false
end

-- (fs_bands) The check schedule by distance is in force: full-view on and `/f3d-bs fs_bands` on.
function M.fs_bands_on()
  return O.fs_bands and M.fs_on() or false
end

-- The belts loaded and simulated: every belt within the draw window, and under full-view every belt within
-- the simulated radius (never less than the draw window, at most FS_MAX_R).
function M.wanted_radius()
  local d = M.draw_radius()
  if M.fs_on() then
    return math.min(M.FS_MAX_R, math.max(d, floor(storage.f3d.fs_r)))
  end
  return d
end

-- area trace: the belts loaded are those traced from the near square (see M.OPTIONS).
function M.trace_on()
  return O.area == "trace"
end

-- The near square's half side now: trace_near, cut by the bound (bs.cut) while the work runs over.
function M.near_now()
  local n = floor(tonumber(O.trace_near) or 48)
  local b = storage.f3d.bs
  if b and b.cut and b.cut < n then
    return b.cut
  end
  return math.max(1, n)
end

-- What the trace depends on besides the near square (a scan is made again when it changes).
function M.trace_key()
  return floor(tonumber(O.trace_hops) or 0) * 100000 + floor(tonumber(O.trace_down) or 0)
end

function M.cap(max_items)
  -- (Full-view: fs_cap items + lanes over the whole simulated square, 0 none; the edge never inside the draw
  -- window, belt_sim_scan.lua.)
  if M.fs_on() then
    return M.fs_cap_share()
  end
  if O.full_area then
    return math.huge
  end
  local c = mp.item_cap(storage.f3d.bi_cap or max_items)
  if c < 0 then
    return math.huge
  end
  return c
end

-- On-screen belt/splitter half-radius when `splitter_fix` is active: follows the client's
-- viewport `focus.vr` (clamped 16..max_r) so the governor focuses live splitter updates inside the screen.
function M.screen_ring()
  local r = mp.belt_level()
  local def_r = r >= 3 and 32 or (r == 2 and 40 or 64)
  local max_r = r >= 3 and 48 or (r == 2 and 64 or 80)
  local vr = storage.f3d and storage.f3d.focus and storage.f3d.focus.vr
  return vr and math.max(16, math.min(vr, max_r)) or def_r
end

-- How far from the focus a splitter is told of (its rows, hints and held inputs): splitter_near, but with splitter_screen
-- no further than the client's view. Those past it are checked too seldom for that: told late, an input stands or runs on
-- in the client and a gap opens after the splitter; not told at all, the client's own rules keep it full. A splitter_near
-- set by hand counts as it is.
function M.splitter_near()
  local near = tonumber(O.splitter_near) or 56
  if O.splitter_screen and not (storage.f3d_bs and storage.f3d_bs.splitter_near ~= nil) then
    return math.min(near, M.screen_ring())
  end
  return near
end

-- Effective far_tier settings (enabled, far_ring, far_units): honors an explicit
-- `/f3d-bs far_tier` choice; otherwise auto-engages under `bs_budget_yield` when `rate >= 1`
-- (and at `rate == 0` when `splitter_fix` has a viewport `focus.vr` smaller than `wanted_radius`).
function M.effective_far_tier()
  local bs_set = storage.f3d_bs
  if bs_set and bs_set.far_tier ~= nil then
    return O.far_tier, tonumber(O.far_ring) or 96, tonumber(O.far_units) or 1200
  end
  if perf.on("bs_budget_yield") then
    local r = mp.belt_level()
    local fix = perf.on("splitter_fix")
    if perf.on("call_pace") then
      r = M.pace_level()
      if fix then
        local sr = M.screen_ring()
        if r >= 2 and M.view_level(r) < r then
          -- (view_pace: every belt on screen stays in the near tier, the rest is cut as the level says.)
          return true, sr, r >= 3 and 120 or 280
        end
        if r >= 3 then
          return true, math.min(sr, 28), 120
        elseif r == 2 then
          return true, math.min(sr, 36), 280
        elseif r >= 1 then
          return true, math.max(sr, 56), 500
        end
      else
        if r >= 3 then
          return true, 28, 120
        elseif r == 2 then
          return true, 36, 280
        elseif r >= 1 then
          return true, 56, 500
        end
      end
    elseif fix then
      local sr = M.screen_ring()
      if r >= 3 then
        return true, sr, 250
      elseif r == 2 then
        return true, sr, 450
      elseif r >= 1 then
        return true, math.max(sr, 64), 700
      end
    else
      if r >= 3 then
        return true, 36, 250
      elseif r == 2 then
        return true, 48, 500
      elseif r >= 1 then
        return true, 64, 800
      end
    end
  end
  return O.far_tier, tonumber(O.far_ring) or 96, tonumber(O.far_units) or 1200
end

-- Full-view bands (fs_bands; the plan's section 1): band 0 is every belt within `near` tiles of the focus
-- (fs_near, raised to the client's view `focus.vr` + 8, at most 96), checked every update as before; band k >= 1
-- the next fs_band tiles each, checked every growth^k updates; from band 2 that is multiplied by the squeeze (the
-- bound's, bs.fsq, times 2 a rate level), and every band's period is at most fs_max ticks. Returns near, width.
function M.fs_geometry()
  local near = math.max(1, floor(tonumber(O.fs_near) or 64))
  local vr = storage.f3d and storage.f3d.focus and tonumber(storage.f3d.focus.vr)
  if vr then
    near = math.max(near, math.min(96, floor(vr) + 8))
  end
  local width = math.max(8, floor(tonumber(O.fs_band) or 48))
  return near, width
end

-- A distance's band (0 within near).
function M.fs_band_of(d, near, width)
  if d < near then
    return 0
  end
  return 1 + floor((d - near) / width)
end

-- The squeeze on bands 2 and up: the bound's (bs.fsq: 1, 2, 4, 8) times 2 for each rate level 1-3, at most
-- fs_squeeze_max.
function M.fs_squeeze()
  local b = storage.f3d.bs
  local q = b and b.fsq or 1
  local lv = math.min(3, storage.f3d.rate or 0)
  local most = math.max(1, floor(tonumber(O.fs_squeeze_max) or 8))
  return floor(math.min(most, q * 2 ^ lv))
end

-- Band k's period in updates (1 for band 0), at most fs_max ticks at `period` ticks an update.
function M.fs_mult(k, period, squeeze)
  if k <= 0 then
    return 1
  end
  local g = math.max(1.5, math.min(4, tonumber(O.fs_growth) or 2))
  local m = floor(g ^ k + 0.5)
  if k >= 2 then
    m = m * floor(squeeze or 1)
  end
  local most = math.max(1, floor((tonumber(O.fs_max) or 3600) / math.max(1, period or 6)))
  return math.max(1, math.min(m, most))
end

-- The band from which far checks go without their extras (fs_tails_band: no tails, packed-run reads, settle
-- reads, crossing hints, input holds).
function M.fs_tails_band()
  return math.max(1, floor(tonumber(O.fs_tails_band) or 2))
end

-- (Full-view, W6) This client's part of fs_cap, a total shared between the connected full-view clients: what the
-- others don't hold (their items + lanes at their last scan, bs.fsu), and never less than an even share. One client
-- alone has it all. From storage only: the first client's state and storage.f3d_extra's.
function M.fs_cap_share()
  local total = floor(tonumber(O.fs_cap) or 0)
  if total <= 0 then
    return math.huge
  end
  local me = storage.f3d
  local session = loaded.get("session")
  local first = session and session.first_state and session.first_state() or me
  local n, others = 0, 0
  local function count(st)
    if type(st) == "table" and st.client and type(st.fs_r) == "number" and st.fs_r > 0 then
      n = n + 1
      if st ~= me then
        others = others + (st.bs and tonumber(st.bs.fsu) or 0)
      end
    end
  end
  count(first)
  for _, st in pairs(storage.f3d_extra or {}) do
    if st ~= first then
      count(st)
    end
  end
  if n <= 1 then
    return total
  end
  -- (In steps of a 32nd: a change of the cap scans again, and the others' loads change their holding all the time.)
  local step = math.max(1, floor(total / 32))
  return math.max(step, floor(math.max(total / n, total - others) / step) * step)
end

function M.bound_units(bound_override)
  if bound_override then
    return bound_override
  end
  local share = tonumber(O.bound) or BOUND_SHARE
  if share <= 0 then
    return math.huge
  end
  if perf.on("bs_budget_yield") then
    -- (view_pace: at levels 2 and 3 the bound of a shrunk budget cut the square from 320 tiles to 30, and the belts outside
    -- it went from the drawing: what the last lines here say of levels 0 and 1 holds for them too.)
    local r = M.view_level(mp.belt_level())
    if perf.on("call_pace") then
      if r >= 3 then
        local floor_u = math.max(240, floor(budget.FLOOR_PACE * share * UNITS_PER_BUDGET_UNIT))
        return math.max(floor_u, floor(budget.limit() * share * UNITS_PER_BUDGET_UNIT * 0.75))
      elseif r == 2 then
        local floor_u = math.max(400, floor(budget.FLOOR * share * UNITS_PER_BUDGET_UNIT))
        return math.max(floor_u, floor(budget.limit() * share * UNITS_PER_BUDGET_UNIT))
      end
    elseif r >= 3 then
      local floor_u = math.max(400, floor(budget.FLOOR * share * UNITS_PER_BUDGET_UNIT))
      return math.max(floor_u, floor(budget.limit() * share * UNITS_PER_BUDGET_UNIT))
    end
  end
  -- (A share of the budget, but never of less than its default: Hold 60 UPS shrinks the budget while
  -- the game runs slow, which cut the square to 16 tiles on Zenith Test at 57-59 UPS; the update rate
  -- levels it takes lower the belts' work a tick first.)
  return math.max(1000, floor(math.max(budget.limit(), budget.DEFAULT) * share * UNITS_PER_BUDGET_UNIT))
end

function M.radius()
  local r = M.wanted_radius()
  local b = storage.f3d.bs
  -- (area trace: the bound cuts the near square, not the scan's; near_now.)
  if b and b.cut and b.cut < r and not M.trace_on() then
    return b.cut
  end
  return r
end

-- On an update's tick: the update's work a tick against the bound; the square cut or grown.
function M.bound(b, units, period, loading, bs)
  local cost = units / math.max(1, period)
  b.cost = b.cost and b.cost + (cost - b.cost) * 0.5 or cost
  if loading then
    b.over, b.under = 0, 0
    return
  end
  local cap = M.bound_units(bs.bound)
  b.over = b.cost > cap and (b.over or 0) + 1 or 0
  b.under = b.cost < cap * BOUND_ROOM and (b.under or 0) + 1 or 0
  -- (area trace: the near square is what is cut and grown; the belts traced from it follow.)
  local want = M.trace_on() and math.max(1, floor(tonumber(O.trace_near) or 48)) or M.wanted_radius()
  local bmin = bs.bound_min
  local bl = mp.belt_level()
  if perf.on("bs_budget_yield") and (bl >= 3 or M.view_level(bl) < bl) then
    bmin = math.max(bmin, perf.on("splitter_fix") and M.screen_ring() or 32)
  end
  local cur = math.min(b.cut or want, want)
  -- (fs_bands: the far bands' squeeze first, the square cut only at its most and never inside the draw window;
  -- grown back the other way, the square first.)
  if M.fs_bands_on() then
    bmin = math.max(bmin, M.draw_radius())
    local most = math.max(1, floor(tonumber(O.fs_squeeze_max) or 8))
    local q = b.fsq or 1
    if b.over >= BOUND_OVER and q < most then
      b.fsq = math.min(most, q * 2)
      b.over, b.under = 0, 0
      bs.counts.fs_squeezes = (bs.counts.fs_squeezes or 0) + 1
      return
    elseif b.under >= BOUND_UNDER and not b.cut and q > 1 then
      b.fsq = q > 2 and floor(q / 2) or nil
      b.over, b.under = 0, 0
      return
    end
  elseif b.fsq then
    b.fsq = nil
  end
  if b.over >= BOUND_OVER and cur > bmin then
    b.cut = math.max(bmin, floor(cur * BOUND_CUT))
    b.over, b.under = 0, 0
    bs.counts.cuts = (bs.counts.cuts or 0) + 1
  elseif b.under >= BOUND_UNDER and b.cut then
    local grown = cur + math.max(8, floor(cur * (1 - BOUND_CUT)))
    b.cut = grown < want and grown or nil
    b.over, b.under = 0, 0
  end
end

-- The rate.lua job the updates' ticks follow (M.OPTIONS own_rate): their own, `bs`, or the glided
-- belt items', `bi`, as before.
function M.rate_job()
  return O.own_rate and "bs" or "bi"
end

-- The longest period the updates are stretched to (period_max), for their own job only.
function M.rate_cap()
  if O.own_rate then
    if perf.on("bs_budget_yield") and (not storage.f3d_bs or storage.f3d_bs.period_max == nil) then
      local r = M.view_level(mp.belt_level())
      if perf.on("call_pace") then
        if r >= 3 then
          return (budget.limit() <= 90 or (storage.f3d and storage.f3d.gov_belts == 3)) and 24 or 18
        elseif r == 2 then
          return 12
        end
        return floor(tonumber(O.period_max) or 0)
      end
      if r >= 3 and (budget.limit() <= 60 or (storage.f3d and storage.f3d.gov_belts == 3)) then
        return 12
      end
    end
    return floor(tonumber(O.period_max) or 0)
  end
  return nil
end

-- Centralized call_pace helpers so belt_sim_*.lua modules stay well under Lua 5.2's local-variable cap.
function M.pace_level()
  local r = mp.belt_level()
  if not perf.on("call_pace") or not perf.on("bs_budget_yield") then
    return r
  end
  local bp = budget.pressure()
  return bp > r and bp or r
end

-- (belts_after) The rate levels that pass before the belts feel one: at levels 1 and 2 only other things give way.
local BELTS_AFTER = 2

-- The level the edge's and the queues' caps go by: the pace level, or with belts_after the belts' own on screen
-- (these caps cut lanes, machines and hands the view shows too).
function M.queue_level()
  local r = M.pace_level()
  if perf.on("call_pace") and perf.on("belts_after") then
    return M.view_level(r)
  end
  return r
end

-- (view_pace) The level the belts on screen go by at level r: never past view_pace (1; 3: as before). call_pace's deeper
-- levels made their updates 12 to 24 ticks apart and cut the splitters' reads to 30 and 15 %, which opened gaps of up to
-- 16 tiles in the drawing. Belts lose last (the owner's rule): what is off screen is still cut by the level itself. The
-- governor's own belt level (gov_belts, several players) counts in full: it is its last step, everything else went first.
function M.view_level(r)
  local most = perf.on("call_pace") and tonumber(O.view_pace) or 3
  -- (belts_after, perf.lua: the belts on screen feel level r - BELTS_AFTER, so none until level 3.)
  if perf.on("call_pace") and perf.on("belts_after") then
    local late = math.max(0, math.min(most, r - BELTS_AFTER))
    return math.max(late, math.min(r, storage.f3d and storage.f3d.gov_belts or 0))
  end
  if r <= most then
    return r
  end
  return math.max(most, math.min(r, storage.f3d and storage.f3d.gov_belts or 0))
end

function M.extra_scale()
  if not perf.on("call_pace") then
    return 1
  end
  local r = M.view_level(M.pace_level())
  if r >= 3 then
    return 0.15
  elseif r == 2 then
    return 0.30
  elseif r == 1 then
    return 0.60
  end
  return 1
end

-- (edge_keep) How many lanes leading out are still reported at levels 2 and 3 (0: none, as before). Without the reports the
-- client goes by its reads, and takes a full line that creeps (another front item at every read) for one that runs: it
-- ran off at the edge, and the hole opened behind the first splitter whose input waits for news, in the middle of the view.
function M.edge_kept()
  return math.max(0, floor(tonumber(O.edge_keep) or 0))
end

-- (edge_keep_ids) Whether a lane kept by edge_keep is still checked by its end items, and its wall sent, although its runs are:
-- at levels 2 and 3. The runs go by the front's place, so an item an inserter takes or a side-load puts there counts as the
-- belt moving, and at these levels the read that would put it right is seconds away.
function M.edge_ids()
  return O.edge_keep_ids and M.edge_kept() > 0 and perf.on("call_pace") and M.pace_level() >= 2
end

-- (With edge_keep the edge goes by the level the belts on screen go by: they are what runs off with it.)
function M.edge_shed()
  if not perf.on("call_pace") then
    return false
  end
  local r = M.pace_level()
  if M.edge_kept() > 0 then
    r = M.view_level(r)
  end
  return r >= 2
end

function M.edge_cap(raw_cap)
  local cap = floor(tonumber(raw_cap) or 0)
  local r = perf.on("call_pace") and M.queue_level() or 0
  if r >= 1 then
    cap = cap > 0 and math.min(cap, 128) or 128
    if r >= 2 and M.edge_kept() > 0 then
      cap = math.min(cap, M.edge_kept())
    end
  end
  return cap
end

function M.anchor_cap(raw_cap)
  local cap = math.max(1, floor(tonumber(raw_cap) or 256))
  if not perf.on("call_pace") then
    return cap
  end
  local r = M.queue_level()
  if r >= 3 then
    return math.min(cap, budget.limit() <= 60 and 16 or 24)
  elseif r == 2 then
    return math.min(cap, budget.limit() <= 90 and 32 or 64)
  elseif r == 1 then
    return math.min(cap, 128)
  end
  return cap
end

function M.pnet_poll_mult()
  return perf.on("call_pace") and (1 + M.pace_level()) or 1
end

function M.actq_cap()
  if not perf.on("call_pace") then
    return nil
  end
  local r = M.queue_level()
  if r >= 3 then
    return 24
  elseif r == 2 then
    return 64
  elseif r == 1 then
    return 128
  end
  return nil
end

function M.sched_cap(raw_cap)
  local cap = math.max(1, floor(tonumber(raw_cap) or 256))
  if not perf.on("call_pace") then
    return cap
  end
  local r = M.queue_level()
  if r >= 3 then
    return math.min(cap, 24)
  elseif r == 2 then
    return math.min(cap, 64)
  elseif r == 1 then
    return math.min(cap, 128)
  end
  return cap
end

function M.sched_solo_shed()
  return perf.on("call_pace") and mp.count() <= 1 and mp.belt_level() >= 3 and budget.limit() <= 40
end

-- (view_pace holds for the belts about to come into view too, the only ones this is asked for (b.thin: less than walk_near
-- tiles loaded). At level 3's 80 units a tick a running character's view overtook the loading: with a work budget of 42 units
-- 27 % of the lanes came into view untold at a belt distance of 64 tiles, 68 % at 48.)
function M.walk_load_cap(raw_walk)
  local walk = floor(tonumber(raw_walk) or 0)
  if walk <= 0 or not perf.on("call_pace") then
    return walk, nil
  end
  local r = M.view_level(M.pace_level())
  if r >= 3 then
    return math.min(walk, 150), 80
  elseif r == 2 then
    return math.min(walk, 280), 140
  elseif r == 1 then
    return math.min(walk, 500), 250
  end
  return walk, nil
end

function M.scan_cap(raw_limit)
  if not perf.on("call_pace") then
    return raw_limit
  end
  local r = M.view_level(M.pace_level())
  if r >= 2 then
    return math.min(raw_limit, 128)
  elseif r == 1 then
    return math.min(raw_limit, 256)
  end
  return raw_limit
end

function M.walk_finds_cap(raw_finds)
  if perf.on("call_pace") and M.view_level(M.pace_level()) >= 2 then
    return 1
  end
  return raw_finds
end

return M
