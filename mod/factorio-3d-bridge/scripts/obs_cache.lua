-- Shared per-tick / revisioned observation cache across movers, inserters, fluids_power, and alerts
-- (`/f3d-perf obs_share`, Permanent, default off).
--
-- Module-local ONLY: never mutates `storage`, so multiplayer peers remain bit-for-bit deterministic.
-- Caches entity validity, status, electric_network_id, position (x, y), and LuaInventory handles
-- within a tick/read-phase so multiple modules inspecting the same entity do not re-cross the
-- Lua -> Factorio C++ boundary.

local perf = require("scripts.perf")
local tracker = require("scripts.tracker")

if perf.OPTIONS.obs_share == nil then
  perf.OPTIONS.obs_share = false
  perf.ORDER[#perf.ORDER + 1] = "obs_share"
end

local M = {}

M.counts = {
  hits = 0,
  misses = 0,
  invalidations = 0,
  reset_ticks = 0,
  valid_hits = 0,
  status_hits = 0,
  net_hits = 0,
  pos_hits = 0,
  inv_hits = 0,
  inv_misses = 0,
  line_hits = 0,
  line_misses = 0,
  geom_invalidations = 0,
}

local enabled_034 = false
local cur_tick = -1
local gen = 1
local PRUNE_EVERY = 600
local last_prune = -999

-- Per-(surface, unit) mutation generation for `obs_cache_034`.
local mut_global = 1
local mut_by_surf = {}
local mut_any_surf = {}
local mut_n = 0
local MUT_CAP = 262144

-- Same-tick immutable line observation cache keyed by `(surface_index, unit, line_i, tick, gen)`.
local LINE_OBS_CAP = 4096
local line_obs_tick = -1
local line_obs_surf = {}
local line_obs_n = 0
local line_obs_ring_pos = 0
local line_obs_ring_si = {}
local line_obs_ring_lk = {}
local client_scratch = {}

-- `valid_ent` is weak-keyed by LuaEntity; unit-keyed tables check `*_gen[u] == gen` alongside
-- `*_val[u]` so cached `nil` values (such as `electric_network_id == nil`) hit accurately.
local valid_ent = setmetatable({}, { __mode = "k" })
local status_gen = {}
local status_val = {}
local enet_gen = {}
local enet_val = {}
local pos_gen = {}
local pos_x = {}
local pos_y = {}

-- Persistent LuaInventory handle cache: inv_id -> unit -> { e = entity, inv = LuaInventory }.
local inv_cache = {}
local inv_cache_n = 0
local INV_CACHE_CAP = 4096
local inv_ring_id = {}
local inv_ring_u = {}
local inv_ring_pos = 0

local function get_entity_inv(e, inv_id)
  return e.get_inventory(inv_id)
end

local function clear_unit_tables()
  status_gen, status_val = {}, {}
  enet_gen, enet_val = {}, {}
  pos_gen, pos_x, pos_y = {}, {}, {}
end

local function is_034_live()
  local f = perf.F
  return (f ~= nil and f.opt_034_master == true and f.obs_cache_034 == true) or false
end

local function sync_034()
  enabled_034 = is_034_live()
end

local function clear_line_obs()
  if line_obs_n <= 0 then
    return
  end
  for idx = 1, line_obs_n do
    local si = line_obs_ring_si[idx]
    local lk = line_obs_ring_lk[idx]
    local sb = si and line_obs_surf[si]
    if sb and lk ~= nil then
      sb.val[lk] = nil
      sb.gen[lk] = nil
    end
    line_obs_ring_si[idx] = nil
    line_obs_ring_lk[idx] = nil
  end
  line_obs_n = 0
  line_obs_ring_pos = 0
end

local function line_key(unit, line_i)
  if line_i >= 0 and line_i < 32 then
    return unit * 32 + line_i
  end
  return tostring(unit) .. ":" .. tostring(line_i)
end

local function bump_entity_mut(si, u)
  if not u then
    return
  end
  if si ~= nil then
    local sb_obs = line_obs_surf[si]
    if sb_obs then
      for li = 1, 8 do
        local lk = line_key(u, li)
        sb_obs.val[lk] = nil
        sb_obs.gen[lk] = nil
      end
    end
  else
    for _, sb_obs in pairs(line_obs_surf) do
      for li = 1, 8 do
        local lk = line_key(u, li)
        sb_obs.val[lk] = nil
        sb_obs.gen[lk] = nil
      end
    end
  end
  if mut_n >= MUT_CAP then
    mut_global = mut_global + 1
    mut_by_surf = {}
    mut_any_surf = {}
    mut_n = 0
  end
  if si ~= nil then
    local sb = mut_by_surf[si]
    if not sb then
      sb = {}
      mut_by_surf[si] = sb
    end
    local prev = sb[u]
    if prev == nil then
      mut_n = mut_n + 1
      sb[u] = 1
    else
      sb[u] = prev + 1
    end
  else
    local prev = mut_any_surf[u]
    if prev == nil then
      mut_n = mut_n + 1
      mut_any_surf[u] = 1
    else
      mut_any_surf[u] = prev + 1
    end
  end
end

local function sync_tick()
  local t = game and game.tick or 0
  if t ~= cur_tick then
    cur_tick = t
    gen = gen + 1
    clear_line_obs()
    line_obs_tick = t
    M.counts.reset_ticks = M.counts.reset_ticks + 1
    if t - last_prune >= PRUNE_EVERY or t < last_prune then
      last_prune = t
      if perf.on("obs_share") or enabled_034 then
        clear_unit_tables()
      end
      if enabled_034 and mut_n >= MUT_CAP then
        mut_global = mut_global + 1
        mut_by_surf = {}
        mut_any_surf = {}
        mut_n = 0
      end
    end
  end
end

function M.begin_tick()
  sync_034()
  clear_line_obs()
  sync_tick()
  line_obs_tick = game and game.tick or 0
end

function M.begin_serve()
  sync_tick()
  gen = gen + 1
end

function M.mutation_gen(surface_index, unit)
  enabled_034 = is_034_live()
  if not enabled_034 or not unit then
    return 0
  end
  local sb = surface_index ~= nil and mut_by_surf[surface_index] or nil
  return mut_global + (sb and sb[unit] or 0) + (mut_any_surf[unit] or 0)
end

function M.invalidate_entity(entity_or_unit, surface_index)
  enabled_034 = is_034_live()
  if not (perf.on("obs_share") or enabled_034) then
    return
  end
  if entity_or_unit == nil then
    return
  end
  local u, si
  if type(entity_or_unit) == "number" then
    u = entity_or_unit
    si = surface_index
  else
    valid_ent[entity_or_unit] = nil
    if entity_or_unit.valid then
      u = entity_or_unit.unit_number
      if surface_index ~= nil then
        si = surface_index
      else
        local s = entity_or_unit.surface
        si = s and s.index or (type(entity_or_unit) == "table" and rawget(entity_or_unit, "surface_index") or nil)
      end
    end
  end
  if u then
    status_gen[u] = nil
    enet_gen[u] = nil
    pos_gen[u] = nil
    if enabled_034 then
      bump_entity_mut(si, u)
    end
  end
  M.counts.invalidations = M.counts.invalidations + 1
end

function M.invalidate_geometry(surface_index, unit)
  enabled_034 = is_034_live()
  if not (perf.on("obs_share") or enabled_034) then
    return
  end
  if unit == nil then
    if surface_index ~= nil and type(surface_index) ~= "number" then
      M.invalidate_entity(surface_index)
    end
    return
  end
  status_gen[unit] = nil
  enet_gen[unit] = nil
  pos_gen[unit] = nil
  if enabled_034 then
    bump_entity_mut(surface_index, unit)
  end
  M.counts.invalidations = M.counts.invalidations + 1
  M.counts.geom_invalidations = (M.counts.geom_invalidations or 0) + 1
end

function M.invalidate_all()
  enabled_034 = is_034_live()
  gen = gen + 1
  if enabled_034 then
    mut_global = mut_global + 1
    clear_line_obs()
  end
  M.counts.invalidations = M.counts.invalidations + 1
end

function M.invalidate(entity)
  enabled_034 = is_034_live()
  if entity ~= nil then
    M.invalidate_entity(entity)
    return
  end
  if enabled_034 then
    return
  end
  gen = gen + 1
  M.counts.invalidations = M.counts.invalidations + 1
end

function M.get_line_obs(surface_index, unit, line_i, tick, g)
  if not enabled_034 then
    return nil
  end
  if surface_index == nil or unit == nil or line_i == nil or tick == nil or g == nil or tick ~= line_obs_tick then
    M.counts.line_misses = (M.counts.line_misses or 0) + 1
    return nil
  end
  local sb = line_obs_surf[surface_index]
  if not sb then
    M.counts.line_misses = (M.counts.line_misses or 0) + 1
    return nil
  end
  local lk = line_key(unit, line_i)
  local obs = sb.val[lk]
  if obs ~= nil and sb.gen[lk] == g then
    M.counts.line_hits = (M.counts.line_hits or 0) + 1
    return obs
  end
  M.counts.line_misses = (M.counts.line_misses or 0) + 1
  return nil
end

function M.put_line_obs(surface_index, unit, line_i, tick, g, obs)
  if not enabled_034 then
    return
  end
  if surface_index == nil or unit == nil or line_i == nil or tick == nil or g == nil or obs == nil then
    return
  end
  if tick < line_obs_tick then
    return
  end
  if tick > line_obs_tick then
    clear_line_obs()
    line_obs_tick = tick
  end
  local sb = line_obs_surf[surface_index]
  if not sb then
    sb = { val = {}, gen = {} }
    line_obs_surf[surface_index] = sb
  end
  local lk = line_key(unit, line_i)
  if sb.val[lk] == nil then
    if line_obs_n < LINE_OBS_CAP then
      line_obs_n = line_obs_n + 1
      line_obs_ring_si[line_obs_n] = surface_index
      line_obs_ring_lk[line_obs_n] = lk
    else
      line_obs_ring_pos = (line_obs_ring_pos % LINE_OBS_CAP) + 1
      local old_si = line_obs_ring_si[line_obs_ring_pos]
      local old_lk = line_obs_ring_lk[line_obs_ring_pos]
      local old_sb = old_si and line_obs_surf[old_si]
      if old_sb and old_lk ~= nil then
        old_sb.val[old_lk] = nil
        old_sb.gen[old_lk] = nil
      end
      line_obs_ring_si[line_obs_ring_pos] = surface_index
      line_obs_ring_lk[line_obs_ring_pos] = lk
    end
  end
  sb.val[lk] = obs
  sb.gen[lk] = g
end

function M.reset_client(port)
  if port ~= nil then
    client_scratch[port] = nil
  end
end

function M.reset()
  valid_ent = setmetatable({}, { __mode = "k" })
  clear_unit_tables()
  inv_cache = {}
  inv_cache_n = 0
  inv_ring_id, inv_ring_u, inv_ring_pos = {}, {}, 0
  clear_line_obs()
  line_obs_surf = {}
  line_obs_tick = -1
  mut_global = mut_global + 1
  mut_by_surf = {}
  mut_any_surf = {}
  mut_n = 0
  client_scratch = {}
  cur_tick = -1
  gen = gen + 1
  last_prune = -999
  sync_034()
end

function M.prune_invs()
  local n = 0
  for _, bucket in pairs(inv_cache) do
    for unit, c in pairs(bucket) do
      if not (c.e and c.e.valid and c.inv and c.inv.valid) then
        bucket[unit] = nil
      else
        n = n + 1
      end
    end
  end
  inv_cache_n = n
end

function M.valid(e)
  if not e then
    return false
  end
  if not perf.on("obs_share") then
    return e.valid
  end
  sync_tick()
  if valid_ent[e] == gen then
    M.counts.valid_hits = M.counts.valid_hits + 1
    M.counts.hits = M.counts.hits + 1
    return true
  end
  local v = e.valid
  if v then
    valid_ent[e] = gen
  end
  M.counts.misses = M.counts.misses + 1
  return v
end

function M.status(e, unit)
  if not perf.on("obs_share") then
    return e.status
  end
  sync_tick()
  local u = unit or e.unit_number
  if u and status_gen[u] == gen then
    M.counts.status_hits = M.counts.status_hits + 1
    M.counts.hits = M.counts.hits + 1
    return status_val[u]
  end
  M.counts.misses = M.counts.misses + 1
  local st = e.status
  if u then
    status_gen[u] = gen
    status_val[u] = st
  end
  return st
end

function M.electric_network_id(e, unit)
  if not perf.on("obs_share") then
    return e.electric_network_id
  end
  sync_tick()
  local u = unit or e.unit_number
  if u and enet_gen[u] == gen then
    M.counts.net_hits = M.counts.net_hits + 1
    M.counts.hits = M.counts.hits + 1
    return enet_val[u]
  end
  M.counts.misses = M.counts.misses + 1
  local id = e.electric_network_id
  if u then
    enet_gen[u] = gen
    enet_val[u] = id
  end
  return id
end

function M.pos_xy(e, unit)
  if not perf.on("obs_share") then
    local p = e.position
    return p.x, p.y
  end
  sync_tick()
  local u = unit or e.unit_number
  if u and pos_gen[u] == gen then
    M.counts.pos_hits = M.counts.pos_hits + 1
    M.counts.hits = M.counts.hits + 1
    return pos_x[u], pos_y[u]
  end
  M.counts.misses = M.counts.misses + 1
  local p = e.position
  local x, y = p.x, p.y
  if u then
    pos_gen[u] = gen
    pos_x[u] = x
    pos_y[u] = y
  end
  return x, y
end

-- Returns (inv, missed): `missed` is true only when `e.get_inventory(inv_id)` was called.
function M.inv(e, inv_id, unit)
  local u = unit or e.unit_number
  if u then
    local bucket = inv_cache[inv_id]
    if not bucket then
      bucket = {}
      inv_cache[inv_id] = bucket
    end
    local c = bucket[u]
    if c and c.e == e and M.valid(e) and c.inv and c.inv.valid then
      M.counts.inv_hits = M.counts.inv_hits + 1
      M.counts.hits = M.counts.hits + 1
      return c.inv, false
    end
    M.counts.inv_misses = M.counts.inv_misses + 1
    M.counts.misses = M.counts.misses + 1
    local ok, inv = pcall(get_entity_inv, e, inv_id)
    if ok and inv and inv.valid then
      if c == nil then
        inv_ring_pos = (inv_ring_pos % INV_CACHE_CAP) + 1
        local old_id = inv_ring_id[inv_ring_pos]
        local old_u = inv_ring_u[inv_ring_pos]
        local ob = old_id and inv_cache[old_id]
        if ob and old_u ~= nil and ob[old_u] ~= nil then
          ob[old_u] = nil
          inv_cache_n = inv_cache_n - 1
        end
        inv_ring_id[inv_ring_pos] = inv_id
        inv_ring_u[inv_ring_pos] = u
        inv_cache_n = inv_cache_n + 1
      end
      bucket[u] = { e = e, inv = inv }
      return inv, true
    end
    if c ~= nil then
      inv_cache_n = inv_cache_n - 1
    end
    bucket[u] = nil
    return ok and inv or nil, true
  end
  M.counts.inv_misses = M.counts.inv_misses + 1
  M.counts.misses = M.counts.misses + 1
  local ok, inv = pcall(get_entity_inv, e, inv_id)
  return ok and inv or nil, true
end

tracker.listeners[#tracker.listeners + 1] = function(entity)
  M.invalidate_entity(entity)
end

return M
