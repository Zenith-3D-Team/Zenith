-- What the bridge costs per tick, module by module: `/f3d-profile` turns timing on, and
-- `/f3d-status` then shows each module's average over the last 10 seconds.
--
-- Measuring only: the timers live here, not in `storage`, and nothing they read changes the
-- game, so peers that differ (one profiling, one not) still stay in sync.

local perf = require("scripts.perf")

local M = {}
M.active = false

local WINDOW = 600 -- ticks averaged in a report
local MAX_TRACE = 36000
local POOL_MAX = 128

local TRANSPORT_SUBS = {
  ["transport.flush"] = true,
  ["transport.flush_priority"] = true,
  ["transport.end_tick"] = true,
}

local enabled = false
local order = {}   -- module names in the order they first ran
local timers = {}  -- name -> LuaProfiler for one call (or true for section entries)
local totals = {}  -- name -> LuaProfiler summed over the current window
local last = nil   -- name -> LuaProfiler, average per tick over the last full window
local ticks = 0
local accum_timers = {}
local accum_order = {}
local accum_dirty = {}
local accum_depth = {}
local accum_kb0 = {}
local accum_is_mod = {}

-- Trace mode (`/f3d-profile trace N`): for N ticks, every module's and packet's time is written to
-- the log, one line each ("f3dtrace <tick> name Duration: x ms"), so single slow ticks can be found
-- (a profiler can't be read as a number, only printed). tools/request_spikes.py and
-- tools/bench/compare_builds.py read the lines back.
local trace_left = 0
local trace_tick = {}  -- this tick's {name, profiler, is_section?} in order
local trace_only = nil

-- (trace_late, `/f3d-perf trace_late`, on; control.lua sets M.late each tick: the trace's own lines written inside a
-- timed module (f3dsend, f3ddg, f3dunits) kept and logged in end_tick, after the times, so the modules' times leave
-- the trace's own writing out. Off: logged where they are made, as before.)
M.late = false
local notes = {}

-- Preallocated profiler & row pools (used only when prof034_on() is true).
local pool, pool_n = {}, 0
local row_pool, row_pool_n = {}, 0
local reset_hooks, tick_end_hooks = {}, {}
local epoch = 0
local run_depth = 0
local alloc_depth, alloc_child_kb = 0, {}

local window_t0 = nil
local last_t0, last_t1, last_ticks = nil, nil, 0
local last_order = nil
local last_synth_transport = false

local function fresh_c1()
  return {
    alloc = {}, last_alloc = nil,
    cb = {}, cb_order = {}, last_cb = nil,
    cnt = {}, cnt_order = {}, last_cnt = nil,
    maxv = {}, max_order = {}, last_max = nil,
    bs_cnt = {}, bs_cnt_order = {}, last_bs_cnt = nil,
    bs_max = {}, bs_max_order = {}, last_bs_max = nil,
  }
end

local c1 = fresh_c1()

local function add_hook(list, fn)
  if type(fn) ~= "function" then return end
  for i = 1, #list do
    if list[i] == fn then return end
  end
  list[#list + 1] = fn
end

-- True when profiling/tracing is active AND both opt_034_master and prof_034 switches are on.
function M.prof034_on()
  local F = perf.F
  return M.active == true and F ~= nil and F.opt_034_master == true and F.prof_034 == true
end

function M.window_epoch() return epoch end
function M.on_reset(fn) add_hook(reset_hooks, fn) end
function M.on_tick_end(fn) add_hook(tick_end_hooks, fn) end

local function acquire_profiler(stopped)
  if pool_n > 0 then
    local t = pool[pool_n]
    pool[pool_n] = nil
    pool_n = pool_n - 1
    t.reset()
    if stopped then t.stop() end
    return t
  end
  return helpers.create_profiler(stopped)
end

local function release_profiler(t)
  if t and pool_n < POOL_MAX then
    t.stop()
    pool_n = pool_n + 1
    pool[pool_n] = t
  end
end

local function alloc_push(measure)
  alloc_depth = alloc_depth + 1
  alloc_child_kb[alloc_depth] = 0
  if not measure then return false end
  return collectgarbage("count")
end

local function alloc_pop(name, kb0)
  local d = alloc_depth
  if d <= 0 then return end
  alloc_depth = d - 1
  if not kb0 then return end
  local kb1 = collectgarbage("count")
  local gross = kb1 - kb0
  if gross <= 0 then return end
  local excl = gross - (alloc_child_kb[d] or 0)
  if excl > 0 then
    c1.alloc[name] = (c1.alloc[name] or 0) + excl
  end
  if d > 1 then
    alloc_child_kb[d - 1] = (alloc_child_kb[d - 1] or 0) + gross
  end
end

local function push_trace_row(name, t, is_section, is_nested)
  local row
  if row_pool_n > 0 then
    row = row_pool[row_pool_n]
    row_pool[row_pool_n] = nil
    row_pool_n = row_pool_n - 1
    row[1], row[2], row[3], row[4] = name, t, is_section, is_nested
  else
    row = { name, t, is_section, is_nested }
  end
  trace_tick[#trace_tick + 1] = row
end

local function release_map_profilers(m, seen)
  if not m then return end
  for _, v in pairs(m) do
    if v and v ~= true and not seen[v] then
      seen[v] = true
      release_profiler(v)
    end
  end
end

local function reset_window(clear_pools)
  if not clear_pools and M.prof034_on() then
    local seen = {}
    release_map_profilers(totals, seen)
    release_map_profilers(timers, seen)
    release_map_profilers(accum_timers, seen)
    release_map_profilers(last, seen)
  end
  order, timers, totals, last, ticks = {}, {}, {}, nil, 0
  accum_timers, accum_order, accum_dirty = {}, {}, {}
  accum_depth, accum_kb0, accum_is_mod = {}, {}, {}
  run_depth, alloc_depth = 0, 0
  window_t0 = game and game.tick or 0
  last_t0, last_t1, last_ticks = nil, nil, 0
  last_order, last_synth_transport = nil, false
  c1 = fresh_c1()
  if clear_pools then
    pool, pool_n, row_pool, row_pool_n = {}, 0, {}, 0
  end
  epoch = epoch + 1
  for i = 1, #reset_hooks do
    reset_hooks[i]()
  end
end

local function ensure_bucket(name)
  local total = totals[name]
  if not total then
    total = M.prof034_on() and acquire_profiler(true) or helpers.create_profiler(true)
    totals[name] = total
    if not timers[name] then
      timers[name] = true
      order[#order + 1] = name
    end
  end
  return total
end

local function record_alloc(name, kb0, kb1)
  local dk = kb1 - kb0
  if dk > 0 then
    c1.alloc[name] = (c1.alloc[name] or 0) + dk
  end
end

local function add_count(map, ord, key, delta)
  if map[key] == nil then
    ord[#ord + 1] = key
    map[key] = delta
  else
    map[key] = map[key] + delta
  end
end

local function set_max(map, ord, key, val)
  local cur = map[key]
  if cur == nil then
    ord[#ord + 1] = key
    map[key] = val
  elseif val > cur then
    map[key] = val
  end
end

local function resolve_bucket(name, prof034)
  if not prof034 and TRANSPORT_SUBS[name] then
    return "transport"
  end
  return name
end

local function is_traced(name)
  if trace_left <= 0 then return false end
  if not trace_only then return true end
  return trace_only[name] == true or (TRANSPORT_SUBS[name] == true and trace_only.transport == true)
end

function M.trace(n, only)
  trace_left = math.max(0, math.min(MAX_TRACE, math.floor(tonumber(n) or 0)))
  M.active = enabled or trace_left > 0
  trace_tick = {}
  trace_only = nil
  if type(only) == "string" and only ~= "" then
    trace_only = {}
    for name in only:gmatch("[^,%s]+") do
      trace_only[name] = true
    end
  end
  if M.active and window_t0 == nil then
    window_t0 = game and game.tick or 0
  elseif not M.active then
    pool, pool_n, row_pool, row_pool_n = {}, 0, {}, 0
  end
  return trace_left
end

function M.tracing() return trace_left > 0 end

-- A trace line: logged now, or with M.late at the tick's end.
function M.note(line)
  if M.late then
    notes[#notes + 1] = line
  else
    log(line)
  end
end

function M.toggle()
  enabled = not enabled
  M.active = enabled or trace_left > 0
  reset_window(not M.active)
  return enabled
end

-- Clear the tumbling 600-tick window and C1 accumulators while keeping enabled/trace state.
function M.reset()
  reset_window(false)
end

local function accum_begin(name, is_mod, prof034)
  if enabled and prof034 then
    ensure_bucket(name)
    local d = accum_depth[name] or 0
    if d > 0 then
      accum_depth[name] = d + 1
      return accum_timers[name]
    end
    accum_depth[name] = 1
  end
  local t = accum_timers[name]
  if not t then
    t = prof034 and acquire_profiler(true) or helpers.create_profiler(true)
    accum_timers[name] = t
    accum_order[#accum_order + 1] = name
  end
  if is_mod then accum_is_mod[name] = true end
  if accum_dirty[name] then
    t.restart()
  else
    accum_dirty[name] = true
    t.reset()
  end
  if enabled and prof034 and is_mod then
    accum_kb0[name] = alloc_push(true)
  end
  return t
end

local function accum_end(name, t, prof034)
  if not t then return end
  if prof034 and enabled then
    local d = accum_depth[name]
    if d and d > 1 then
      accum_depth[name] = d - 1
      return
    end
    accum_depth[name] = 0
    t.stop()
    local kb0 = accum_kb0[name]
    accum_kb0[name] = false
    if kb0 then
      alloc_pop(name, kb0)
    end
    return
  end
  t.stop()
end

-- Runs fn (one module's tick) once and, while profiling or tracing, times it for both.
function M.run(name, fn, ...)
  if not M.active then return fn(...) end
  local prof034 = M.prof034_on()
  local bname = resolve_bucket(name, prof034)
  local tracing = is_traced(bname)
  if not enabled and not tracing then return fn(...) end
  local is_nested = run_depth > 0
  if prof034 and not tracing then
    run_depth = run_depth + 1
    local t = accum_begin(bname, true, true)
    local r1, r2, r3 = fn(...)
    accum_end(bname, t, true)
    run_depth = run_depth - 1
    return r1, r2, r3
  end
  local t
  if enabled then
    t = timers[bname]
    if not t or t == true then
      ensure_bucket(bname)
      t = prof034 and acquire_profiler(true) or helpers.create_profiler(true)
      timers[bname] = t
    end
    -- reset, not restart: restart carries on from the last call's time, so every call would add
    -- all the ones before it.
    t.reset()
  else
    t = prof034 and acquire_profiler(false) or helpers.create_profiler()
  end
  run_depth = run_depth + 1
  local kb0 = (prof034 and enabled) and alloc_push(true) or false
  local r1, r2, r3 = fn(...)
  t.stop()
  if prof034 and enabled then
    alloc_pop(bname, kb0)
  end
  run_depth = run_depth - 1
  if enabled then
    if totals[bname] then totals[bname].add(t) end
  end
  if tracing then
    if prof034 then
      local copy = enabled and acquire_profiler(true) or t
      if enabled then copy.add(t) end
      push_trace_row(bname, copy, false, is_nested)
    else
      local copy = helpers.create_profiler(true)
      copy.add(t)
      trace_tick[#trace_tick + 1] = { bname, copy, false, is_nested }
    end
  end
  return r1, r2, r3
end

-- A section inside a module (belt_sim.lua's scan, loads, checks...), timed like a module of its own
-- while profiling or tracing: `local t = profile.start()` ... `profile.stop("name", t)`.
function M.start()
  if not M.active then return nil end
  if not enabled and (trace_left <= 0 or (trace_only and not trace_only.sections)) then
    return nil
  end
  if not M.prof034_on() then return helpers.create_profiler() end
  local t = acquire_profiler(true)
  t.reset()
  return t
end

function M.stop(name, t)
  if not t then return end
  local prof034 = M.prof034_on()
  t.stop()
  local bname = resolve_bucket(name, prof034)
  if enabled then
    ensure_bucket(bname).add(t)
  end
  if trace_left > 0 and (not trace_only or trace_only.sections) then
    if prof034 then
      push_trace_row(bname, t, true, true)
    else
      trace_tick[#trace_tick + 1] = { bname, t, true, true }
    end
  elseif prof034 then
    release_profiler(t)
  end
end

-- Zero-allocation accumulated sub-section timing (`accum_start` / `accum_stop`) flushed once per tick.
function M.accum_start(name)
  if not M.active then return nil end
  if not enabled and (trace_left <= 0 or (trace_only and not trace_only.sections)) then
    return nil
  end
  local prof034 = M.prof034_on()
  return accum_begin(resolve_bucket(name, prof034), false, prof034)
end

function M.accum_stop(name, t)
  if not t then return end
  local prof034 = M.prof034_on()
  accum_end(resolve_bucket(name, prof034), t, prof034)
end

-- Record external game-event / recipe callback count (and optional timed body outside `bridge` timer).
function M.note_callback(name, count_or_1, fn, ...)
  if not M.prof034_on() then
    if type(count_or_1) == "function" then return count_or_1(fn, ...) end
    if type(fn) == "function" then return fn(...) end
    return
  end
  local cb_name = name or "callback"
  if type(count_or_1) == "function" then
    add_count(c1.cb, c1.cb_order, cb_name, 1)
    return M.run("cb." .. tostring(cb_name), count_or_1, fn, ...)
  end
  add_count(c1.cb, c1.cb_order, cb_name, type(count_or_1) == "number" and count_or_1 or 1)
  if type(fn) == "function" then
    return M.run("cb." .. tostring(cb_name), fn, ...)
  end
end

function M.run_callback(name, fn, ...)
  if not M.prof034_on() then return fn(...) end
  local cb_name = name or "callback"
  add_count(c1.cb, c1.cb_order, cb_name, 1)
  return M.run("cb." .. tostring(cb_name), fn, ...)
end

-- Zero-alloc opt-in diagnostic counters & maxima (no-op unless prof034_on()).
function M.note_count(key, delta)
  if key == nil or not M.prof034_on() then return end
  local d = delta == nil and 1 or delta
  if type(d) == "number" then add_count(c1.cnt, c1.cnt_order, key, d) end
end

function M.note_max(key, val)
  if key == nil or type(val) ~= "number" or not M.prof034_on() then return end
  set_max(c1.maxv, c1.max_order, key, val)
end

-- Backing store for belt_sim_viewer.sync_c1 so direct note_count/note_max callers never double-count.
function M.note_bs_count(key, delta)
  if key == nil or type(delta) ~= "number" or not M.prof034_on() then return end
  add_count(c1.bs_cnt, c1.bs_cnt_order, key, delta)
end

function M.note_bs_max(key, val)
  if key == nil or type(val) ~= "number" or not M.prof034_on() then return end
  set_max(c1.bs_max, c1.bs_max_order, key, val)
end

local function flush_accum(prof034)
  for i = 1, #accum_order do
    local name = accum_order[i]
    accum_depth[name], accum_kb0[name] = 0, false
    if accum_dirty[name] then
      accum_dirty[name] = false
      local t = accum_timers[name]
      if enabled then ensure_bucket(name).add(t) end
      if trace_left > 0 and not accum_is_mod[name] and (not trace_only or trace_only.sections) then
        local copy = prof034 and acquire_profiler(true) or helpers.create_profiler(true)
        copy.add(t)
        if prof034 then
          push_trace_row(name, copy, true, true)
        else
          trace_tick[#trace_tick + 1] = { name, copy, true, true }
        end
      end
    end
  end
  alloc_depth = 0
end

local function flush_trace(prof034)
  trace_left = trace_left - 1
  M.active = enabled or trace_left > 0
  local total = prof034 and acquire_profiler(true) or helpers.create_profiler(true)
  local cur_tick = game and game.tick or 0
  local has_bridge_children = false
  for i = 1, #trace_tick do
    local row = trace_tick[i]
    if not row[3] and row[4] then
      has_bridge_children = true
      break
    end
  end
  for i = 1, #trace_tick do
    local row = trace_tick[i]
    if not row[3] then
      local rname = row[1]
      if string.sub(rname, 1, 3) ~= "cb." and (not has_bridge_children or rname ~= "bridge") then
        total.add(row[2])  -- (exclude sections, nested bridge wrapper when children traced, and inter-tick cb.*)
      end
    end
    log({ "", "f3dtrace ", cur_tick, " ", row[1], " ", row[2] })
    if prof034 then
      release_profiler(row[2])
      if row_pool_n < POOL_MAX then
        row[1], row[2], row[3], row[4] = nil, nil, nil, nil
        row_pool_n = row_pool_n + 1
        row_pool[row_pool_n] = row
      end
    end
  end
  log({ "", "f3dtrace ", cur_tick, " TOTAL ", total })
  if prof034 then release_profiler(total) end
  trace_tick = {}
end

local function copy_and_reset_map(src, ord, zero_val)
  local out = {}
  for i = 1, #ord do
    local k = ord[i]
    local v = src[k]
    if v ~= nil then
      out[k] = v
      src[k] = zero_val
    end
  end
  return out
end

local function snapshot_window(prof034)
  local cur_tick = game and game.tick or 0
  if prof034 and last then
    for _, prof in pairs(last) do release_profiler(prof) end
  end
  for _, total in pairs(totals) do total.divide(WINDOW) end
  last, last_t0, last_t1, last_ticks = totals, window_t0 or cur_tick, cur_tick, ticks
  last_order = {}
  for i = 1, #order do last_order[i] = order[i] end
  last_synth_transport = false
  if prof034 and last["transport"] == nil then
    local tf, tfp, te = last["transport.flush"], last["transport.flush_priority"], last["transport.end_tick"]
    if tf or tfp or te then
      local synth = acquire_profiler(true)
      if tf then synth.add(tf) end
      if tfp then synth.add(tfp) end
      if te then synth.add(te) end
      last["transport"], last_synth_transport = synth, true
    end
  end
  if prof034 then
    local la = {}
    for name, sum in pairs(c1.alloc) do
      la[name] = sum / WINDOW
      c1.alloc[name] = 0
    end
    c1.last_alloc = la
    c1.last_cb = copy_and_reset_map(c1.cb, c1.cb_order, 0)
    c1.last_cnt = copy_and_reset_map(c1.cnt, c1.cnt_order, 0)
    c1.last_max = copy_and_reset_map(c1.maxv, c1.max_order, nil)
    c1.last_bs_cnt = copy_and_reset_map(c1.bs_cnt, c1.bs_cnt_order, 0)
    c1.last_bs_max = copy_and_reset_map(c1.bs_max, c1.bs_max_order, nil)
  end
  totals, ticks, window_t0 = {}, 0, cur_tick
  for name in pairs(last) do
    if not (last_synth_transport and name == "transport") then
      totals[name] = prof034 and acquire_profiler(true) or helpers.create_profiler(true)
    end
  end
end

-- Call once per tick, after the modules ran.
function M.end_tick()
  if not M.active and not notes[1] then return end
  local prof034 = M.prof034_on()
  flush_accum(prof034)
  if notes[1] then
    for i = 1, #notes do
      log(notes[i])
      notes[i] = nil
    end
  end
  if trace_left > 0 then flush_trace(prof034) end
  if not enabled then
    if not M.active and pool_n > 0 then pool, pool_n, row_pool, row_pool_n = {}, 0, {}, 0 end
    return
  end
  if prof034 then
    for i = 1, #tick_end_hooks do tick_end_hooks[i]() end
  end
  ticks = ticks + 1
  if ticks < WINDOW then return end
  snapshot_window(prof034)
end

local function format_num(v)
  return v == math.floor(v) and string.format("%d", v) or string.format("%.2f", v)
end

local function append_chunks(lines, prefix, entries, per_line)
  if #entries == 0 then
    lines[#lines + 1] = prefix .. "none"
    return
  end
  local i = 1
  while i <= #entries do
    local stop = math.min(#entries, i + per_line - 1)
    lines[#lines + 1] = prefix .. table.concat(entries, " ", i, stop)
    i = stop + 1
  end
end

local function merge_maps(primary, fallback, skip_zero)
  local merged = {}
  if fallback then
    for k, v in pairs(fallback) do
      if not skip_zero or v ~= 0 then merged[k] = v end
    end
  end
  if primary then
    for k, v in pairs(primary) do
      if not skip_zero or v ~= 0 then merged[k] = v end
    end
  end
  return merged
end

local function format_sorted_kv(map)
  local keys, out = {}, {}
  for k in pairs(map) do keys[#keys + 1] = k end
  table.sort(keys)
  for i = 1, #keys do
    local k = keys[i]
    out[i] = k .. "=" .. format_num(map[k])
  end
  return out
end

local function desc_cmp(a, b)
  if a[2] ~= b[2] then return a[2] > b[2] end
  return a[1] < b[1]
end

local function append_c1_summary(lines, t0, t1, denom, use_last)
  local alloc_src = use_last and c1.last_alloc or c1.alloc
  local alloc_rows, alloc_strs = {}, {}
  if alloc_src then
    for name, val in pairs(alloc_src) do
      local r = use_last and val or (val / denom)
      if r > 0.0001 then alloc_rows[#alloc_rows + 1] = { name, r } end
    end
  end
  table.sort(alloc_rows, desc_cmp)
  for i = 1, #alloc_rows do alloc_strs[i] = string.format("%s=%.2f", alloc_rows[i][1], alloc_rows[i][2]) end
  append_chunks(lines, string.format("[Zenith] profile alloc [%d..%d] (KB/tick): ", t0, t1), alloc_strs, 12)

  local cb_src = use_last and c1.last_cb or c1.cb
  local cb_rows, cb_strs = {}, {}
  if cb_src then
    for name, count in pairs(cb_src) do
      if count > 0 then cb_rows[#cb_rows + 1] = { name, count } end
    end
  end
  table.sort(cb_rows, desc_cmp)
  for i = 1, #cb_rows do
    cb_strs[i] = string.format("%s=%s (%.2f/t)", cb_rows[i][1], format_num(cb_rows[i][2]), cb_rows[i][2] / denom)
  end
  append_chunks(lines, string.format("[Zenith] profile callbacks [%d..%d]: ", t0, t1), cb_strs, 10)

  local cnt = merge_maps(use_last and c1.last_cnt or c1.cnt, use_last and c1.last_bs_cnt or c1.bs_cnt, true)
  append_chunks(lines, string.format("[Zenith] profile counts [%d..%d]: ", t0, t1), format_sorted_kv(cnt), 16)
  local maxv = merge_maps(use_last and c1.last_max or c1.maxv, use_last and c1.last_bs_max or c1.bs_max, false)
  append_chunks(lines, string.format("[Zenith] profile max [%d..%d]: ", t0, t1), format_sorted_kv(maxv), 16)
end

local function has_c1_activity()
  for _, v in pairs(c1.alloc) do if v > 0 then return true end end
  for _, v in pairs(c1.cb) do if v > 0 then return true end end
  for _, v in pairs(c1.cnt) do if v ~= 0 then return true end end
  for _, v in pairs(c1.bs_cnt) do if v ~= 0 then return true end end
  return next(c1.maxv) ~= nil or next(c1.bs_max) ~= nil
end

-- Lines for /f3d-status (localised strings: a profiler only prints itself).
function M.report()
  if not enabled then
    return { "[Zenith] profiling off (/f3d-profile turns it on)" }
  end
  local prof034 = M.prof034_on()
  if not last then
    if not prof034 then
      return { "[Zenith] profiling: the first average is ready after " .. WINDOW .. " ticks" }
    end
    local cur_tick = game and game.tick or 0
    local t0 = window_t0 or cur_tick
    local lines = {
      string.format("[Zenith] profiling [%d..%d]: the first average is ready after %d ticks (%d/%d)",
        t0, cur_tick, WINDOW, ticks, WINDOW),
    }
    if ticks > 0 or has_c1_activity() then
      append_c1_summary(lines, t0, cur_tick, math.max(1, ticks), false)
    end
    return lines
  end
  local lines = {}
  local ord = last_order or order
  if prof034 then
    local t0, t1 = last_t0 or 0, last_t1 or 0
    local denom = math.max(1, last_ticks > 0 and last_ticks or WINDOW)
    lines[#lines + 1] = string.format("[Zenith] profile window [%d..%d] (%d ticks):", t0, t1, denom)
    for _, name in ipairs(ord) do
      if last[name] then lines[#lines + 1] = { "", "[Zenith] ", name, ": ", last[name], " per tick" } end
    end
    if last_synth_transport and last["transport"] then
      lines[#lines + 1] = { "", "[Zenith] ", "transport", ": ", last["transport"], " per tick" }
    end
    append_c1_summary(lines, t0, t1, denom, true)
    return lines
  end
  for _, name in ipairs(ord) do
    if last[name] then lines[#lines + 1] = { "", "[Zenith] ", name, ": ", last[name], " per tick" } end
  end
  return lines
end

M.report_lines = M.report

-- Read-only snapshot of C1 window metrics for probes/tests.
function M.snapshot()
  local cur_tick = game and game.tick or 0
  local use_last = last ~= nil
  return {
    active = M.active,
    prof034 = M.prof034_on(),
    window_t0 = window_t0 or cur_tick,
    last_t0 = last_t0,
    last_t1 = last_t1,
    ticks = ticks,
    last_ticks = last_ticks,
    alloc = use_last and c1.last_alloc or c1.alloc,
    callbacks = use_last and c1.last_cb or c1.cb,
    counts = merge_maps(use_last and c1.last_cnt or c1.cnt, use_last and c1.last_bs_cnt or c1.bs_cnt, false),
    max = merge_maps(use_last and c1.last_max or c1.maxv, use_last and c1.last_bs_max or c1.bs_max, false),
  }
end

return M
