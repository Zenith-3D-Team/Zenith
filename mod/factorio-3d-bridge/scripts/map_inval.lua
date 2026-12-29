-- 0.3.3 bridge optimizations' map invalidation helpers: charted-chunk dedupe, GUI visual signature
-- no-op close suppression, touched-entity filtering, chart cache TTL jitter/FIFO
-- expiry, and roboport net.cells slice cache. Loaded by scripts.map without any
-- circular require back to scripts.map.

local world = require("scripts.world")
local registry = require("scripts.registry")
local perf = require("scripts.perf")
local profile = require("scripts.profile")

local M = {}

local ctx = {
  map = nil,
  chunk = 32,
  chart_keep_ticks = 1800,
  chart_cache_max = 4096,
  overlay_set = {},
  map_vehicle = {},
  invalidate_chunk = nil,
}

local JITTER_MOD = 600
local PRUNE_EXPIRE_SLICE = 4
local CHARTED_RECORD_MAX = 32768

local last_perf_tbl = nil
local rp_cell_cache = nil
local touched_skip_cache = {}

function M.init(opts)
  if opts.map ~= nil then ctx.map = opts.map end
  if opts.chunk ~= nil then ctx.chunk = opts.chunk end
  if opts.chart_keep_ticks ~= nil then ctx.chart_keep_ticks = opts.chart_keep_ticks end
  if opts.chart_cache_max ~= nil then ctx.chart_cache_max = opts.chart_cache_max end
  if opts.overlay_set ~= nil then ctx.overlay_set = opts.overlay_set end
  if opts.map_vehicle ~= nil then ctx.map_vehicle = opts.map_vehicle end
  if opts.invalidate_chunk ~= nil then ctx.invalidate_chunk = opts.invalidate_chunk end
end

function M.reset()
  rp_cell_cache = nil
  touched_skip_cache = {}
  storage.f3d.gui_open = nil
  storage.f3d.charted = nil
end

function M.sync_perf_if_needed()
  local raw = storage and storage.f3d_perf
  if raw ~= last_perf_tbl or (perf.F and perf.F.chunk_text == nil) then
    last_perf_tbl = raw
    if perf.sync then
      perf.sync()
    end
  end
end

function M.map034()
  local F = perf.F
  if not F then
    return false
  end
  if F.chunk_text == nil and perf.sync then
    perf.sync()
  end
  return F.opt_034_master == true and F.map_inval_034 == true
end

function M.note_count(key_name, delta)
  local fn = profile.note_count
  if fn then
    fn(key_name, delta)
  end
end

-- Pre-allocated Factorio API field/method readers for pcall without per-call closures.
local R = {
  proto_flags = function(proto) return proto.flags end,
  bounding_box = function(e) return e.bounding_box end,
  network_id = function(net) return net.network_id end,
  backer_name = function(e) return e.backer_name end,
  color = function(e) return e.color end,
  recipe = function(e) return e.get_recipe() end,
  cb = function(e) return e.get_control_behavior() end,
  cb_disabled = function(cb) return cb.disabled end,
  cb_use_colors = function(cb) return cb.use_colors end,
  cb_color = function(cb) return cb.color end,
  mirroring = function(e) return e.mirroring end,
  always_on = function(e) return e.always_on end,
  trains_limit = function(e) return e.trains_limit end,
  splitter_in = function(e) return e.splitter_input_priority end,
  splitter_out = function(e) return e.splitter_output_priority end,
  raw_splitter_filter = function(e) return e.splitter_filter end,
  ins_filter_mode = function(e) return e.inserter_filter_mode end,
  ins_use_filters = function(e) return e.use_filters end,
  ins_stack = function(e) return e.inserter_stack_size_override end,
  loader_filter_mode = function(e) return e.loader_filter_mode end,
  filter_count = function(e) return e.filter_slot_count end,
  filter_slot = function(e, i) return e.get_filter(i) end,
  decon = function(e) return e.to_be_deconstructed() end,
  upgrade_name = function(e)
    local tgt = e.to_be_upgraded() and e.get_upgrade_target()
    return tgt and tgt.name or ""
  end,
}

function R.splitter_filter(e)
  local ok, f = pcall(R.raw_splitter_filter, e)
  if ok then
    return f
  end
  if e.get_filter then
    return e.get_filter(1)
  end
  return nil
end

M.read_bounding_box = R.bounding_box

function M.not_on_map(proto)
  local ok, flags = pcall(R.proto_flags, proto)
  return ok and type(flags) == "table" and flags["not-on-map"] == true
end

function M.chunk_jitter(cx, cy)
  if M.map034() and cx and cy then
    return (cx * 31 + cy * 17) % JITTER_MOD
  end
  return 0
end

function M.keep_ttl(cx, cy)
  return ctx.chart_keep_ticks + M.chunk_jitter(cx, cy)
end

function M.is_chart_kept(entry, cx, cy, now)
  if M.map034() then
    if entry.exp ~= nil then
      return now < entry.exp
    end
    return now - entry.tick < M.keep_ttl(cx, cy)
  end
  return now - entry.tick < ctx.chart_keep_ticks
end

function M.trust_ttl(cx, cy)
  local ct = ctx.map and ctx.map.chart_trust or 0
  if ct <= 0 then
    return 0
  end
  return ct + M.chunk_jitter(cx, cy)
end

function M.prune_fifo_expired(cache, now)
  local exp_steps = 0
  local keep_ticks = ctx.chart_keep_ticks
  while cache.head <= cache.tail and exp_steps < PRUNE_EXPIRE_SLICE do
    local oldk = cache.order[cache.head]
    if oldk == nil then
      cache.head = cache.head + 1
    else
      local oc = cache.map[oldk]
      if not oc or (oc.exp ~= nil and now >= oc.exp) or (oc.exp == nil and now - (oc.tick or 0) >= keep_ticks) then
        cache.order[cache.head] = nil
        cache.head = cache.head + 1
        if oc then
          cache.map[oldk] = nil
          cache.count = math.max(0, cache.count - 1)
        end
        exp_steps = exp_steps + 1
      else
        break
      end
    end
  end
end

function M.put_storage_chart_034(charts, key, existing, own, count, done_rv, cx, cy)
  local now = game.tick
  local ttl = M.trust_ttl(cx, cy)
  local exp = ttl > 0 and (now + ttl) or nil
  local keep_rv = done_rv or (existing and existing[2] == count and existing[3] == own and existing[4]) or nil
  local chart_trust = ctx.map and ctx.map.chart_trust or 0
  local cache_max = ctx.chart_cache_max
  if existing then
    if existing[6] and charts._o then
      charts._o[existing[6]] = nil
    end
    existing[1] = now
    existing[2] = count
    existing[3] = own
    existing[4] = keep_rv or false
    existing[5] = exp
  else
    local exp_steps = 0
    while charts._h <= charts._t and exp_steps < PRUNE_EXPIRE_SLICE do
      local oldk = charts._o[charts._h]
      if oldk == nil then
        charts._h = charts._h + 1
      else
        local oc = charts[oldk]
        if not oc or (oc[5] ~= nil and now >= oc[5]) or (oc[5] == nil and now - (oc[1] or 0) >= chart_trust) then
          charts._o[charts._h] = nil
          charts._h = charts._h + 1
          if oc then
            charts[oldk] = nil
            charts.n = math.max(0, (charts.n or 1) - 1)
          end
          exp_steps = exp_steps + 1
        else
          break
        end
      end
    end
    while (charts.n or 0) >= cache_max and charts._h <= charts._t do
      local oldk = charts._o[charts._h]
      charts._o[charts._h] = nil
      charts._h = charts._h + 1
      if oldk and charts[oldk] then
        charts[oldk] = nil
        charts.n = math.max(0, (charts.n or 1) - 1)
      end
    end
    if (charts.n or 0) >= cache_max then
      -- Legacy entries without FIFO order: drop expired deterministically without sorting 4,096 keys.
      local keep = 0
      for k, v in pairs(charts) do
        if k ~= "n" and k ~= "_o" and k ~= "_h" and k ~= "_t" then
          if type(v) == "table" and ((v[5] ~= nil and now < v[5]) or (v[5] == nil and now - (v[1] or 0) < chart_trust)) then
            keep = keep + 1
          else
            charts[k] = nil
          end
        end
      end
      if keep >= cache_max then
        for k in pairs(charts) do
          if k ~= "n" and k ~= "_o" and k ~= "_h" and k ~= "_t" then
            charts[k] = nil
          end
        end
        keep = 0
        charts._o, charts._h, charts._t = {}, 1, 0
      end
      charts.n = keep
    end
    charts.n = (charts.n or 0) + 1
    existing = { now, count, own, keep_rv or false, exp }
    charts[key] = existing
  end
  if charts._h > charts._t then
    charts._h, charts._t = 1, 0
  end
  charts._t = charts._t + 1
  existing[6] = charts._t
  charts._o[charts._t] = key
end

function M.clear_rp_cell_cache(si)
  if si == nil or (rp_cell_cache and rp_cell_cache.si == si) then
    rp_cell_cache = nil
  end
end

function M.on_radar_touched(entity)
  if rp_cell_cache then
    local et = entity.type
    if (et == "roboport" or et == "character" or ctx.map_vehicle[et])
        and entity.surface.index == rp_cell_cache.si then
      rp_cell_cache = nil
    end
  end
end

-- A network's cells for roboports_step, read from the game once a tick at most. What the job spends and lists
-- (storage) follows from this list, so it must not outlive the tick: a peer that has just joined reads it anew, and
-- after a cell has gone or come without an event a list kept from an earlier tick is not that one (other places,
-- another count): a desync.
function M.get_net_cells(job, force, net)
  if not M.map034() then
    return net.valid and net.cells or {}
  end
  if not (net and net.valid) then
    rp_cell_cache = nil
    return {}
  end
  local ok_id, nid = pcall(R.network_id, net)
  local net_id = ok_id and nid or nil
  local c = rp_cell_cache
  local counts = ctx.map and ctx.map.counts
  if c and c.tick == game.tick and c.job == job and c.si == job.si and c.started == job.started
      and c.force == force.name and c.net == job.net
      and ((net_id ~= nil and c.net_id == net_id) or (net_id == nil and c.net_obj == net)) then
    if counts then
      counts.rp_cells_hits = counts.rp_cells_hits + 1
    end
    M.note_count("map_rp_cells_hit")
    return c.cells
  end
  local cells = net.cells or {}
  rp_cell_cache = {
    job = job,
    tick = game.tick,
    si = job.si,
    started = job.started,
    force = force.name,
    net = job.net,
    net_obj = net,
    net_id = net_id,
    cells = cells,
  }
  if counts then
    counts.rp_cells_misses = counts.rp_cells_misses + 1
  end
  M.note_count("map_rp_cells_miss")
  return cells
end

function M.touched_skip_entity(entity)
  local name = entity.name
  local cached = touched_skip_cache[name]
  if cached ~= nil then
    return cached
  end
  local ptype = entity.type
  if ptype == "fish" or not registry.is_static(ptype) then
    touched_skip_cache[name] = true
    return true
  end
  if ptype == "entity-ghost" or ctx.overlay_set[ptype] then
    touched_skip_cache[name] = false
    return false
  end
  local proto = entity.prototype
  local skip = proto ~= nil and M.not_on_map(proto)
  touched_skip_cache[name] = skip
  return skip
end

local function pack_chunk_key(cx, cy)
  if cx >= -65536 and cx < 65536 and cy >= -65536 and cy < 65536 then
    return (cx + 65536) * 131072 + (cy + 65536)
  end
  return cx .. "," .. cy
end

function M.note_chunk_charted(si, force_name, cx, cy)
  local s = storage and storage.f3d
  if not s then
    return false
  end
  local rec = s.charted
  if not rec then
    rec = { surfaces = {}, o_si = {}, o_f = {}, o_k = {}, head = 1, tail = 0, n = 0 }
    s.charted = rec
  end
  local by_surf = rec.surfaces[si]
  local by_force = by_surf and by_surf[force_name]
  local ck = pack_chunk_key(cx, cy)
  local seq = by_force and by_force[ck]
  if seq ~= nil then
    if rec.tail - seq >= 16384 then
      rec.o_si[seq], rec.o_f[seq], rec.o_k[seq] = nil, nil, nil
      rec.tail = rec.tail + 1
      local nseq = rec.tail
      by_force[ck] = nseq
      rec.o_si[nseq], rec.o_f[nseq], rec.o_k[nseq] = si, force_name, ck
    end
    return true
  end
  while rec.n >= CHARTED_RECORD_MAX and rec.head <= rec.tail do
    local h = rec.head
    local osi, of, okk = rec.o_si[h], rec.o_f[h], rec.o_k[h]
    rec.o_si[h], rec.o_f[h], rec.o_k[h] = nil, nil, nil
    rec.head = h + 1
    if osi ~= nil and of ~= nil and okk ~= nil then
      local bs = rec.surfaces[osi]
      local bf = bs and bs[of]
      if bf and bf[okk] == h then
        bf[okk] = nil
        rec.n = math.max(0, rec.n - 1)
      end
    end
  end
  if rec.head > rec.tail then
    rec.head, rec.tail = 1, 0
  end
  if not by_surf then
    by_surf = {}
    rec.surfaces[si] = by_surf
  end
  if not by_force then
    by_force = {}
    by_surf[force_name] = by_force
  end
  rec.tail = rec.tail + 1
  local nseq = rec.tail
  by_force[ck] = nseq
  rec.o_si[nseq], rec.o_f[nseq], rec.o_k[nseq] = si, force_name, ck
  rec.n = rec.n + 1
  return false
end

function M.forget_chunk_charted(si, cx, cy)
  local s = storage and storage.f3d
  local rec = s and s.charted
  local by_surf = rec and rec.surfaces[si]
  if not by_surf then
    return
  end
  local ck = pack_chunk_key(cx, cy)
  for _, bf in pairs(by_surf) do
    local seq = bf[ck]
    if seq ~= nil then
      bf[ck] = nil
      rec.o_si[seq], rec.o_f[seq], rec.o_k[seq] = nil, nil, nil
      rec.n = math.max(0, rec.n - 1)
    end
  end
end

function M.forget_surface_charted(si)
  local s = storage and storage.f3d
  local rec = s and s.charted
  local by_surf = rec and rec.surfaces[si]
  if not by_surf then
    return
  end
  for _, bf in pairs(by_surf) do
    for _, seq in pairs(bf) do
      rec.o_si[seq], rec.o_f[seq], rec.o_k[seq] = nil, nil, nil
      rec.n = math.max(0, rec.n - 1)
    end
  end
  rec.surfaces[si] = nil
end

local function read_force_name(f)
  return f.name
end

function M.on_chunk_charted(event)
  local si, pos = event and event.surface_index, event and event.position
  if not (si and pos) then
    return
  end
  local cx, cy = pos.x or pos[1], pos.y or pos[2]
  if not (cx and cy) then
    return
  end
  local counts = ctx.map and ctx.map.counts
  if M.map034() then
    local f = event and event.force
    local ok_f, fn = false, nil
    if f ~= nil then
      ok_f, fn = pcall(read_force_name, f)
    end
    local fk = (ok_f and type(fn) == "string" and fn) or "_"
    if M.note_chunk_charted(si, fk, cx, cy) then
      local reg_sz = world.REGION or 16
      world.skip_next_region_bump(si, math.floor(cx / reg_sz), math.floor(cy / reg_sz))
      if counts then
        counts.rechart_skipped = counts.rechart_skipped + 1
      end
      M.note_count("map_rechart_skipped")
      return
    end
    if counts then
      counts.rechart_invalidated = counts.rechart_invalidated + 1
    end
    M.note_count("map_rechart_invalidated")
  end
  if perf.on("fg_cache_resume") and ctx.invalidate_chunk then
    ctx.invalidate_chunk(si, cx, cy)
  end
end

local function color_str(c)
  if type(c) ~= "table" then
    return ""
  end
  local r = tonumber(c.r or c[1]) or 0
  local g = tonumber(c.g or c[2]) or 0
  local b = tonumber(c.b or c[3]) or 0
  local a = tonumber(c.a or c[4]) or 1
  local sc = (r > 1 or g > 1 or b > 1) and 1 or 255
  return math.floor(r * sc + 0.5) .. ":" .. math.floor(g * sc + 0.5) .. ":" .. math.floor(b * sc + 0.5)
      .. ":" .. math.floor(a * (a > 1 and 1 or 255) + 0.5)
end

local function filter_str(f)
  if type(f) == "table" then
    local q = f.quality
    local qname = (type(q) == "table" and q.name) or q or ""
    return tostring(f.name or "") .. ":" .. tostring(qname) .. ":" .. tostring(f.comparator or "")
  end
  return tostring(f or "")
end

local function cb_disabled_str(e)
  local okb, cb = pcall(R.cb, e)
  if not (okb and cb) then
    return "-"
  end
  local okd, dis = pcall(R.cb_disabled, cb)
  return (okd and dis == true) and "1" or "0"
end

local GUI_PURE_VIEW = {
  container = true, ["cargo-wagon"] = true, ["fluid-wagon"] = true, ["artillery-wagon"] = true,
  car = true, ["spider-vehicle"] = true, locomotive = true,
  radar = true, beacon = true, lab = true, reactor = true, boiler = true,
  generator = true, ["solar-panel"] = true, accumulator = true, ["electric-pole"] = true,
  ["storage-tank"] = true, ["ammo-turret"] = true, ["electric-turret"] = true,
  ["fluid-turret"] = true, ["artillery-turret"] = true, turret = true,
  wall = true, gate = true, character = true,
}

local function gui_visual_sig(e)
  local t = e.type
  local okd, decon = pcall(R.decon, e)
  local oku, upg = pcall(R.upgrade_name, e)
  local base = (okd and decon and "1" or "0") .. "|" .. (oku and tostring(upg or "") or "")
  if GUI_PURE_VIEW[t] then
    local okc, col = pcall(R.color, e)
    local okb, bn = pcall(R.backer_name, e)
    return base .. "|" .. (okc and color_str(col) or "") .. "|" .. (okb and tostring(bn or "") or "")
  elseif t == "assembling-machine" or t == "furnace" or t == "rocket-silo" then
    local okr, rec, qual = pcall(R.recipe, e)
    local okm, mir = pcall(R.mirroring, e)
    local okc, col = pcall(R.color, e)
    local rname = okr and rec and rec.name or ""
    local qname = okr and qual and qual.name or "" -- (a LuaQualityPrototype: userdata to type(), never a table)
    return base .. "|" .. rname .. "@" .. qname .. "|" .. ((okm and mir) and "1" or "0")
        .. "|" .. (okc and color_str(col) or "") .. "|" .. cb_disabled_str(e)
  elseif t == "train-stop" then
    local okb, bn = pcall(R.backer_name, e)
    local okc, col = pcall(R.color, e)
    local okl, lim = pcall(R.trains_limit, e)
    return base .. "|" .. (okb and tostring(bn or "") or "") .. "|" .. (okc and color_str(col) or "")
        .. "|" .. (okl and tostring(lim or "") or "") .. "|" .. cb_disabled_str(e)
  elseif t == "lamp" then
    local oka, ao = pcall(R.always_on, e)
    local okc, col = pcall(R.color, e)
    local okb, cb = pcall(R.cb, e)
    local ucol, ccol, cdis = "0", "", "0"
    if okb and cb then
      local oku2, uc = pcall(R.cb_use_colors, cb)
      local okc2, cc = pcall(R.cb_color, cb)
      local okd2, cd = pcall(R.cb_disabled, cb)
      ucol = (oku2 and uc) and "1" or "0"
      ccol = okc2 and color_str(cc) or ""
      cdis = (okd2 and cd) and "1" or "0"
    end
    return base .. "|" .. ((oka and ao) and "1" or "0") .. "|" .. (okc and color_str(col) or "")
        .. "|" .. ucol .. "|" .. ccol .. "|" .. cdis
  elseif t == "inserter" then
    local okfm, fm = pcall(R.ins_filter_mode, e)
    local okuf, uf = pcall(R.ins_use_filters, e)
    local okss, ss = pcall(R.ins_stack, e)
    local okm, mir = pcall(R.mirroring, e)
    local okn, n = pcall(R.filter_count, e)
    local parts = {
      base,
      okfm and tostring(fm or "") or "",
      (okuf and uf) and "1" or "0",
      okss and tostring(ss or "") or "",
      (okm and mir) and "1" or "0",
      cb_disabled_str(e),
    }
    local cnt = math.min(16, (okn and tonumber(n)) or 0)
    for i = 1, cnt do
      local okf, f = pcall(R.filter_slot, e, i)
      parts[#parts + 1] = okf and filter_str(f) or ""
    end
    return table.concat(parts, "|")
  elseif t == "splitter" or t == "lane-splitter" then
    local oki, ip = pcall(R.splitter_in, e)
    local oko, op = pcall(R.splitter_out, e)
    local okf, fl = pcall(R.splitter_filter, e)
    return base .. "|" .. (oki and tostring(ip or "") or "") .. "|" .. (oko and tostring(op or "") or "")
        .. "|" .. (okf and filter_str(fl) or "")
  elseif t == "loader" or t == "loader-1x1" then
    local okfm, fm = pcall(R.loader_filter_mode, e)
    local okn, n = pcall(R.filter_count, e)
    local parts = { base, okfm and tostring(fm or "") or "" }
    local cnt = math.min(16, (okn and tonumber(n)) or 0)
    for i = 1, cnt do
      local okf, f = pcall(R.filter_slot, e, i)
      parts[#parts + 1] = okf and filter_str(f) or ""
    end
    return table.concat(parts, "|")
  elseif t == "mining-drill" then
    local okm, mir = pcall(R.mirroring, e)
    return base .. "|" .. ((okm and mir) and "1" or "0") .. "|" .. cb_disabled_str(e)
  end
  return nil
end

local function entity_gui_key(e)
  if e.unit_number then
    return e.unit_number
  end
  local p = e.position
  return e.surface.index .. ":" .. e.name .. ":" .. math.floor(p.x * 256 + 0.5) .. "," .. math.floor(p.y * 256 + 0.5)
end

function M.on_gui_opened(event)
  if not M.map034() then
    return
  end
  local s = storage.f3d
  if not s then
    return
  end
  local pi = event and event.player_index or 0
  local e = event and event.entity
  if not (e and e.valid) then
    if s.gui_open then
      s.gui_open[pi] = nil
    end
    return
  end
  local sig = gui_visual_sig(e)
  if sig == nil then
    if s.gui_open then
      s.gui_open[pi] = nil
    end
    return
  end
  s.gui_open = s.gui_open or {}
  s.gui_open[pi] = { id = entity_gui_key(e), sig = sig }
end

function M.on_gui_closed_pre(event)
  local e = event and event.entity
  if not (e and e.valid) then
    return false, nil, false
  end
  local pi = event.player_index or 0
  local s = storage.f3d
  local open_map = s and s.gui_open
  local rec = open_map and open_map[pi]
  if open_map then
    open_map[pi] = nil
  end
  if not rec or rec.id ~= entity_gui_key(e) then
    return false, e, true
  end
  local sig = gui_visual_sig(e)
  if sig == nil then
    return false, e, true
  end
  if sig == rec.sig then
    local p = e.position
    world.set_gui_noop(e.surface.index, math.floor(p.x / ctx.chunk), math.floor(p.y / ctx.chunk))
    local counts = ctx.map and ctx.map.counts
    if counts then
      counts.gui_noop_skipped = counts.gui_noop_skipped + 1
    end
    M.note_count("map_gui_noop_skipped")
    return true, e, false
  end
  return false, e, true
end

function M.on_gui_closed_post(_suppress, entity, changed)
  world.clear_gui_noop()
  if changed and entity and entity.valid and ctx.overlay_set[entity.type] and perf.on("fg_cache_resume") then
    local p = entity.position
    if ctx.invalidate_chunk then
      ctx.invalidate_chunk(entity.surface.index, math.floor(p.x / ctx.chunk), math.floor(p.y / ctx.chunk))
    end
  end
end

return M
