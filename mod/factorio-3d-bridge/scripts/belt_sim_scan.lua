-- Square/trace scanning, chunk belt caching, touched-belt tracking, and chain loading for belt_sim.lua.
-- Shares `M` and `H` via `init(m, h)`.

local registry = require("scripts.registry")
local transport = require("scripts.transport")
local world = require("scripts.world")
local map = require("scripts.map")
local tracker = require("scripts.tracker")
local budget = require("scripts.budget")
local profile = require("scripts.profile")
local perf = require("scripts.perf")
local teams = require("scripts.map_teams")
local write = require("scripts.belt_sim_write")
local options = require("scripts.belt_sim_options")

local floor = math.floor
local ceil = math.ceil
local LANE_KEYS = write.LANE_KEYS
local S = write.S
local O = options.O
local ins_driven = options.ins_driven
local UNITS_PER_BUDGET_UNIT = options.UNITS_PER_BUDGET_UNIT

if options.OPTIONS.scan_chunk_idx == nil then
  options.OPTIONS.scan_chunk_idx = true
  options.OPTION_ORDER[#options.OPTION_ORDER + 1] = "scan_chunk_idx"
end
if options.OPTIONS.scan_retain_034 == nil then
  options.OPTIONS.scan_retain_034 = true
  options.OPTION_ORDER[#options.OPTION_ORDER + 1] = "scan_retain_034"
end

local function scan034()
  return O.opt_034_master ~= false and O.scan_retain_034 == true
end

local function note_count(key, delta)
  if delta and delta ~= 0 and profile.note_count then
    profile.note_count(key, delta)
  end
end

local function note_max(key, val)
  if val and profile.note_max then
    profile.note_max(key, val)
  end
end

local M, H
local mod = {}
local IDX = {}

do
  local INDEXED_TYPE_LIST = {
    "transport-belt", "underground-belt", "splitter", "lane-splitter", "loader", "loader-1x1", "linked-belt",
    "inserter", "mining-drill",
    "furnace", "assembling-machine",
    "container", "logistic-container", "infinity-container", "linked-chest",
  }
  local ACTOR_TYPES = { inserter = true, ["mining-drill"] = true }
  local MACHINE_TYPES = { furnace = true, ["assembling-machine"] = true }
  local CHEST_TYPES = {
    container = true, ["logistic-container"] = true, ["infinity-container"] = true, ["linked-chest"] = true,
  }
  local cached_types = nil
  local hooked_events = {}

  local function sort_belt_rec(a, b2)
    return a[2] < b2[2]
  end

  function IDX.enabled()
    if O.scan_chunk_idx == nil then
      options.read_options()
    end
    return O.scan_chunk_idx == true
  end

  function IDX.category_of(t)
    if H and H.BELTISH and H.BELTISH[t] then
      return "belts"
    elseif ACTOR_TYPES[t] then
      return "actors"
    elseif MACHINE_TYPES[t] then
      return "machines"
    elseif CHEST_TYPES[t] then
      return "chests"
    end
    return nil
  end

  function IDX.indexed_types()
    if cached_types then
      return cached_types
    end
    local present = {}
    for _, proto in pairs(prototypes.entity) do
      present[proto.type] = true
    end
    local out = {}
    for i = 1, #INDEXED_TYPE_LIST do
      local t = INDEXED_TYPE_LIST[i]
      if present[t] then
        out[#out + 1] = t
      end
    end
    cached_types = out
    return out
  end

  function IDX.ensure(s, surface)
    if not (s and surface) then
      return nil
    end
    local idx = s.scan_chunk_idx
    local si = surface.index
    if idx and idx.si == si and type(idx.chunks) == "table" and type(idx.ent_chunk) == "table"
        and type(idx.active_chunks) == "table" and type(idx.dirty_since_scan) == "table" then
      return idx
    end
    idx = {
      si = si,
      chunks = {},
      ent_chunk = {},
      active_chunks = {},
      dirty_since_scan = {},
      bc_populated = false,
    }
    s.scan_chunk_idx = idx
    if M and M.counts then
      M.counts.idx_rebuilds = (M.counts.idx_rebuilds or 0) + 1
    end
    return idx
  end

  function IDX.sync_bc_reset(b, idx)
    if idx.bc_populated and (not b or not b.bc or next(b.bc) == nil) then
      idx.chunks = {}
      idx.ent_chunk = {}
      idx.active_chunks = {}
      idx.dirty_since_scan = {}
      idx.bc_populated = false
      idx.rescan_only_tracked = false
    end
  end

  function IDX.drop_chunk(idx, ck)
    local chunk = idx.chunks[ck]
    if not chunk then
      return
    end
    for u in pairs(chunk.belts) do
      local cur = idx.ent_chunk[u]
      if cur and cur.ck == ck then
        idx.ent_chunk[u] = nil
      end
    end
    for u in pairs(chunk.actors) do
      local cur = idx.ent_chunk[u]
      if cur and cur.ck == ck then
        idx.ent_chunk[u] = nil
      end
    end
    for u in pairs(chunk.machines) do
      local cur = idx.ent_chunk[u]
      if cur and cur.ck == ck then
        idx.ent_chunk[u] = nil
      end
    end
    for u in pairs(chunk.chests) do
      local cur = idx.ent_chunk[u]
      if cur and cur.ck == ck then
        idx.ent_chunk[u] = nil
      end
    end
    idx.chunks[ck] = nil
  end

  function IDX.sync_b_bc(b, idx, chunk, key)
    if not b then
      return chunk.belt_list
    end
    b.bc = b.bc or {}
    local list = b.bc[key]
    if list and not chunk.bc_stale then
      list.tick = game.tick
      list.seen = game.tick
      idx.bc_populated = true
      return list
    end
    local bl = chunk.belt_list
    list = { tick = game.tick, seen = game.tick }
    for i = 1, #bl do
      list[i] = bl[i]
    end
    b.bc[key] = list
    chunk.bc_stale = nil
    idx.bc_populated = true
    return list
  end

  function IDX.rebuild_belt_list(idx, chunk, key)
    if not chunk.dirty then
      return chunk.belt_list
    end
    local list = {}
    local stale = nil
    for u, rec in pairs(chunk.belts) do
      local ent = rec[1]
      if ent and ent.valid then
        local p = ent.position
        if floor(p.x / 32) == chunk.cx and floor(p.y / 32) == chunk.cy then
          rec[3], rec[4] = p.x, p.y
          list[#list + 1] = rec
        else
          stale = stale or {}
          stale[#stale + 1] = u
        end
      else
        stale = stale or {}
        stale[#stale + 1] = u
      end
    end
    if stale then
      for i = 1, #stale do
        local u = stale[i]
        chunk.belts[u] = nil
        if idx.ent_chunk[u] and idx.ent_chunk[u].ck == key then
          idx.ent_chunk[u] = nil
        end
      end
    end
    if #list > 1 then
      table.sort(list, sort_belt_rec)
    end
    chunk.belt_list = list
    chunk.dirty = false
    chunk.bc_stale = true
    chunk.tick = game.tick
    return list
  end

  function IDX.index_chunk(idx, surface, cx, cy)
    local key = H.chunk_key(cx * 32, cy * 32)
    if idx.chunks[key] then
      IDX.drop_chunk(idx, key)
    end
    local chunk = {
      cx = cx,
      cy = cy,
      tick = game.tick,
      seen = game.tick,
      belts = {},
      actors = {},
      machines = {},
      chests = {},
      belt_list = {},
      dirty = false,
      bc_stale = true,
    }
    local x0, y0 = cx * 32, cy * 32
    local types = IDX.indexed_types()
    local units = H.FIND_UNITS
    if #types > 0 then
      local found = surface.find_entities_filtered({ area = { { x0, y0 }, { x0 + 32, y0 + 32 } }, type = types })
      local belt_list = chunk.belt_list
      for _, ent in pairs(found) do
        if ent.valid then
          local u = ent.unit_number
          local q = u and ent.position
          if u and q and q.x >= x0 and q.x < x0 + 32 and q.y >= y0 and q.y < y0 + 32 then
            local cat = IDX.category_of(ent.type)
            if cat then
              if cat == "belts" then
                local rec = { ent, u, q.x, q.y, teams.other(ent) or nil }
                chunk.belts[u] = rec
                belt_list[#belt_list + 1] = rec
              else
                chunk[cat][u] = ent
              end
              idx.ent_chunk[u] = { ck = key, cat = cat }
              units = units + 1
            end
          end
        end
      end
      if #belt_list > 1 then
        table.sort(belt_list, sort_belt_rec)
      end
    end
    idx.chunks[key] = chunk
    if M and M.counts then
      M.counts.idx_misses = (M.counts.idx_misses or 0) + 1
    end
    return chunk, units
  end

  local function prune_invalid_cat(idx, chunk, key, cat)
    local tbl = chunk[cat]
    local stale = nil
    for u, ent in pairs(tbl) do
      if not (ent and ent.valid) then
        stale = stale or {}
        stale[#stale + 1] = u
      end
    end
    if stale then
      for i = 1, #stale do
        local u = stale[i]
        tbl[u] = nil
        if idx.ent_chunk[u] and idx.ent_chunk[u].ck == key then
          idx.ent_chunk[u] = nil
        end
      end
    end
  end

  local function prune_fast_replaced_belts(idx, chunk, key, b, entity, u)
    local removed = false
    if b and b.at and H.tile_key then
      local box = entity.bounding_box
      for tx = floor(box.left_top.x), ceil(box.right_bottom.x) - 1 do
        for ty = floor(box.left_top.y), ceil(box.right_bottom.y) - 1 do
          local v = b.at[H.tile_key(tx, ty)]
          if v and v ~= u and chunk.belts[v] and not (chunk.belts[v][1] and chunk.belts[v][1].valid) then
            chunk.belts[v] = nil
            if idx.ent_chunk[v] and idx.ent_chunk[v].ck == key then
              idx.ent_chunk[v] = nil
            end
            removed = true
          end
        end
      end
    else
      local stale = nil
      for v, rec in pairs(chunk.belts) do
        if v ~= u and not (rec[1] and rec[1].valid) then
          stale = stale or {}
          stale[#stale + 1] = v
        end
      end
      if stale then
        for i = 1, #stale do
          local v = stale[i]
          chunk.belts[v] = nil
          if idx.ent_chunk[v] and idx.ent_chunk[v].ck == key then
            idx.ent_chunk[v] = nil
          end
        end
        removed = true
      end
    end
    if removed then
      chunk.dirty = true
      chunk.bc_stale = true
    end
  end

  local function read_pickup(e) return e.pickup_target end
  local function read_drop(e) return e.drop_target end

  local function mark_dirty_chunk(idx, ck)
    idx.dirty_since_scan[ck] = game.tick
  end

  local function check_actor_targets(idx, b, entity)
    local surface = entity.surface
    local cands = {}
    for _, getter in ipairs({ read_pickup, read_drop }) do
      local ok, tgt = pcall(getter, entity)
      if ok and tgt and tgt.valid then
        cands[#cands + 1] = tgt
      end
    end
    if H and H.spot_belt then
      if entity.type == "inserter" then
        local sp = H.spot_belt(surface, entity, false)
        if sp then cands[#cands + 1] = sp end
      end
      local sd = H.spot_belt(surface, entity, true)
      if sd then cands[#cands + 1] = sd end
    end
    for i = 1, #cands do
      local tgt = cands[i]
      if tgt and tgt.valid and tgt.unit_number and H.BELTISH[tgt.type] then
        local tu = tgt.unit_number
        if not idx.ent_chunk[tu] then
          local tp = tgt.position
          local tcx, tcy = floor(tp.x / 32), floor(tp.y / 32)
          local tck = H.chunk_key(tcx * 32, tcy * 32)
          if idx.chunks[tck] then
            -- Unhandled mutation detected: belt appeared in an indexed chunk without an event.
            if M and M.counts then
              M.counts.idx_fallbacks = (M.counts.idx_fallbacks or 0) + 1
            end
            IDX.index_chunk(idx, surface, tcx, tcy)
            mark_dirty_chunk(idx, tck)
            if b then
              IDX.sync_b_bc(b, idx, idx.chunks[tck], tck)
              if not b.rescan then
                idx.rescan_only_tracked = true
                idx.rescan_tick = game.tick
              end
              b.rescan = true
            end
          end
        end
      end
    end
  end

  function IDX.on_touched(entity)
    if not IDX.enabled() then
      return
    end
    local s = storage.f3d
    if not s then
      return
    end
    local idx = s.scan_chunk_idx
    if not idx then
      return
    end
    if not (entity and entity.valid) then
      return
    end
    local u = entity.unit_number
    local cat = u and IDX.category_of(entity.type)
    if not cat or entity.surface.index ~= idx.si then
      return
    end
    local p = entity.position
    local cx, cy = floor(p.x / 32), floor(p.y / 32)
    local ck = H.chunk_key(cx * 32, cy * 32)
    local prev = idx.ent_chunk[u]
    if prev and prev.ck ~= ck then
      local ochunk = idx.chunks[prev.ck]
      if ochunk then
        ochunk[prev.cat][u] = nil
        if prev.cat == "belts" then
          ochunk.dirty = true
          ochunk.bc_stale = true
          idx.dirty_since_scan[prev.ck] = game.tick
        end
      end
      idx.ent_chunk[u] = nil
      prev = nil
    end
    local chunk = idx.chunks[ck]
    local b = s.bs
    if chunk then
      if not prev then
        if cat == "belts" then
          if next(chunk.belts) == nil and chunk.tick < game.tick then
            chunk.needs_reindex = true
          else
            prune_fast_replaced_belts(idx, chunk, ck, b, entity, u)
          end
        else
          prune_invalid_cat(idx, chunk, ck, cat)
        end
      end
      if cat == "belts" then
        chunk.belts[u] = { entity, u, p.x, p.y, teams.other(entity) or nil }
        chunk.dirty = true
        chunk.bc_stale = true
        idx.dirty_since_scan[ck] = game.tick
      else
        chunk[cat][u] = entity
      end
      idx.ent_chunk[u] = { ck = ck, cat = cat }
    end
    if cat == "actors" then
      check_actor_targets(idx, b, entity)
    end
  end

  function IDX.on_removed(entity)
    if not IDX.enabled() then
      return
    end
    local s = storage.f3d
    local idx = s and s.scan_chunk_idx
    if not (idx and entity and entity.valid) then
      return
    end
    local u = entity.unit_number
    if not u or entity.surface.index ~= idx.si then
      return
    end
    local prev = idx.ent_chunk[u]
    if prev then
      local chunk = idx.chunks[prev.ck]
      if chunk then
        chunk[prev.cat][u] = nil
        if prev.cat == "belts" then
          chunk.dirty = true
          chunk.bc_stale = true
          idx.dirty_since_scan[prev.ck] = game.tick
        end
      end
      idx.ent_chunk[u] = nil
    else
      local cat = IDX.category_of(entity.type)
      if cat then
        local p = entity.position
        local ck = H.chunk_key(floor(p.x / 32) * 32, floor(p.y / 32) * 32)
        local chunk = idx.chunks[ck]
        if chunk then
          chunk[cat][u] = nil
          if cat == "belts" then
            chunk.dirty = true
            chunk.bc_stale = true
            idx.dirty_since_scan[ck] = game.tick
          end
        end
      end
    end
  end

  function IDX.on_chunk_generated(event)
    if not IDX.enabled() then
      return
    end
    local s = storage.f3d
    local idx = s and s.scan_chunk_idx
    if not idx then
      return
    end
    local surface = event.surface or (event.surface_index and game.get_surface(event.surface_index))
    local pos = event.position
    if not (surface and pos and surface.index == idx.si) then
      return
    end
    local cx = pos.x or pos[1]
    local cy = pos.y or pos[2]
    if not (cx and cy) then
      return
    end
    local ck = H.chunk_key(cx * 32, cy * 32)
    local b = s.bs
    local in_sq = idx.active_chunks[ck]
    if not in_sq and b and b.scan then
      local sc = b.scan
      in_sq = cx >= floor((sc.fx - sc.r) / 32) and cx <= floor((sc.fx + sc.r) / 32)
          and cy >= floor((sc.fy - sc.r) / 32) and cy <= floor((sc.fy + sc.r) / 32)
    end
    if idx.chunks[ck] then
      IDX.drop_chunk(idx, ck)
    end
    if b and b.bc then
      b.bc[ck] = nil
    end
    if in_sq then
      idx.dirty_since_scan[ck] = game.tick
      if b then
        if not b.rescan then
          idx.rescan_only_tracked = true
          idx.rescan_tick = game.tick
        end
        b.rescan = true
      end
    end
  end

  function IDX.on_chunk_deleted(event)
    if not IDX.enabled() then
      return
    end
    local s = storage.f3d
    local idx = s and s.scan_chunk_idx
    if not idx or event.surface_index ~= idx.si or type(event.positions) ~= "table" then
      return
    end
    local b = s.bs
    local need_rescan = false
    for _, pos in pairs(event.positions) do
      local cx = pos.x or pos[1]
      local cy = pos.y or pos[2]
      if cx and cy then
        local ck = H.chunk_key(cx * 32, cy * 32)
        local was_active = idx.active_chunks[ck]
        if idx.chunks[ck] then
          IDX.drop_chunk(idx, ck)
        end
        idx.active_chunks[ck] = nil
        if b and b.bc then
          b.bc[ck] = nil
        end
        if was_active then
          idx.dirty_since_scan[ck] = game.tick
          need_rescan = true
        end
      end
    end
    if need_rescan and b then
      if not b.rescan then
        idx.rescan_only_tracked = true
        idx.rescan_tick = game.tick
      end
      b.rescan = true
    end
  end

  function IDX.on_surface_gone(event)
    if not IDX.enabled() then
      return
    end
    local s = storage.f3d
    local idx = s and s.scan_chunk_idx
    if idx and event and event.surface_index == idx.si then
      s.scan_chunk_idx = nil
    end
  end

  function IDX.on_upgraded(event)
    if event and event.entity then
      IDX.on_touched(event.entity)
    end
  end

  local function hook_event(id, fn)
    if not id then
      return
    end
    local cur = script.get_event_handler(id)
    if cur and cur == hooked_events[id] then
      return
    end
    local before = cur
    local function wrapper(event)
      if before then
        before(event)
      end
      fn(event)
    end
    hooked_events[id] = wrapper
    script.on_event(id, wrapper)
  end

  function IDX.register_chunk_events()
    hook_event(defines.events.on_chunk_generated, IDX.on_chunk_generated)
    hook_event(defines.events.on_chunk_deleted, IDX.on_chunk_deleted)
    local ok_sd, id_sd = pcall(function() return defines.events.on_surface_deleted end)
    if ok_sd and id_sd then
      hook_event(id_sd, IDX.on_surface_gone)
    end
    local ok_sc, id_sc = pcall(function() return defines.events.on_surface_cleared end)
    if ok_sc and id_sc then
      hook_event(id_sc, IDX.on_surface_gone)
    end
    local ok_up, id_up = pcall(function() return defines.events.on_entity_upgraded end)
    if ok_up and id_up then
      hook_event(id_up, IDX.on_upgraded)
    end
  end
end

-- (Full-view) How far a chunk's nearest tile is from (fx, fy), max(|dx|, |dy|).
local function chunk_dist(cx, cy, fx, fy)
  local x0, y0 = cx * 32, cy * 32
  local dx = fx < x0 and x0 - fx or (fx > x0 + 32 and fx - x0 - 32 or 0)
  local dy = fy < y0 and y0 - fy or (fy > y0 + 32 and fy - y0 - 32 or 0)
  return math.max(dx, dy)
end

-- Other teams' belts (map_teams.lua). A chunk list's entry has a fifth value where the belt is another team's
-- (nil else, so one force pays a table read); the scan leaves those out while their chunk is out of sight, and
-- notes in sc.tm (chunk key -> {cx, cy, in sight}) what it went by.
local function left_out(sc, surface, x, y)
  local cx, cy = floor(x / 32), floor(y / 32)
  local key = H.chunk_key(cx * 32, cy * 32)
  sc.tm = sc.tm or {}
  local at = sc.tm[key]
  if not at then
    at = { cx, cy, teams.sees(surface, cx, cy) }
    sc.tm[key] = at
  end
  return not at[3]
end

-- Whether a chunk with belts is not explored yet (map_teams.lua `unknown`): its belts are left out until it is, when the
-- square is scanned again (b.unc: such chunks, "cx,cy" -> true).
local function unexplored(b, surface, cx, cy)
  if not teams.unknown(surface, cx, cy) then
    return false
  end
  b.unc = b.unc or {}
  b.unc[cx .. "," .. cy] = true
  return true
end

world.ground_listeners[#world.ground_listeners + 1] = function(key)
  local s = storage.f3d
  local b = s.bs
  if b and b.unc and b.unc[key] then
    b.unc[key] = nil
    b.rescan = true
    if s.scan_chunk_idx then
      s.scan_chunk_idx.rescan_only_tracked = false
    end
  end
end

-- Once a round: a scan again when a chunk that holds another team's belts came into sight or went out of it
-- (TEAM_CHECKS looked at), and the chunk lists afresh when who is another team changed.
local TEAM_CHECKS = 8
local function team_watch(b)
  local who = teams.who() or nil
  local idx = storage.f3d.scan_chunk_idx
  if b.team ~= who then
    b.team = who
    b.bc, b.rescan = nil, true
    if idx then
      idx.rescan_only_tracked = false
    end
    return
  end
  local tm = b.scan and b.scan.tm
  if not tm or b.scanning then
    return
  end
  local surface = world.surface()
  local key = b.tm_at
  if key ~= nil and tm[key] == nil then
    key = nil
  end
  for _ = 1, TEAM_CHECKS do
    local at
    key, at = next(tm, key)
    if key == nil then
      break
    end
    if teams.sees(surface, at[1], at[2]) ~= at[3] then
      b.rescan = true
      if idx then
        idx.rescan_only_tracked = false
      end
      break
    end
  end
  b.tm_at = key
end

local function chunk_belts(b, surface, cx, cy, periodic)
  if O.scan_chunk_idx then
    local idx = IDX.ensure(storage.f3d, surface)
    IDX.sync_bc_reset(b, idx)
    local key = H.chunk_key(cx * 32, cy * 32)
    local chunk = idx.chunks[key]
    local units = 0
    local expired = false
    if periodic and chunk and not chunk.needs_reindex then
      local every = H.CHUNK_REFRESH
      if H.fsr then
        local f = storage.f3d.focus
        if chunk_dist(cx, cy, f.x, f.y) >= options.draw_radius() then
          every = every * H.FS_REFRESH
        end
      end
      expired = game.tick - (chunk.tick or 0) >= every + key % every
    end
    if not chunk or expired then
      chunk, units = IDX.index_chunk(idx, surface, cx, cy)
    elseif chunk.needs_reindex then
      chunk, units = IDX.index_chunk(idx, surface, cx, cy)
      if M and M.counts then
        M.counts.idx_fallbacks = (M.counts.idx_fallbacks or 0) + 1
      end
    else
      if chunk.dirty then
        IDX.rebuild_belt_list(idx, chunk, key)
      elseif scan034() then
        local nb = #chunk.belt_list
        if M and M.counts then
          M.counts.idx_hits = (M.counts.idx_hits or 0) + 1
          if nb > 0 then
            M.counts.scan_retain_skips = (M.counts.scan_retain_skips or 0) + nb
          end
        end
        if nb > 0 then
          note_count("scan_retain_skips", nb)
        end
      else
        local stale = false
        for i = 1, #chunk.belt_list do
          local rec = chunk.belt_list[i]
          local ent = rec[1]
          if not (ent and ent.valid) or floor(ent.position.x / 32) ~= cx or floor(ent.position.y / 32) ~= cy then
            stale = true
            break
          end
        end
        if stale then
          -- Unhandled mutation detected: clean fallback re-index of this chunk.
          if M and M.counts then
            M.counts.idx_fallbacks = (M.counts.idx_fallbacks or 0) + 1
          end
          chunk, units = IDX.index_chunk(idx, surface, cx, cy)
        elseif M and M.counts then
          M.counts.idx_hits = (M.counts.idx_hits or 0) + 1
        end
      end
      chunk.seen = game.tick
    end
    local list = IDX.sync_b_bc(b, idx, chunk, key)
    return list, units
  end
  b.bc = b.bc or {}
  local key = H.chunk_key(cx * 32, cy * 32)
  local list = b.bc[key]
  -- (Full-view: a chunk wholly past the draw window is searched again FS_REFRESH times less often.)
  local every = H.CHUNK_REFRESH
  if H.fsr then
    local f = storage.f3d.focus
    if chunk_dist(cx, cy, f.x, f.y) >= options.draw_radius() then
      every = every * H.FS_REFRESH
    end
  end
  if list and game.tick - list.tick < every + key % every then
    list.seen = game.tick
    return list, 0
  end
  list = { tick = game.tick, seen = game.tick }
  local types = registry.belt_types()
  local units = H.FIND_UNITS
  if #types > 0 then
    local x0, y0 = cx * 32, cy * 32
    for _, belt in pairs(surface.find_entities_filtered({ area = { { x0, y0 }, { x0 + 32, y0 + 32 } }, type = types })) do
      local q = belt.position
      if belt.unit_number and q.x >= x0 and q.x < x0 + 32 and q.y >= y0 and q.y < y0 + 32 then
        list[#list + 1] = { belt, belt.unit_number, q.x, q.y, teams.other(belt) or nil }
        units = units + 1
      end
    end
  end
  b.bc[key] = list
  return list, units
end

local function get_ug_neighbour(belt)
  return belt.underground_belt_neighbour
end

local function get_belt_neighbours(belt)
  return belt.belt_neighbours
end

-- What an actor's check reads: an inserter's hand (how many it holds), a drill's mining progress and
-- its productivity bonus's (they go round when it drops what it mined).
local function touched(entity)
  IDX.on_touched(entity)
  local s = storage.f3d
  local b = s and s.bs
  if not (b and entity and entity.valid) then
    return
  end
  local t = entity.type
  local is_mach = (t == "assembling-machine" or t == "furnace")
  if not (H.BELTISH[t] or t == "inserter" or t == "mining-drill" or is_mach) then
    return
  end
  local p = entity.position
  b.dirty = b.dirty or {}
  b.dirty[#b.dirty + 1] = { entity.surface.index, p.x, p.y, entity.unit_number or 0, H.BELTISH[t] or false }
  local u = entity.unit_number
  if is_mach and u and H.anchor then
    H.anchor.on_touched(b, u)
  end
  if H.BELTISH[t] and u then
    local partner
    if t == "underground-belt" then
      local ok, o = pcall(get_ug_neighbour, entity)
      if ok and o and o.valid and o.unit_number then
        partner = o
      end
    end
    b.fresh = b.fresh or {}
    b.fresh[#b.fresh + 1] = { entity, u, p.x, p.y, partner }
  end
end
tracker.listeners[#tracker.listeners + 1] = touched
tracker.remove_listeners[#tracker.remove_listeners + 1] = IDX.on_removed

-- The dirty places (from on_tick): chunk lists and targets round them forgotten, and loaded belts
-- near them marked to be worked out again and sent again (lm and sl). A scan follows.
local function forget_touched(b)
  local s = storage.f3d
  local idx = nil
  if O.scan_chunk_idx then
    idx = IDX.ensure(s, world.surface())
    if idx then
      IDX.sync_bc_reset(b, idx)
      if b and b.scan and not b.scanning and not idx.bc_populated and next(idx.chunks) == nil then
        -- Lazy migration rebuild when an existing save had no scan_chunk_idx in storage.f3d.
        b.rescan = true
      end
    end
  elseif s and s.scan_chunk_idx ~= nil then
    s.scan_chunk_idx = nil
  end
  local dirty = b.dirty
  if not dirty then
    return 0
  end
  local total = #dirty
  local stop = total
  if perf.on("spread_bursts") and total > H.MAX_DIRTY_PER_TICK then
    stop = H.MAX_DIRTY_PER_TICK
    local rest = {}
    for i = stop + 1, total do
      rest[i - stop] = dirty[i]
    end
    b.dirty = rest
  else
    b.dirty = nil
  end
  M.counts.dirty = (M.counts.dirty or 0) + stop
  local si = world.surface().index
  local units = 0
  for i = 1, stop do
    local at = dirty[i]
    if at[1] == si then
      local x, y = at[2], at[3]
      if idx then
        local au = at[4]
        if au and au > 0 and idx.ent_chunk[au] then
          local ec = idx.ent_chunk[au]
          local och = idx.chunks[ec.ck]
          local oent = och and (ec.cat == "belts" and (och.belts[au] and och.belts[au][1]) or och[ec.cat][au])
          if oent and not oent.valid then
            if ec.cat == "belts" then
              och.belts[au] = nil
              och.dirty = true
              och.bc_stale = true
              idx.dirty_since_scan[ec.ck] = game.tick
            else
              och[ec.cat][au] = nil
            end
            idx.ent_chunk[au] = nil
          elseif at[5] and ec.cat ~= "belts" then
            -- retry_targets detected an un-evented belt near this actor: re-index chunks within REACH.
            if M and M.counts then
              M.counts.idx_fallbacks = (M.counts.idx_fallbacks or 0) + 1
            end
            local surf = world.surface()
            for rcx = floor((x - H.REACH) / 32), floor((x + H.REACH) / 32) do
              for rcy = floor((y - H.REACH) / 32), floor((y + H.REACH) / 32) do
                local rck = H.chunk_key(rcx * 32, rcy * 32)
                if idx.chunks[rck] then
                  local rch = IDX.index_chunk(idx, surf, rcx, rcy)
                  IDX.sync_b_bc(b, idx, rch, rck)
                  idx.dirty_since_scan[rck] = game.tick
                end
              end
            end
          end
        end
        for cx = floor((x - 2) / 32), floor((x + 2) / 32) do
          for cy = floor((y - 2) / 32), floor((y + 2) / 32) do
            local ck = H.chunk_key(cx * 32, cy * 32)
            local chunk = idx.chunks[ck]
            if chunk then
              if chunk.needs_reindex then
                chunk = IDX.index_chunk(idx, world.surface(), cx, cy)
                IDX.sync_b_bc(b, idx, chunk, ck)
              elseif chunk.dirty then
                IDX.rebuild_belt_list(idx, chunk, ck)
                IDX.sync_b_bc(b, idx, chunk, ck)
              end
            end
          end
        end
      elseif b.bc then
        for cx = floor((x - 2) / 32), floor((x + 2) / 32) do
          for cy = floor((y - 2) / 32), floor((y + 2) / 32) do
            b.bc[H.chunk_key(cx * 32, cy * 32)] = nil
          end
        end
      end
      if b.bt then
        for cx = floor((x - H.REACH) / 32), floor((x + H.REACH) / 32) do
          for cy = floor((y - H.REACH) / 32), floor((y + H.REACH) / 32) do
            local ck = H.chunk_key(cx * 32, cy * 32)
            local old_t = b.bt[ck]
            if old_t and old_t.a and b.actors and H.drop_actor then
              for _, au in ipairs(old_t.a) do
                local a = b.actors[au]
                if a and not (a[1] and a[1].valid) then
                  H.drop_actor(b, au, true)
                end
              end
            end
            b.bt[ck] = nil
          end
        end
      end
      local types = registry.belt_types()
      if #types > 0 then
        local r = H.REACH + 1.5
        local used_idx = false
        if idx then
          local cx0, cx1 = floor((x - r) / 32), floor((x + r) / 32)
          local cy0, cy1 = floor((y - r) / 32), floor((y + r) / 32)
          local all_ok = true
          for cx = cx0, cx1 do
            for cy = cy0, cy1 do
              if not idx.chunks[H.chunk_key(cx * 32, cy * 32)] then
                all_ok = false
                break
              end
            end
            if not all_ok then
              break
            end
          end
          if all_ok then
            used_idx = true
            for cx = cx0, cx1 do
              for cy = cy0, cy1 do
                local ck = H.chunk_key(cx * 32, cy * 32)
                local chunk = idx.chunks[ck]
                if chunk.needs_reindex then
                  chunk = IDX.index_chunk(idx, world.surface(), cx, cy)
                  IDX.sync_b_bc(b, idx, chunk, ck)
                elseif chunk.dirty then
                  IDX.rebuild_belt_list(idx, chunk, ck)
                  IDX.sync_b_bc(b, idx, chunk, ck)
                end
                local bl = chunk.belt_list
                units = units + 1
                for j = 1, #bl do
                  local rec = bl[j]
                  local u = rec[2]
                  if b.belts[u] then
                    local bx, by = rec[3], rec[4]
                    if bx >= x - r - 1.5 and bx <= x + r + 1.5 and by >= y - r - 1.5 and by <= y + r + 1.5 then
                      local ent = rec[1]
                      if ent.valid then
                        local box = ent.bounding_box
                        if box.right_bottom.x >= x - r and box.left_top.x <= x + r
                            and box.right_bottom.y >= y - r and box.left_top.y <= y + r then
                          b.reload[#b.reload + 1] = u
                        end
                      end
                    end
                  end
                end
              end
            end
          end
        end
        if not used_idx then
          local found = world.surface().find_entities_filtered({ area = { { x - r, y - r }, { x + r, y + r } }, type = types })
          units = units + H.FIND_UNITS + #found
          for _, belt in pairs(found) do
            local u = belt.unit_number
            if u and b.belts[u] then
              b.reload[#b.reload + 1] = u
            end
          end
        end
      end
      -- (A belt built or removed changes the scan; an inserter or drill only its neighbours' records.)
      if at[5] then
        if idx then
          if not b.rescan then
            idx.rescan_only_tracked = true
            idx.rescan_tick = game.tick
          end
          idx.dirty_since_scan[H.chunk_key(floor(x / 32) * 32, floor(y / 32) * 32)] = game.tick
        end
        b.rescan = true
      end
    end
  end
  return units
end

---------------------------------------------------------------------------------------------
-- Lanes: their kind and meta, the cheap check, the full read.

local function new_scan(f, r, delta_old)
  local sc = { fx = f.x, fy = f.y, r = r, tick = game.tick, chunks = {}, ci = 1, by = {}, top = -1 }
  if delta_old then
    sc.delta_old = delta_old
  end
  if options.trace_on() then
    sc.near, sc.tkey = options.near_now(), options.trace_key()
  end
  return sc
end

-- The unit numbers of the belts that feed a belt and of those it feeds (an underground's other end
-- among them).
local function neighbours_of(belt)
  local ins, outs = {}, {}
  if belt.type == "underground-belt" then
    local ok, other = pcall(get_ug_neighbour, belt)
    if ok and other and other.valid and other.unit_number then
      local list = belt.belt_to_ground_type == "input" and outs or ins
      list[#list + 1] = other.unit_number
    end
  end
  local ok, nb = pcall(get_belt_neighbours, belt)
  if ok and nb then
    for _, e in pairs(nb.inputs or {}) do
      if e.valid and e.unit_number then
        ins[#ins + 1] = e.unit_number
      end
    end
    for _, e in pairs(nb.outputs or {}) do
      if e.valid and e.unit_number then
        outs[#outs + 1] = e.unit_number
      end
    end
  end
  return ins, outs
end

-- area trace, over a finished scan: the belts within sc.near of the focus, then (breadth first, up to
-- `limit` units; the trace goes on next tick where it stopped) the belts feeding them back to their
-- origins, at most trace_hops belts back, then the belts those all feed trace_down belts on. sc.sel:
-- unit number -> true for every belt to load. tr: {q (indices), qi, h (index -> hops), phase, order}.
-- Returns the units spent and whether it finished.
local function trace_step(sc, limit)
  local tr = sc.tr
  local spent = 0
  if not tr then
    tr = { q = {}, qi = 1, h = {}, phase = 1, order = {} }
    sc.tr = tr
    sc.sel = {}
    local stop = sc.first[sc.near] or sc.first[sc.top + 1] or 1
    if sc.near > sc.top then
      stop = sc.n + 1
    end
    for j = 1, stop - 1 do
      tr.q[#tr.q + 1] = j
      tr.h[j] = 0
      tr.order[#tr.order + 1] = j
      sc.sel[sc.units[j]] = true
    end
    spent = spent + #tr.q * H.SCAN_UNITS
  end
  local hops = floor(tonumber(O.trace_hops) or 0)
  local down = floor(tonumber(O.trace_down) or 0)
  local idx, ents = sc.idx, sc.ents
  while spent < limit do
    if tr.qi > #tr.q then
      if tr.phase == 1 then
        -- Downstream from everything traced so far.
        tr.phase, tr.q, tr.qi = 2, {}, 1
        for _, j in ipairs(tr.order) do
          tr.q[#tr.q + 1] = j
          tr.h[j] = 0
        end
        tr.order = nil
        if down <= 0 then
          break
        end
      else
        break
      end
    end
    local j = tr.q[tr.qi]
    tr.qi = tr.qi + 1
    local h = tr.h[j]
    local bound = tr.phase == 1 and hops or down
    if (bound <= 0 or h < bound) and ents[j].valid then
      spent = spent + H.TARGET_UNITS
      local ins, outs = neighbours_of(ents[j])
      for _, u in ipairs(tr.phase == 1 and ins or outs) do
        local k = idx[u]
        if k and not sc.sel[u] then
          sc.sel[u] = true
          tr.h[k] = h + 1
          tr.q[#tr.q + 1] = k
          if tr.order then
            tr.order[#tr.order + 1] = k
          end
        end
      end
    else
      spent = spent + H.SKIP_UNITS
    end
  end
  local done = tr.phase == 2 and (tr.qi > #tr.q or down <= 0)
  if done then
    local n = 0
    for _ in pairs(sc.sel) do
      n = n + 1
    end
    sc.nsel = n
    M.counts.traced = n
    sc.tr = nil
  end
  return spent, done
end

-- (scan_incremental) The scan's rings flattened, nearest first, up to `limit` units: sc.fl the cursor (ring, k) and
-- the arrays being filled (the spare scan's when there is one: its index cleared of its units first, a slice at a
-- time too). Returns the units spent and whether it finished (sc.ents and the rest set, sc.by gone).
local function flatten_step(b, sc, limit)
  -- (Units a belt flattened, and a slot of the spare cleared: about 1 us a belt live, 2.1.24, as a unit is. Locals
  -- here: the file is at Lua's 200.)
  local FLAT_UNITS, CLEAR_UNITS = 1, 0.1
  local spent = 0
  local fl = sc.fl
  if not fl then
    local sp = b.spare
    b.spare = nil
    if sp and sp.ents and sp.idx then
      fl = { ring = 0, k = 1, n = 0, ents = sp.ents, units = sp.units, xs = sp.xs, ys = sp.ys, rings = sp.rings,
        first = sp.first, idx = sp.idx, old_n = sp.n or 0, old_top = sp.top or -1, ci = 1 }
    else
      fl = { ring = 0, k = 1, n = 0, ents = {}, units = {}, xs = {}, ys = {}, rings = {}, first = {}, idx = {},
        old_n = 0, old_top = -1, ci = 1 }
    end
    sc.fl = fl
  end
  -- The spare's index emptied of its units (each set below again if it is in this scan).
  local idx, units = fl.idx, fl.units
  local ci, old_n = fl.ci, fl.old_n
  while ci <= old_n do
    if spent >= limit then
      fl.ci = ci
      return spent, false
    end
    local last = math.min(old_n, ci + 255)
    for j = ci, last do
      idx[units[j]] = nil
    end
    spent = spent + (last - ci + 1) * CLEAR_UNITS
    ci = last + 1
  end
  fl.ci = ci
  local ents, xs, ys, rings, first = fl.ents, fl.xs, fl.ys, fl.rings, fl.first
  local by, top = sc.by, sc.top
  local n, ring, k = fl.n, fl.ring, fl.k
  while ring <= top do
    if k == 1 then
      first[ring] = n + 1
    end
    local bucket = by[ring]
    local m = bucket and #bucket or 0
    while k <= m do
      if spent >= limit then
        fl.n, fl.ring, fl.k = n, ring, k
        return spent, false
      end
      local last = math.min(m, k + 63)
      for x = k, last do
        local e = bucket[x]
        n = n + 1
        local unit = e[2]
        ents[n], units[n], xs[n], ys[n], rings[n] = e[1], unit, e[3], e[4], ring
        idx[unit] = n
      end
      spent = spent + (last - k + 1) * FLAT_UNITS
      k = last + 1
    end
    ring, k = ring + 1, 1
  end
  first[top + 1] = n + 1
  -- What the spare held past the new end: gone (a few ticks' worth at most; its units' index already cleared).
  for j = n + 1, fl.old_n do
    ents[j], units[j], xs[j], ys[j], rings[j] = nil, nil, nil, nil, nil
  end
  for r = top + 2, fl.old_top + 1 do
    first[r] = nil
  end
  spent = spent + math.max(0, fl.old_n - n) * CLEAR_UNITS
  sc.ents, sc.units, sc.xs, sc.ys, sc.rings, sc.first, sc.n, sc.idx = ents, units, xs, ys, rings, first, n, idx
  sc.by, sc.chunks, sc.fl = nil, nil, nil
  return spent, true
end

local function sort_scan_chunks(list, fx, fy)
  local fcx, fcy = fx / 32.0 - 0.5, fy / 32.0 - 0.5
  table.sort(list, function(a, b2)
    local da = (a[1] - fcx) * (a[1] - fcx) + (a[2] - fcy) * (a[2] - fcy)
    local db = (b2[1] - fcx) * (b2[1] - fcx) + (b2[2] - fcy) * (b2[2] - fcy)
    if da ~= db then
      return da < db
    end
    if a[1] ~= b2[1] then
      return a[1] < b2[1]
    end
    return a[2] < b2[2]
  end)
end

local function update_active_chunks(idx, new_active)
  if not idx then
    return
  end
  for key in pairs(new_active) do
    if not idx.active_chunks[key] then
      M.counts.idx_added = (M.counts.idx_added or 0) + 1
    end
  end
  for key in pairs(idx.active_chunks) do
    if not new_active[key] then
      M.counts.idx_dropped = (M.counts.idx_dropped or 0) + 1
    end
  end
  idx.active_chunks = new_active
end

-- Classifies new-scan chunks against old_sc's indexed chunk grid so clean interior and border
-- chunks are retained by chunk key without re-searching or copying old_sc.ents synchronously.
local function delta_retain_chunks(b, sc, old_sc, idx, fsc, new_active)
  local subs = H.fsr and O.fs_subs and storage.f3d.subs
  local draw = subs and options.draw_radius()
  local kept = subs and b.fsc or {}
  local ofx, ofy, r = old_sc.fx, old_sc.fy, sc.r
  local ocx0, ocx1 = floor((ofx - r) / 32), floor((ofx + r) / 32)
  local ocy0, ocy1 = floor((ofy - r) / 32), floor((ofy + r) / 32)
  local bc = b.bc
  local list, retain = {}, {}
  local retain_chunks, retain_skips = 0, 0
  local now = game.tick
  for cx = floor((sc.fx - r) / 32), floor((sc.fx + r) / 32) do
    for cy = floor((sc.fy - r) / 32), floor((sc.fy + r) / 32) do
      local key = H.chunk_key(cx * 32, cy * 32)
      local dist = subs and chunk_dist(cx, cy, sc.fx, sc.fy) or nil
      local want = not subs or dist < draw or subs[cx .. "," .. cy] or kept[key]
      if not want then
        M.counts.fs_unsubbed = (M.counts.fs_unsubbed or 0) + 1
      else
        if new_active then
          new_active[key] = true
        end
        if subs and dist >= draw then
          fsc[key] = true
        end
        local bcl = bc and bc[key] or nil
        local ch = idx and idx.chunks[key] or nil
        local can_retain = bcl ~= nil
            and cx >= ocx0 and cx <= ocx1 and cy >= ocy0 and cy <= ocy1
            and (not subs or chunk_dist(cx, cy, ofx, ofy) < draw or (old_sc.fsc and old_sc.fsc[key]))
            and (not idx or (ch ~= nil and not ch.needs_reindex and not ch.dirty
                and not ch.bc_stale and (idx.dirty_since_scan[key] or -1) < old_sc.tick))
        if not can_retain then
          list[#list + 1] = { cx, cy }
        elseif #(ch and ch.belt_list or bcl) == 0 then
          retain_chunks = retain_chunks + 1
          retain_skips = retain_skips + 1
          bcl.seen = now
          if ch then
            ch.seen = now
          end
        else
          retain_chunks = retain_chunks + 1
          local full_in = cx * 32 > sc.fx - r and (cx + 1) * 32 <= sc.fx + r
              and cy * 32 > sc.fy - r and (cy + 1) * 32 <= sc.fy + r
          retain[#retain + 1] = { cx, cy, key, full_in }
        end
      end
    end
  end
  if retain_chunks > 0 then
    M.counts.scan_retain_chunks = (M.counts.scan_retain_chunks or 0) + retain_chunks
    note_count("scan_retain_chunks", retain_chunks)
  end
  if retain_skips > 0 then
    M.counts.scan_retain_skips = (M.counts.scan_retain_skips or 0) + retain_skips
    note_count("scan_retain_skips", retain_skips)
  end
  return list, retain
end

local function build_scan_chunks(b, sc)
  local subs = H.fsr and O.fs_subs and storage.f3d.subs
  local draw = subs and options.draw_radius()
  local kept = subs and b.fsc or {}
  local fsc = subs and {} or nil
  local list = {}
  local idx = O.scan_chunk_idx and IDX.ensure(storage.f3d, world.surface()) or nil
  if idx then
    IDX.sync_bc_reset(b, idx)
  end
  local old_sc = sc.delta_old
  local idx_tracked_delta = false
  local opt034 = scan034()
  if idx and O.scan_delta and not old_sc and idx.rescan_only_tracked and not (opt034 and sc.periodic)
      and b.scan and b.scan.ents and b.scan.r == sc.r and not sc.near and not b.scan.near
      and not map.view_filter(true) and math.abs(sc.fx - b.scan.fx) < sc.r and math.abs(sc.fy - b.scan.fy) < sc.r then
    old_sc = b.scan
    idx_tracked_delta = true
  end
  if idx then
    idx.rescan_only_tracked = false
  end
  local use_delta = O.scan_delta and old_sc and old_sc.ents and old_sc.r == sc.r and not sc.near and not old_sc.near
      and (not b.rescan or idx_tracked_delta) and not map.view_filter(true)
      and not (opt034 and sc.periodic)
      and ((math.abs(sc.fx - old_sc.fx) <= 32 and math.abs(sc.fy - old_sc.fy) <= 32)
        or (idx and math.abs(sc.fx - old_sc.fx) < sc.r and math.abs(sc.fy - old_sc.fy) < sc.r))
  local new_active = idx and {} or nil
  if use_delta then
    if opt034 then
      local retain
      list, retain = delta_retain_chunks(b, sc, old_sc, idx, fsc, new_active)
      update_active_chunks(idx, new_active)
      sc.delta_old = nil
      sort_scan_chunks(list, sc.fx, sc.fy)
      if #retain > 1 then
        sort_scan_chunks(retain, sc.fx, sc.fy)
      end
      sc.list = list
      sc.retain = retain
      sc.ri = 1
      sc.rbi = 1
      sc.rc_belts = nil
      sc.fsc = fsc
      M.counts.scan_delta = (M.counts.scan_delta or 0) + 1
      M.counts.scan_delta_chunks = (M.counts.scan_delta_chunks or 0) + #list
      return
    end
    local ofx, ofy, r = old_sc.fx, old_sc.fy, sc.r
    local perim = {}
    local bc = b.bc
    for cx = floor((sc.fx - r) / 32), floor((sc.fx + r) / 32) do
      for cy = floor((sc.fy - r) / 32), floor((sc.fy + r) / 32) do
        local key = H.chunk_key(cx * 32, cy * 32)
        local want = not subs or chunk_dist(cx, cy, sc.fx, sc.fy) < draw or subs[cx .. "," .. cy] or kept[key]
        if want then
          if new_active then
            new_active[key] = true
          end
          if subs and chunk_dist(cx, cy, sc.fx, sc.fy) >= draw then
            fsc[key] = true
          end
          local in_old = cx * 32 > ofx - r and (cx + 1) * 32 <= ofx + r and cy * 32 > ofy - r and (cy + 1) * 32 <= ofy + r
          local had_old = not subs or chunk_dist(cx, cy, ofx, ofy) < draw or (old_sc.fsc and old_sc.fsc[key])
          local idx_clean = not idx or (idx.chunks[key] ~= nil and not idx.chunks[key].needs_reindex
              and (idx.dirty_since_scan[key] or -1) < old_sc.tick)
          if not (in_old and had_old and idx_clean and bc and bc[key]) then
            list[#list + 1] = { cx, cy }
            perim[key] = true
          end
        else
          M.counts.fs_unsubbed = (M.counts.fs_unsubbed or 0) + 1
        end
      end
    end
    for j = 1, old_sc.n or 0 do
      local e, u, bx, by = old_sc.ents[j], old_sc.units[j], old_sc.xs[j], old_sc.ys[j]
      if e and e.valid then
        local cx, cy = floor(bx / 32), floor(by / 32)
        local ck = H.chunk_key(cx * 32, cy * 32)
        if not perim[ck] and (not subs or chunk_dist(cx, cy, sc.fx, sc.fy) < draw or (fsc and fsc[ck])) then
          local dx, dy = bx - sc.fx, by - sc.fy
          local ring = floor(math.max(dx < 0 and -dx or dx, dy < 0 and -dy or dy))
          if ring < r then
            local bucket = sc.by[ring]
            if not bucket then
              bucket = {}
              sc.by[ring] = bucket
              if ring > sc.top then
                sc.top = ring
              end
            end
            bucket[#bucket + 1] = { e, u, bx, by }
          end
        end
      end
    end
    for key, at in pairs(old_sc.tm or {}) do
      if not perim[key] then
        sc.tm = sc.tm or {}
        sc.tm[key] = at
      end
    end
    update_active_chunks(idx, new_active)
    sc.delta_old = nil
    sort_scan_chunks(list, sc.fx, sc.fy)
    sc.list = list
    sc.fsc = fsc
    M.counts.scan_delta = (M.counts.scan_delta or 0) + 1
    M.counts.scan_delta_chunks = (M.counts.scan_delta_chunks or 0) + #list
    return
  end
  sc.delta_old = nil
  for cx = floor((sc.fx - sc.r) / 32), floor((sc.fx + sc.r) / 32) do
    for cy = floor((sc.fy - sc.r) / 32), floor((sc.fy + sc.r) / 32) do
      local key = (subs or new_active) and H.chunk_key(cx * 32, cy * 32) or nil
      if not subs or chunk_dist(cx, cy, sc.fx, sc.fy) < draw then
        list[#list + 1] = { cx, cy }
        if new_active then
          new_active[key] = true
        end
      else
        if subs[cx .. "," .. cy] or kept[key] then
          list[#list + 1] = { cx, cy }
          fsc[key] = true
          if new_active then
            new_active[key] = true
          end
        else
          M.counts.fs_unsubbed = (M.counts.fs_unsubbed or 0) + 1
        end
      end
    end
  end
  update_active_chunks(idx, new_active)
  sort_scan_chunks(list, sc.fx, sc.fy)
  sc.list = list
  sc.fsc = fsc
end

-- Resolves the cached belt list for a retained chunk, rebuilding via IDX if dirtied mid-scan.
local function resolve_retain_belts(b, sc, idx, surface, rc, finds_left)
  local key = rc[3]
  if idx then
    local ch = idx.chunks[key]
    if not ch or ch.needs_reindex then
      if finds_left <= 0 then
        return nil, 0, 0, true
      end
      local belts, cu = chunk_belts(b, surface, rc[1], rc[2], sc.periodic)
      return belts, (cu > 0 and cu or 1), (cu > 0 and 1 or 0), false
    end
    if ch.dirty then
      IDX.rebuild_belt_list(idx, ch, key)
    end
    ch.seen = game.tick
    return IDX.sync_b_bc(b, idx, ch, key), 1, 0, false
  end
  local belts = b.bc and b.bc[key] or nil
  if not belts then
    if finds_left <= 0 then
      return nil, 0, 0, true
    end
    local cu
    belts, cu = chunk_belts(b, surface, rc[1], rc[2], sc.periodic)
    return belts, cu + H.FIND_UNITS, (cu > 0 and 1 or 0), false
  end
  belts.seen = game.tick
  return belts, 1, 0, false
end

-- Buckets retained clean chunks into sc.by rings incrementally under scan_step's budget.
local function retain_step(b, sc, surface, budget_left, finds_left, seen)
  local retain = sc.retain
  if not retain or (sc.ri or 1) > #retain or budget_left <= 0 then
    return 0, 0
  end
  local idx = O.scan_chunk_idx and IDX.ensure(storage.f3d, surface) or nil
  local has_idx = idx ~= nil
  local fx, fy, sr = sc.fx, sc.fy, sc.r
  local by = sc.by
  local spent, finds = 0, 0
  local visits, skips = 0, 0
  local ri, rbi = sc.ri or 1, sc.rbi or 1
  local nret = #retain
  while ri <= nret and spent < budget_left do
    local rc = retain[ri]
    local belts = sc.rc_belts
    if not belts then
      local cu, cf, pause
      belts, cu, cf, pause = resolve_retain_belts(b, sc, idx, surface, rc, finds_left - finds)
      spent = spent + cu
      finds = finds + cf
      if pause then
        break
      end
      if #belts > 0 and unexplored(b, surface, rc[1], rc[2]) then
        belts = {}
      end
      sc.rc_belts = belts
      rbi = 1
    end
    local m = #belts
    local full_in = rc[4] and not seen
    while rbi <= m and spent < budget_left do
      local last = math.min(m, rbi + 63)
      for x = rbi, last do
        local e = belts[x]
        if has_idx or (e[1] and e[1].valid) then
          local bx, byp = e[3], e[4]
          local dx, dy = bx - fx, byp - fy
          local ring = floor(math.max(dx < 0 and -dx or dx, dy < 0 and -dy or dy))
          if (full_in or ring < sr) and (not seen or seen(bx, byp)) and not (e[5] and left_out(sc, surface, bx, byp)) then
            local bucket = by[ring]
            if not bucket then
              bucket = {}
              by[ring] = bucket
              if ring > sc.top then
                sc.top = ring
              end
            end
            bucket[#bucket + 1] = e
          end
        end
      end
      local batch_n = last - rbi + 1
      visits = visits + batch_n
      if has_idx then
        skips = skips + batch_n
      end
      spent = spent + batch_n * H.SCAN_UNITS
      rbi = last + 1
    end
    if rbi > m then
      sc.rc_belts = nil
      ri = ri + 1
      rbi = 1
    end
  end
  sc.ri, sc.rbi = ri, rbi
  if visits > 0 then
    M.counts.scan_retain_visits = (M.counts.scan_retain_visits or 0) + visits
    note_count("scan_retain_visits", visits)
  end
  if skips > 0 then
    M.counts.scan_retain_skips = (M.counts.scan_retain_skips or 0) + skips
    note_count("scan_retain_skips", skips)
  end
  return spent, finds
end

-- Scans up to `limit` units: returns the units spent and whether it finished. Once a scan has been
-- taken, at most SCAN_FINDS a tick of its chunks are searched afresh (chunk_belts' lists expire
-- together, CHUNK_REFRESH after a load: a scan again then found 10-20 chunks on one tick, 30-85 ms
-- at -62,-26); the first scan reads as many as the units allow.
local function scan_step(b, sc, limit)
  local surface = world.surface()
  local spent = 0
  local walk_finds = options.walk_finds_cap(math.max(H.SCAN_FINDS, floor(tonumber(O.walk_scan_finds) or 2)))
  local most = not b.scan and math.huge or (options.walk_finds_cap(2) == 1 and 1 or (sc.lead_moved and walk_finds or H.SCAN_FINDS))
  if O.scan_chunk_idx then
    local idx = IDX.ensure(storage.f3d, surface)
    IDX.sync_bc_reset(b, idx)
    if b.scan and idx and idx.bc_populated then
      most = math.max(most, 8)
    end
  end
  local finds = 0
  if not sc.list then
    -- The chunks the square touches. (Full-view, fs_subs: past the draw window only the chunks the client
    -- subscribes, and those taken so by the scan before while they stay in the square: sc.fsc, bs.fsc.)
    build_scan_chunks(b, sc)
  end
  -- (The remote view's filter as the game is now, not its module-local cache: what is read goes in
  -- storage.)
  local seen = map.view_filter(true)
  -- (scan_incremental: a belt put in its ring priced at 0.75 units, about what it costs live; SCAN_UNITS before.)
  local per_belt = O.scan_incremental and 0.75 or H.SCAN_UNITS
  local idx_on = O.scan_chunk_idx
  while spent < limit and sc.ci <= #sc.list do
    local c = sc.list[sc.ci]
    sc.ci = sc.ci + 1
    local belts, u = chunk_belts(b, surface, c[1], c[2], sc.periodic)
    if idx_on then
      spent = spent + (u > 0 and u or 1)
    else
      spent = spent + u + H.FIND_UNITS
    end
    if u > 0 then
      finds = finds + 1
    end
    if #belts > 0 and unexplored(b, surface, c[1], c[2]) then
      belts = {}
    end
    for _, e in ipairs(belts) do
      local dx, dy = e[3] - sc.fx, e[4] - sc.fy
      local ring = floor(math.max(dx < 0 and -dx or dx, dy < 0 and -dy or dy))
      if ring < sc.r and (not seen or seen(e[3], e[4])) and not (e[5] and left_out(sc, surface, e[3], e[4])) then
        local bucket = sc.by[ring]
        if not bucket then
          bucket = {}
          sc.by[ring] = bucket
          if ring > sc.top then
            sc.top = ring
          end
        end
        bucket[#bucket + 1] = e
        spent = spent + per_belt
      end
    end
    if finds >= most then
      break
    end
  end
  if sc.retain and sc.ri <= #sc.retain and spent < limit then
    local rs, rf = retain_step(b, sc, surface, limit - spent, most - finds, seen)
    spent = spent + rs
    finds = finds + rf
  end
  if sc.ci <= #sc.list or (sc.retain and sc.ri <= #sc.retain) then
    return spent, false
  end
  if O.scan_incremental and not sc.flat_waited then
    -- (scan_incremental: flattened over as many ticks as the units allow, FLAT_UNITS a belt, into the arrays of
    -- the scan before last where there is one (b.spare: nothing holds them any more), what they held past the
    -- new end cleared as it goes. take_scan the tick after the last of it, not on top of it. All at once
    -- before: 16-27 ms on Zenith Test's square with the collector out of the way.)
    if not sc.ents then
      local tf = profile.start()
      local u, done = H.flatten_step(b, sc, limit - spent)
      spent = spent + u
      profile.stop("bsc.flat", tf)
      if not done then
        return spent, false
      end
    end
    sc.flat_waited = true
    return spent, false
  elseif not sc.ents then
    local tf = profile.start()
    -- Flattened nearest ring first, with where each ring starts.
    local ents, units, xs, ys, rings, first = {}, {}, {}, {}, {}, {}
    for ring = 0, sc.top do
      first[ring] = #ents + 1
      for _, e in ipairs(sc.by[ring] or {}) do
        local j = #ents + 1
        ents[j], units[j], xs[j], ys[j], rings[j] = e[1], e[2], e[3], e[4], ring
      end
    end
    first[sc.top + 1] = #ents + 1
    local idx = {}
    for j = 1, #ents do
      idx[units[j]] = j
    end
    sc.ents, sc.units, sc.xs, sc.ys, sc.rings, sc.first, sc.n, sc.idx = ents, units, xs, ys, rings, first, #ents, idx
    sc.by, sc.chunks = nil, nil
    spent = spent + #ents * H.SCAN_UNITS
    profile.stop("bsc.flat", tf)
  end
  -- (area trace: the belts to load, traced from the near square.)
  if sc.near and not sc.nsel then
    local u, done = trace_step(sc, limit - spent)
    spent = spent + u
    if not done then
      return spent, false
    end
  end
  sc.list, sc.retain, sc.ri, sc.rbi, sc.rc_belts = nil, nil, nil, nil, nil
  return spent, true
end

-- Slices take_scan() belt drops and chunk/actor cache pruning across ticks (take_slice).

local function prune_orphan_machines(b)
  if not b.machines then
    return
  end
  local used = {}
  for _, u in ipairs(b.alist or {}) do
    local a = b.actors and b.actors[u]
    if a and a[14] then
      used[a[14]] = true
    end
  end
  local mdrop = {}
  for ou in pairs(b.machines) do
    if not used[ou] then
      mdrop[#mdrop + 1] = ou
    end
  end
  for i = 1, #mdrop do
    local ou = mdrop[i]
    b.machines[ou] = nil
    if H.inv_cache then
      H.inv_cache[ou] = nil
    end
  end
end

local function prune_step(b, p)
  local did = false
  local dq = b.drop_q
  if dq then
    did = true
    local i = b.drop_i or 1
    local n = #dq
    local cap = M.drop_slice or math.max(H.DROP_MIN, math.min(H.DROP_MAX, floor(math.max(0, budget.left()))))
    local stop = math.min(n, i + cap - 1)
    while i <= stop do
      H.drop_belt(b, dq[i], p)
      i = i + 1
    end
    if i > n then
      b.drop_q, b.drop_i = nil, nil
    else
      b.drop_i = i
    end
  end
  local pr = b.prune
  if pr then
    did = true
    local budget_n = H.PRUNE
    if pr.bc and pr.bci <= #pr.bc then
      local stop = math.min(#pr.bc, pr.bci + budget_n - 1)
      local idx = O.scan_chunk_idx and storage.f3d and storage.f3d.scan_chunk_idx or nil
      if b.bc then
        local guard_active = scan034() and idx ~= nil
        for i = pr.bci, stop do
          local ck = pr.bc[i]
          if not (guard_active and idx.active_chunks[ck]) then
            b.bc[ck] = nil
            if idx and not idx.active_chunks[ck] then
              IDX.drop_chunk(idx, ck)
            end
          end
        end
      end
      budget_n = budget_n - (stop - pr.bci + 1)
      pr.bci = stop + 1
    end
    if budget_n > 0 and pr.bt and pr.bti <= #pr.bt then
      local stop = math.min(#pr.bt, pr.bti + budget_n - 1)
      if b.bt then
        for i = pr.bti, stop do
          b.bt[pr.bt[i]] = nil
        end
      end
      budget_n = budget_n - (stop - pr.bti + 1)
      pr.bti = stop + 1
    end
    if budget_n > 0 and pr.rt and pr.rti <= #pr.rt then
      local stop = math.min(#pr.rt, pr.rti + budget_n - 1)
      if b.retry then
        for i = pr.rti, stop do
          b.retry[pr.rt[i]] = nil
        end
      end
      budget_n = budget_n - (stop - pr.rti + 1)
      pr.rti = stop + 1
    end
    if budget_n > 0 and pr.ac and pr.aci <= #pr.ac then
      local opt034 = scan034()
      local live
      if opt034 then
        local aver = b.aver or 0
        if not pr.live or pr.live_aver ~= aver then
          live = {}
          for _, t in pairs(b.bt or {}) do
            for _, u in ipairs(t.a or {}) do
              live[u] = true
            end
          end
          pr.live = live
        else
          live = pr.live
        end
      else
        live = {}
        for _, t in pairs(b.bt or {}) do
          for _, u in ipairs(t.a or {}) do
            live[u] = true
          end
        end
      end
      local stop = math.min(#pr.ac, pr.aci + budget_n - 1)
      for i = pr.aci, stop do
        local u = pr.ac[i]
        if not live[u] then
          if H.drop_actor then
            H.drop_actor(b, u, false)
          else
            if b.actors[u] and H.unindex_actor_belt then
              H.unindex_actor_belt(b, u, b.actors[u])
            end
            b.actors[u] = nil
            if H.anchor then H.anchor.drop_actor(b, u) end
            b.aver = (b.aver or 0) + 1
          end
        end
      end
      if opt034 then
        pr.live_aver = b.aver or 0
      end
      pr.aci = stop + 1
      if pr.aci > #pr.ac then
        pr.live = nil
        pr.live_aver = nil
        local list, seen = {}, {}
        for _, u in ipairs(b.alist) do
          if b.actors[u] then
            H.enlist(list, seen, u)
          end
        end
        b.alist, b.aseen = list, seen
        prune_orphan_machines(b)
        if H.anchor then H.anchor.prune_orphans(b) end
      end
    end
    if (not pr.bc or pr.bci > #pr.bc) and (not pr.bt or pr.bti > #pr.bt)
        and (not pr.rt or pr.rti > #pr.rt) and (not pr.ac or pr.aci > #pr.ac) then
      b.prune = nil
    end
  end
  if did then
    M.counts.take_slices = (M.counts.take_slices or 0) + 1
  end
end

-- A finished scan taken: loaded belts outside it dropped; the load pointer kept past inner loaded rings.
local function scan_cap_edge(b, sc, c)
  local keep = sc.r
  local edge = nil
  if c < math.huge then
    -- Items + lanes of the loaded lanes, ring by ring, and the cap's edge kept or moved.
    local cum, total = {}, 0
    for ring = 0, sc.top do
      for j = sc.first[ring], sc.first[ring + 1] - 1 do
        local unit = sc.units[j]
        if b.belts[unit] then
          for i = 1, LANE_KEYS do
            local rec = b.lanes[unit * LANE_KEYS + i]
            if rec then
              total = total + rec[1] + 1
            end
          end
        end
      end
      cum[ring] = total
    end
    edge = b.edge
    if edge then
      if (cum[edge - 1] or total) > c * H.KEEP then
        edge = nil
        for ring = 0, sc.top do
          if cum[ring] > c then
            edge = ring + 1
            break
          end
        end
      elseif (cum[edge - 1] or total) < c * H.GROW then
        edge = nil
      end
    end
    if not edge and O.take_slice then
      for ring = 0, sc.top do
        if cum[ring] > c then
          edge = ring + 1
          break
        end
      end
    end
    -- (Full-view: the cap's edge never inside the draw window.)
    if edge and H.fsr then
      edge = math.max(edge, options.draw_radius())
    end
    keep = math.min(sc.r, (edge or sc.r) + H.DROP)
    -- (Full-view, W6: what this client holds, for the others' share of fs_cap.)
    if H.fsr then
      b.fsu = edge and (cum[edge - 1] or total) or total
    end
  end
  b.edge = edge
  return keep
end

local function prune_scan_caches(b, sc, margin, ttl_pad, cttl, drop, p, c)
  local sel = sc.sel
  local pad = ceil(margin / 32)
  local cx0, cx1 = floor((sc.fx - sc.r) / 32) - 1 - pad, floor((sc.fx + sc.r) / 32) + 1 + pad
  local cy0, cy1 = floor((sc.fy - sc.r) / 32) - 1 - pad, floor((sc.fy + sc.r) / 32) + 1 + pad
  local cpad = cttl > 0 and math.max(pad, ceil((margin + math.max(ttl_pad, 64)) / 32)) or ceil((margin + ttl_pad) / 32)
  local ccx0, ccx1 = floor((sc.fx - sc.r) / 32) - 1 - cpad, floor((sc.fx + sc.r) / 32) + 1 + cpad
  local ccy0, ccy1 = floor((sc.fy - sc.r) / 32) - 1 - cpad, floor((sc.fy + sc.r) / 32) + 1 + cpad
  local function outside(key)
    local cx, cy = floor(key / 65536) - 32768, key % 65536 - 32768
    return cx < cx0 or cx > cx1 or cy < cy0 or cy > cy1
  end
  local function cache_drop(key, entry)
    if not outside(key) then
      return false
    end
    local cx, cy = floor(key / 65536) - 32768, key % 65536 - 32768
    if cx >= ccx0 and cx <= ccx1 and cy >= ccy0 and cy <= ccy1 then
      if ttl_pad > 0 then
        return false
      end
      if cttl > 0 and entry then
        local seen = entry.seen or entry.tick
        if seen and sc.tick - seen < cttl then
          return false
        end
      end
    end
    return true
  end
  if not O.take_slice then
    b.drop_q, b.drop_i, b.prune = nil, nil, nil
    for _, unit in ipairs(drop) do
      H.drop_belt(b, unit, p)
    end
    if b.bc then
      local idx = O.scan_chunk_idx and storage.f3d and storage.f3d.scan_chunk_idx or nil
      for key, list in pairs(b.bc) do
        if cache_drop(key, list) then
          b.bc[key] = nil
          if idx and not idx.active_chunks[key] then
            IDX.drop_chunk(idx, key)
          end
        end
      end
    end
    if b.bt then
      local gone, kept = {}, {}
      for key, t in pairs(b.bt) do
        if cache_drop(key, t) then
          b.bt[key] = nil
          for _, u in ipairs(t.a or {}) do
            gone[#gone + 1] = u
          end
        else
          for _, u in ipairs(t.a or {}) do
            kept[u] = true
          end
        end
      end
      local pruned = false
      for _, u in ipairs(gone) do
        if not kept[u] then
          if H.drop_actor then
            H.drop_actor(b, u, false)
          else
            if b.actors[u] and H.unindex_actor_belt then
              H.unindex_actor_belt(b, u, b.actors[u])
            end
            b.actors[u] = nil
            if H.anchor then H.anchor.drop_actor(b, u) end
            b.aver = (b.aver or 0) + 1
          end
          pruned = true
        end
      end
      if b.retry then
        local rdrop = {}
        for u, ent in pairs(b.retry) do
          if outside(ent[2]) then
            rdrop[#rdrop + 1] = u
          end
        end
        for _, u in ipairs(rdrop) do
          b.retry[u] = nil
        end
      end
      if pruned then
        local list, seen = {}, {}
        for _, u in ipairs(b.alist) do
          if b.actors[u] then
            H.enlist(list, seen, u)
          end
        end
        b.alist, b.aseen = list, seen
        prune_orphan_machines(b)
        if H.anchor then H.anchor.prune_orphans(b) end
      end
    end
    b.scan, b.load_i, b.load_total = sc, 1, 0
    return
  end
  b.drop_q = #drop > 0 and drop or nil
  b.drop_i = #drop > 0 and 1 or nil
  local bc_drop, bt_drop, rt_drop, ac_drop = {}, {}, {}, {}
  if b.bc then
    for key, list in pairs(b.bc) do
      if cache_drop(key, list) then
        bc_drop[#bc_drop + 1] = key
      end
    end
    table.sort(bc_drop)
  end
  if b.bt then
    local gone, kept = {}, {}
    for key, t in pairs(b.bt) do
      if cache_drop(key, t) then
        bt_drop[#bt_drop + 1] = key
        for _, u in ipairs(t.a or {}) do
          gone[#gone + 1] = u
        end
      else
        for _, u in ipairs(t.a or {}) do
          kept[u] = true
        end
      end
    end
    table.sort(bt_drop)
    local gseen = {}
    for _, u in ipairs(gone) do
      if not kept[u] and not gseen[u] then
        gseen[u] = true
        ac_drop[#ac_drop + 1] = u
      end
    end
    table.sort(ac_drop)
    if b.retry then
      for u, ent in pairs(b.retry) do
        if outside(ent[2]) then
          rt_drop[#rt_drop + 1] = u
        end
      end
      table.sort(rt_drop)
    end
  end
  -- (prune_carry) The actors the last list hadn't come to: their chunks' lists are gone already, so no later scan finds them.
  -- (The chunks and spots it hadn't come to are still in b.bc, b.bt and b.retry: found again above.)
  local was = O.prune_carry and b.prune
  if was and was.ac and was.aci <= #was.ac then
    local listed = {}
    for _, u in ipairs(ac_drop) do
      listed[u] = true
    end
    for i = was.aci, #was.ac do
      local u = was.ac[i]
      if b.actors[u] and not listed[u] then
        listed[u] = true
        ac_drop[#ac_drop + 1] = u
        M.counts.prune_carried = (M.counts.prune_carried or 0) + 1
      end
    end
  end
  if #bc_drop > 0 or #bt_drop > 0 or #rt_drop > 0 or #ac_drop > 0 then
    b.prune = { bc = bc_drop, bci = 1, bt = bt_drop, bti = 1, rt = rt_drop, rti = 1, ac = ac_drop, aci = 1 }
  else
    b.prune = nil
  end
  -- Skip inner rings that are already completely loaded instead of resetting b.load_i = 1.
  local start_i, start_total = 1, 0
  local units, ents, belts, lanes = sc.units, sc.ents, b.belts, b.lanes
  local stop = math.min(sc.r, b.edge or sc.r)
  local n = sc.n
  while start_i <= n do
    local ring = sc.rings[start_i]
    if ring >= stop then
      break
    end
    local unit = units[start_i]
    if not belts[unit] and (not sel or sel[unit]) and ents[start_i].valid then
      break
    end
    if c < math.huge and belts[unit] then
      for i = 1, LANE_KEYS do
        local rec = lanes[unit * LANE_KEYS + i]
        if rec then
          start_total = start_total + rec[1] + 1
        end
      end
    end
    start_i = start_i + 1
  end
  b.scan, b.load_i, b.load_total = sc, start_i, start_total
end

local function take_scan(b, sc, p)
  local inside = sc.idx
  local c = options.cap(M.max_items)
  -- (Full-view: the far chunks this scan took, kept for the next while they stay in the square.)
  b.fsc = sc.fsc
  local tt = profile.start()
  local keep = scan_cap_edge(b, sc, c)
  profile.stop("bsc.cum", tt)
  tt = profile.start()
  local old_sc = b.scan
  -- (scan_incremental: the scan this one replaces, its arrays filled again by the next one's flatten_step.)
  if O.scan_incremental and old_sc and old_sc ~= sc then
    old_sc.ents = {}
    b.spare = old_sc
  else
    b.spare = nil
  end
  local margin, ttl, ttl_pad, cttl = 0, 0, 0, 0
  if not sc.sel and keep >= sc.r and not b.cut and not (old_sc and sc.r < old_sc.r) then
    margin = math.max(0, floor(tonumber(O.drop_margin) or 0))
    ttl = math.max(0, floor(tonumber(O.drop_ttl) or 0))
    ttl_pad = ttl > 0 and math.max(0, floor(tonumber(O.drop_ttl_margin) or 0)) or 0
    cttl = math.max(0, floor(tonumber(O.cache_ttl) or 0))
  end
  local drop = {}
  local sel = sc.sel
  -- (built_now: a belt loaded on its event after this scan began isn't in it; the scan asked for then finds it.
  -- Those loaded before it began were seen by it: forgotten here.)
  local direct = b.direct
  local out_at = b.out_at
  -- (Another team's belt is kept in the square alone: past it no scan looks whether it is still in sight.)
  local several = teams.on()
  for unit, rec in pairs(b.belts) do
    local j = inside[unit]
    if not j and direct and (direct[unit] or -1) >= sc.tick then
      M.counts.direct_kept = (M.counts.direct_kept or 0) + 1
      if out_at then
        out_at[unit] = nil
      end
    elseif j then
      if sc.rings[j] >= keep or (sel and not sel[unit]) then
        drop[#drop + 1] = unit
        if out_at then
          out_at[unit] = nil
        end
      elseif out_at then
        out_at[unit] = nil
      end
    else
      local dx, dy = rec[2] - sc.fx, rec[3] - sc.fy
      local dist = math.max(dx < 0 and -dx or dx, dy < 0 and -dy or dy)
      if several and rec[1].valid and teams.other(rec[1]) then
        if out_at then
          out_at[unit] = nil
        end
        drop[#drop + 1] = unit
      elseif margin > 0 and dist >= sc.r and dist < sc.r + margin then
        if out_at then
          out_at[unit] = nil
        end
      elseif ttl > 0 and ttl_pad > 0 and dist >= sc.r + margin and dist < sc.r + margin + ttl_pad then
        if not out_at then
          out_at = {}
          b.out_at = out_at
        end
        local since = out_at[unit]
        if not since then
          out_at[unit] = sc.tick
          M.counts.ttl_kept = (M.counts.ttl_kept or 0) + 1
        elseif sc.tick - since < ttl then
          M.counts.ttl_kept = (M.counts.ttl_kept or 0) + 1
        else
          out_at[unit] = nil
          drop[#drop + 1] = unit
          M.counts.ttl_expired = (M.counts.ttl_expired or 0) + 1
        end
      else
        if out_at then
          out_at[unit] = nil
        end
        drop[#drop + 1] = unit
      end
    end
  end
  if out_at and next(out_at) == nil then
    b.out_at = nil
  end
  if direct then
    local left = false
    for unit, t in pairs(direct) do
      if t < sc.tick then
        direct[unit] = nil
      else
        left = true
      end
    end
    if not left then
      b.direct = nil
    end
  end
  table.sort(drop)
  profile.stop("bsc.drop", tt)
  tt = profile.start()
  -- The chunk caches outside the square (its belts, bs.bc; the belts inserters and drills use, bs.bt)
  -- and the actors those listed are forgotten: they only grew as the focus moved, every actor checked
  -- every update. (A chunk either side too: a neighbour's targets are looked up where it stands.
  -- Found again when the square comes back. Order-free: the same whatever pairs gives.)
  prune_scan_caches(b, sc, margin, ttl_pad, cttl, drop, p, c)
  if O.scan_chunk_idx and storage.f3d and storage.f3d.scan_chunk_idx then
    local dss = storage.f3d.scan_chunk_idx.dirty_since_scan
    if dss then
      local keep = {}
      for ck, t in pairs(dss) do
        if type(t) == "number" and t >= sc.tick then
          keep[ck] = t
        end
      end
      storage.f3d.scan_chunk_idx.dirty_since_scan = keep
    end
  end
  profile.stop("bsc.rest", tt)
  b.wver = (b.wver or 0) + 1
  b.wlver = (b.wlver or 0) + 1
  M.counts.scans = M.counts.scans + 1
  local scan_age = math.max(0, game.tick - (sc.tick or game.tick))
  note_max("age_scan_max", scan_age)
  if scan034() and scan_age > (M.counts.age_scan_max or 0) then
    M.counts.age_scan_max = scan_age
  end
  return #drop
end

-- The unit numbers of the belts a belt feeds (an underground entrance's exit too).
local function outputs_of(belt)
  local outs = {}
  local ug_other, ug_checked = nil, false
  if belt.type == "underground-belt" and belt.belt_to_ground_type == "input" then
    ug_checked = true
    local ok, other = pcall(get_ug_neighbour, belt)
    if ok and other and other.valid and other.unit_number then
      ug_other = other
      outs[#outs + 1] = other.unit_number
    end
  end
  local ok, nb = pcall(get_belt_neighbours, belt)
  if ok and nb then
    for _, e in pairs(nb.outputs or {}) do
      if e.valid and e.unit_number then
        outs[#outs + 1] = e.unit_number
      end
    end
  end
  return outs, (ok and nb or false), ug_other, ug_checked
end

-- Loads the scan's belt j0 after the unloaded belts of the scan it leads into, and those after the
-- ones they lead into (depth first, within the ring `stop`), so that a lane is loaded after the one
-- it feeds: a lane whose next isn't loaded yet leads out of what is sent, which the client can only
-- hold where it was read, while one whose feeder isn't loaded yet only misses what comes in, which
-- the feeder's load reads again. Up to `limit` units (at least one belt). Returns the units spent
-- and whether j0 was loaded.
local function load_chain(b, sc, j0, stop, limit, p)
  local spent = 0
  local order, seen, pre_map = {}, { [j0] = true }, {}
  local stack = { { j0 } }
  local node_cap = math.max(8, floor((limit or 0) / math.max(1, H.TARGET_UNITS)))
  local nodes = 0
  while #stack > 0 do
    local top = stack[#stack]
    if not top[2] then
      local kids = {}
      top[2], top[3] = kids, 1
      local tj = top[1]
      local belt = sc.ents[tj]
      if belt.valid then
        nodes = nodes + 1
        spent = spent + H.TARGET_UNITS
        local outs, nb_res, ug_other, ug_checked = outputs_of(belt)
        pre_map[tj] = { nb = nb_res, ug = ug_other or false, ug_checked = ug_checked }
        if nodes < node_cap then
          for _, u in ipairs(outs) do
            local j = sc.idx and sc.idx[u]
            if j and not seen[j] and not b.belts[u] and sc.rings[j] < stop and sc.ents[j].valid and (not sc.sel or sc.sel[u]) then
              seen[j] = true
              kids[#kids + 1] = j
            end
          end
        end
      end
    end
    local kids = top[2]
    if top[3] <= #kids and nodes < node_cap then
      stack[#stack + 1] = { kids[top[3]] }
      top[3] = top[3] + 1
    else
      stack[#stack] = nil
      order[#order + 1] = top[1]
    end
  end
  for x, j in ipairs(order) do
    if x > 1 and spent >= limit then
      return spent, false
    end
    local unit = sc.units[j]
    local belt = sc.ents[j]
    if not b.belts[unit] and belt.valid then
      spent = spent + H.load_belt(b, belt, unit, sc.xs[j], sc.ys[j], p, pre_map[j])
    end
  end
  return spent, true
end

-- Loads belts nearest first, up to `limit` units: the next unloaded belts of the scan (each after
-- those it leads into within CHAIN_RINGS rings further out: load_chain). Returns the units spent.
local function load_step(b, limit, p)
  local sc = b.scan
  if not sc then
    return 0
  end
  local spent = 0
  local c = options.cap(M.max_items)
  local stop = math.min(sc.r, b.edge or sc.r)
  local j = b.load_i or 1
  -- (With the cap: items + lanes of the loaded lanes passed so far, ring by ring.)
  local total = b.load_total or 0
  -- (Full-view: a call that starts inside the draw window stops at its edge, the far part under its own limit
  -- (load_limit_now); far loads stop once fs_parts parts' worth of them wait to be sent, bs.fsp.)
  local far_from = H.fsr and options.draw_radius() or nil
  local near_start = far_from and j <= sc.n and sc.rings[j] < far_from
  local fs_room = far_from and math.max(1, tonumber(O.fs_parts) or 4) * options.part_numbers()
  while j <= sc.n and spent < limit do
    local ring = sc.rings[j]
    if ring >= stop or (near_start and ring >= far_from) then
      break
    end
    local unit = sc.units[j]
    spent = spent + H.SKIP_UNITS
    if not b.belts[unit] and sc.ents[j].valid and (not sc.sel or sc.sel[unit]) then
      -- (The belts it leads into a few rings further out at most: a main line's whole length first
      -- held the near rings back for seconds.)
      local u, done = load_chain(b, sc, j, O.full_area and math.min(stop, ring + H.CHAIN_RINGS) or stop, limit - spent, p)
      spent = spent + u
      if not done then
        break
      end
    end
    if c < math.huge and b.belts[unit] then
      for i = 1, LANE_KEYS do
        local rec = b.lanes[unit * LANE_KEYS + i]
        if rec then
          total = total + rec[1] + 1
        end
      end
    end
    j = j + 1
    if total > c and (j > sc.n or sc.rings[j] ~= ring) and not (H.fsr and ring + 1 < options.draw_radius()) then
      b.edge = ring + 1
      break
    end
    if fs_room and ring >= far_from then
      H.fs_note_loads(b, j - 1, j - 1)
      if (b.fsp or 0) + (b.fsn or 0) > fs_room then
        M.counts.fs_load_held = (M.counts.fs_load_held or 0) + 1
        break
      end
    end
  end
  b.load_i, b.load_total = j, total
  if H.fsr and c < math.huge then
    b.fsu = math.max(b.fsu or 0, total)
  end
  return spent
end

-- The first ring with a belt not loaded yet (or the radius): every lane inside it is loaded.
local function loaded_edge(b)
  local sc = b.scan
  if not sc then
    return 0
  end
  local fr = math.min(sc.r, b.edge or sc.r)
  local sel = sc.sel
  for j = b.load_i or 1, sc.n do
    local ring = sc.rings[j]
    if ring >= fr then
      break
    end
    local unit = sc.units[j]
    if not b.belts[unit] and (not sel or sel[unit]) then
      return ring
    end
  end
  -- (Belts before load_i that were dropped or reloaded are loaded again or gone; a belt before it
  -- not loaded is one that wasn't valid.)
  return fr
end

---------------------------------------------------------------------------------------------
-- An update.
--
-- bs.round = {start, steps: the steady work's queue (reloads, `bre` lanes, watched belts, drift
-- checks), i, units, scan (one being made)}.

-- (quiet_pc) Whether a belt's drift check is due on this turn: none made since its touch, or the next turn would
-- come past its wait (rec.qw ticks from its last). The turn's tick kept (rec.qt) for the gap between turns.
local function far_loads(b)
  local sc = b.scan
  local j = b.load_i or 1
  if not sc or j > sc.n then
    return false
  end
  return sc.rings[j] >= (tonumber(O.walk_near) or 0)
end

-- The units first loads may take this tick: their share of the work budget, more while the view's reach
-- isn't all loaded (walk_load, b.thin from the last update), LOAD_MIN for belts past walk_near while the
-- tick's budget isn't idle (far_load_cap), once the square has been loaded whole (b.whole: the join's first
-- load goes at its full share).
local function load_limit_now(b)
  if M.load_cap then
    return M.load_cap
  end
  -- (Full-view: past the draw window the loads go in the background, held while fs_parts parts' worth of them wait
  -- to be sent (bs.fsp), LOAD_MIN a tick while the tick's budget isn't idle, their share when it is; from the join.)
  local sc = b.scan
  if H.fsr and sc and (b.load_i or 1) <= sc.n and sc.rings[b.load_i or 1] >= options.draw_radius() then
    if (b.fsp or 0) + (b.fsn or 0) > math.max(1, tonumber(O.fs_parts) or 4) * options.part_numbers() then
      M.counts.fs_load_held = (M.counts.fs_load_held or 0) + 1
      return 0
    end
    local head = math.max(0, floor(budget.left() * UNITS_PER_BUDGET_UNIT))
    if budget.left() < budget.limit() * H.IDLE_SHARE then
      return math.min(H.LOAD_MIN, head)
    end
    return math.max(math.min(H.LOAD_MIN, head), floor(budget.left("bsload", H.LOAD_SHARE) * UNITS_PER_BUDGET_UNIT))
  end
  if not O.load_budget then
    local limit = math.max(H.LOAD_MIN, floor(budget.left("bsload", H.LOAD_SHARE) * UNITS_PER_BUDGET_UNIT))
    if b.thin then
      return math.max(limit, floor(tonumber(O.walk_load) or 0))
    end
    if O.far_load_cap and b.whole and far_loads(b) and budget.left() < budget.limit() * H.IDLE_SHARE then
      return H.LOAD_MIN
    end
    return limit
  end
  local head = math.max(0, floor(budget.left() * UNITS_PER_BUDGET_UNIT))
  local share = math.max(0, floor(budget.left("bsload", H.LOAD_SHARE) * UNITS_PER_BUDGET_UNIT))
  local floor_u = math.min(H.LOAD_MIN, math.max(H.LOAD_FLOOR, head))
  local limit = math.max(floor_u, share)
  if b.thin then
    local walk, floor_cap = options.walk_load_cap(O.walk_load)
    local fr_now = tonumber(b.thin_fr)
    local view_near = H.walk_prio and H.walk_prio() and math.max(H.VIEW_NEAR, options.draw_radius()) or H.VIEW_NEAR
    local near_floor = (fr_now and fr_now < 44) and walk or ((fr_now and fr_now < view_near) and math.min(walk, H.VIEW_LOAD_FLOOR) or H.LOAD_FLOOR)
    if floor_cap then
      near_floor = math.min(near_floor, floor_cap)
    end
    local walk_cap = walk > 0 and math.min(walk, math.max(near_floor, head)) or 0
    return math.max(limit, walk_cap)
  end
  if O.far_load_cap and b.whole and far_loads(b) and budget.left() < budget.limit() * H.IDLE_SHARE then
    return math.min(H.LOAD_MIN, head)
  end
  return limit
end

-- (Tests.)

-- Safely clears a client state's scan_chunk_idx on disconnect or drop.
local function drop_idx(s)
  local target = s or (storage and storage.f3d)
  if type(target) == "table" and target.scan_chunk_idx ~= nil then
    target.scan_chunk_idx = nil
  end
end
mod.drop_idx = drop_idx

function mod.init(m, h)
  M, H = m, h
  M.drop_idx = drop_idx
  H.drop_idx = drop_idx
  H.DROP_MIN, H.DROP_MAX, H.PRUNE, H.EDGE_MIN, H.EDGE_MAX, H.LOAD_FLOOR = 32, 128, 64, 200, 1200, 200
  H.VIEW_NEAR, H.VIEW_LOAD_FLOOR = 56, 800
  H.MAX_DIRTY_PER_TICK = 24
  H.flatten_step = flatten_step
  H.FS_REFRESH = 8
  H.chunk_dist = chunk_dist
  H.prune_step = prune_step
  H.SCAN_FINDS = 2
  H.CHAIN_RINGS = 4
  H.chunk_belts = chunk_belts
  H.far_loads = far_loads
  H.forget_touched = forget_touched
  H.load_chain = load_chain
  H.load_limit_now = load_limit_now
  H.load_step = load_step
  H.loaded_edge = loaded_edge
  H.neighbours_of = neighbours_of
  H.new_scan = new_scan
  H.outputs_of = outputs_of
  H.scan_step = scan_step
  H.take_scan = take_scan
  H.team_watch = team_watch
  H.touched = touched
  H.trace_step = trace_step
  if tracker.register and not tracker._f3d_scan_idx_wrapped then
    local orig_reg = tracker.register
    tracker._f3d_scan_idx_wrapped = true
    tracker.register = function(...)
      orig_reg(...)
      IDX.register_chunk_events()
    end
  end
  local lod_mod = require("scripts.lod")
  if lod_mod and lod_mod.register and not lod_mod._f3d_scan_idx_wrapped then
    local orig_lod_reg = lod_mod.register
    lod_mod._f3d_scan_idx_wrapped = true
    lod_mod.register = function(...)
      orig_lod_reg(...)
      IDX.register_chunk_events()
    end
  end
end

return mod
