-- Machine & chest anchors (`/f3d-bs mach_anchor`): groups crafting machines, rocket silos, labs (`a[15] == 1`)
-- and containers (`a[15] == 2`) by entity unit number (`storage.f3d.bs.anchors[ou]`) so each anchor is read once
-- (`status`, `products_finished`, `crafting_progress`, or chest count) instead of polling every attached inserter.
--
-- Analytical crafting completion (`crafting_speed / (energy * 60)` + productivity + burner fuel), lab indefinite
-- idle sleep + research-pack boundary, O(Networks) brownout monitor (`b.pnet[net_id]`), uncertainty-driven `conf`
-- (0..1000) with exponential safety backoff (180 -> 600 -> 1800 -> 3600t), and swing/return sleep integration.
--
-- Deterministic across multiplayer peers: all state lives in `storage.f3d.bs` and is mutated only in `on_tick` /
-- `targets_of` / `prune` / `on_world_mutated` using sorted arrays and sorted key iteration.

local options = require("scripts.belt_sim_options")
local profile = require("scripts.profile")
local write = require("scripts.belt_sim_write")
local perf = require("scripts.perf")
local obs_cache = require("scripts.obs_cache")
local loaded = require("scripts.loaded")
local requeue = require("scripts.belt_sim_requeue")
local ok_cd, change_detect_req = pcall(require, "scripts.change_detect")
local change_detect_loaded = (ok_cd and type(change_detect_req) == "table") and change_detect_req or nil

local O = options.O
local LANE_KEYS = write.LANE_KEYS
local floor, ceil, abs = math.floor, math.ceil, math.abs
local band = bit32.band

local WAKE_FLOW = 1
local WAKE_COUNT = 2
local WAKE_NONEMPTY = 4
local WAKE_SPACE = 8
local WAKE_FULL_CLEAR = 16
local WAKE_ALL = 31

local function anc034()
  return O.opt_034_master ~= false and O.anchor_034 == true
end

local function chest034()
  return O.opt_034_master ~= false and O.anchor_chest_034 == true
end

local function use_obs_cache()
  if O.opt_034_master == false then
    return false
  end
  local f = perf.F
  return f ~= nil and f.opt_034_master == true and f.obs_cache_034 == true
end

local function craft034()
  return O.opt_034_master ~= false and O.craft_events_034 == true and O.craft_events_count_only ~= true
end

local H, BS

local function circ034()
  if O.opt_034_master == false then
    return false
  end
  local f = perf.F
  return f ~= nil and f.opt_034_master == true and f.circuit_ev_034 == true
end

local function get_change_detect()
  return (H and H.change_detect) or change_detect_loaded
end

local function prof034_on()
  return profile.prof034_on ~= nil and profile.prof034_on() == true
end

local function note_c1(key, delta)
  local d = delta or 1
  if BS and BS.counts then
    BS.counts[key] = (BS.counts[key] or 0) + d
  end
  if profile.note_count then
    profile.note_count(key, d)
  end
end

local wake_ous = {}
local bq_ous = {}
local rearm_ous = {}
local poll_has_lr = {}
local poll_n = {}
local poll_p1 = {}
local poll_pn = {}
local poll_tot = {}
local poll_fu = {}
local poll_bu = {}
local pw_ou = {}
local pw_anc = {}
local pw_targets = {}
local pw_tn = {}
local pw_due = {}
local pw_changed = {}

local M = {}

local function register_option(name, default)
  if options.OPTIONS[name] == nil then
    options.OPTIONS[name] = default
    options.OPTION_ORDER[#options.OPTION_ORDER + 1] = name
  end
  if options.O[name] == nil then
    options.O[name] = default
  end
end
register_option("anchor_chest_model", false)
register_option("anchor_prod_v2", true)

local BACKOFF0 = 12
local BACKOFF_MAX = 180
local FULL_BACKOFF0 = 30
local SAFETY_TICKS = 180
local SAFETY_BACKOFF = { 180, 600, 1800, 3600 }
local CONF_HIGH = 850
local CONF_CB_CAP = 200
local PNET_POLL_TICKS = 6
local PNET_CLEAR_TICKS = 18
local PNET_BROWN_POLL = 12
local PNET_QUICK = 8
local LOGISTIC_CAP = 60
local CHEST_EXT_AUDIT_TICKS = 12
local CHEST_PROBE_TICKS = 300
local CHEST_AUDIT_TICK_CAP = 8
local CHEST_GRID_CELL = 16

local PNET = {}
local PLAN = {}
local CHEST = {}
local BQ = {}
local ACT = {}
local GAP = 64
local BQ_POLL_TICKS = 30

local ST_MAP = nil
local ST_SPEC = {
  working = "working",
  low_power = "low_power",
  no_power = "stopped",
  not_plugged_in_electric_network = "stopped",
  no_recipe = "stopped",
  disabled_by_control_behavior = "stopped",
  disabled_by_script = "stopped",
  disabled = "stopped",
  marked_for_deconstruction = "stopped",
  full_output = "full_output",
  item_ingredient_shortage = "starved",
  fluid_ingredient_shortage = "starved",
  no_ingredients = "starved",
  no_fuel = "starved",
  no_research_in_progress = "lab_idle",
  missing_science_packs = "lab_idle",
  waiting_for_space_in_destination = "wait_dest",
  waiting_for_source_items = "wait_src",
}

local function es_get(es, k)
  return es[k]
end

local function st_map()
  if ST_MAP then
    return ST_MAP
  end
  ST_MAP = {}
  local es = defines and defines.entity_status
  if es then
    for k, cat in pairs(ST_SPEC) do
      local ok, v = pcall(es_get, es, k)
      if ok and v ~= nil then
        ST_MAP[v] = cat
      end
    end
  end
  return ST_MAP
end

local function craft_progress(m)
  return m.crafting_progress
end

local function out_count(m)
  local inv = m.get_output_inventory()
  return inv and inv.get_item_count() or 0
end

local function chest_inv(m, ou)
  if use_obs_cache() then
    if not (m and obs_cache.valid(m)) then
      error("invalid chest")
    end
    return obs_cache.inv(m, defines.inventory.chest, ou)
  end
  return m.get_inventory(defines.inventory.chest)
end

local function chest_count(m, ou)
  local inv = chest_inv(m, ou)
  return inv and inv.get_item_count() or 0
end

local function chest_contents(m, ou)
  local inv = chest_inv(m, ou)
  if not inv then
    return nil, 0
  end
  local cnt = inv.get_item_count()
  local ok, list = pcall(inv.get_contents)
  if not ok or type(list) ~= "table" then
    return nil, cnt
  end
  local map = {}
  for _, it in ipairs(list) do
    local q = it.quality
    local qn = (type(q) == "table" or type(q) == "userdata") and q.name or (type(q) == "string" and q) or "normal"
    local key = tostring(it.name) .. "/" .. tostring(qn)
    map[key] = (map[key] or 0) + (it.count or 0)
  end
  return map, cnt
end

local function get_held_stack(e) return e.held_stack end
local function get_stack_quality(st) return st.quality end
local function get_quality_name(q) return q.name end
local function get_pickup_target(e) return e.pickup_target end
local function get_drop_target(e) return e.drop_target end
local function get_loader_container(e) return e.loader_container end
local function get_bbox(e) return e.bounding_box end
local function get_pos(e) return e.position end
-- The unit number of the entity a player has open, nil for none. Only an entity has one: asked of an armour's or
-- vehicle's equipment grid, an item or an inventory it throws (checked in 2.1.28).
local function opened_unit(pl)
  local op = pl.opened
  if op and op.object_name == "LuaEntity" and op.valid then
    return op.unit_number
  end
  return nil
end
local function get_decon(e) return e.to_be_deconstructed end
local function get_decon_val(e) return e.to_be_deconstructed() end
local function get_upgr(e) return e.to_be_upgraded end
local function get_upgr_val(e) return e.to_be_upgraded() end
local function find_near_accessors(surface, area)
  return surface.find_entities_filtered({
    area = area,
    type = { "inserter", "loader", "loader-1x1", "mining-drill" },
  })
end

local function held_item_key(e)
  local ok_s, st = pcall(get_held_stack, e)
  if not (ok_s and st and st.valid_for_read) then
    return nil
  end
  local ok_q, q = pcall(get_stack_quality, st)
  local qn = "normal"
  if ok_q and q then
    if type(q) == "string" then
      qn = q
    else
      local ok_n, nm = pcall(get_quality_name, q)
      if ok_n and nm then
        qn = nm
      end
    end
  end
  return tostring(st.name) .. "/" .. tostring(qn)
end

local function maps_equal(a, b)
  if a == b then
    return true
  end
  if not a or not b then
    return false
  end
  for k, v in pairs(a) do
    if v > 0 and b[k] ~= v then
      return false
    end
  end
  for k, v in pairs(b) do
    if v > 0 and a[k] ~= v then
      return false
    end
  end
  return true
end

local function get_cb(e) return e.get_control_behavior() end
local function get_proxy(e) return e.item_request_proxy end
local function get_net_id(e) return e.electric_network_id end
local function get_ebuf(e) return e.electric_buffer_size end
local function get_energy(e) return e.energy end
local function get_recipe(m) return m.get_recipe() end
local function get_craft_speed(m) return m.crafting_speed end
local function get_prod_bonus(m) return m.productivity_bonus end
local function get_bonus_prog(m) return m.bonus_progress end
local function get_silo_status(m) return m.rocket_silo_status end
local function get_burner(m) return m.burner end
local function get_burner_rem(b) return b.remaining_burning_fuel end
local function get_burner_cnt(b) return b.inventory and b.inventory.get_item_count() or 0 end
local function get_energy_usage(m)
  local ok_q, q = pcall(function() return m.quality end)
  local ok_m, v = pcall(function() return m.prototype.get_max_energy_usage(ok_q and q or nil) end)
  if ok_m and v then
    return v
  end
  local ok_p, p = pcall(function() return m.prototype.energy_usage end)
  return ok_p and p or 0
end
local function get_cons_bonus(m) return m.consumption_bonus end
local function get_lab_speed(m)
  local base = m.researching_speed or 1
  local sb = m.speed_bonus or 0
  local fm = m.force and m.force.laboratory_speed_modifier or 0
  return base * (1 + sb) * (1 + fm)
end
local function get_lab_unit_energy(m)
  local r = m.force and m.force.current_research
  return r and r.research_unit_energy or 600
end

local function insert_sorted(arr, v)
  local lo, hi = 1, #arr
  while lo <= hi do
    local mid = floor((lo + hi) / 2)
    local x = arr[mid]
    if x == v then
      return false
    elseif x < v then
      lo = mid + 1
    else
      hi = mid - 1
    end
  end
  table.insert(arr, lo, v)
  return true
end

local function remove_sorted(arr, v)
  local lo, hi = 1, #arr
  while lo <= hi do
    local mid = floor((lo + hi) / 2)
    local x = arr[mid]
    if x == v then
      table.remove(arr, mid)
      return true
    elseif x < v then
      lo = mid + 1
    else
      hi = mid - 1
    end
  end
  return false
end

local function ensure_state(b)
  if not b.anchors then
    b.anchors = {}
    b.anchor_q = {}
    b.anchor_qt = game.tick
    b.anchor_qc = {}
    b.anchor_list = {}
    b.anchor_belt = {}
    b.anchor_actor = {}
    b.chest_grid = {}
  elseif not b.chest_grid then
    CHEST.grid_rebuild(b)
  end
end

local function due_at(b, anc, t)
  if anc.due == t then
    return
  end
  anc.due, anc.asleep = t, nil
  local q = b.anchor_q
  local bucket = q[t]
  if not bucket then
    bucket = {}
    q[t] = bucket
  end
  bucket[#bucket + 1] = anc.ou
  if not b.anchor_qt or t < b.anchor_qt then
    b.anchor_qt = t
  end
end

local function detach_belts(b, anc)
  local ab = b.anchor_belt
  if not (ab and anc.belts) then
    return
  end
  local ou = anc.ou
  for _, bu in ipairs(anc.belts) do
    local map = ab[bu]
    if map then
      map[ou] = nil
      if next(map) == nil then
        ab[bu] = nil
      end
    end
  end
end

local function rebuild_belts(b, anc)
  detach_belts(b, anc)
  local belts = {}
  for _, u in ipairs(anc.in_u) do
    local a = b.actors[u]
    local bu = a and a[2]
    if bu then
      insert_sorted(belts, bu)
    end
  end
  for _, u in ipairs(anc.out_u) do
    local a = b.actors[u]
    local bu = a and a[3]
    if bu then
      insert_sorted(belts, bu)
    end
  end
  anc.belts = belts
  local ab = b.anchor_belt
  local ou = anc.ou
  for _, bu in ipairs(belts) do
    local map = ab[bu]
    if not map then
      map = {}
      ab[bu] = map
    end
    map[ou] = true
  end
end

local function drop_anchor(b, ou)
  local anc = b.anchors and b.anchors[ou]
  if not anc then
    return
  end
  CHEST.grid_unregister(b, anc)
  b.anchors[ou] = nil
  for _, u in ipairs(anc.in_u) do
    local a = b.actors and b.actors[u]
    if a then
      a.out_pending, a.wrap_wait, a.bq_wait = nil, nil, nil
    end
    if H.cancel_actor then
      H.cancel_actor(b, u)
    end
  end
  for _, u in ipairs(anc.out_u) do
    local a = b.actors and b.actors[u]
    if a then
      a.out_pending, a.wrap_wait, a.bq_wait = nil, nil, nil
    end
    if H.cancel_actor then
      H.cancel_actor(b, u)
    end
  end
  if b.anchor_bdue then
    for _, bu in ipairs(anc.belts or {}) do
      local e = b.anchor_bdue[bu]
      if e and e.ou == ou then
        b.anchor_bdue[bu] = nil
        if anc034() then
          BQ.rearm_belt(b, bu, ou)
        end
      end
    end
  end
  if b.anchor_actor then
    for _, u in ipairs(anc.in_u) do
      if b.anchor_actor[u] == ou then
        b.anchor_actor[u] = nil
      end
    end
    for _, u in ipairs(anc.out_u) do
      if b.anchor_actor[u] == ou then
        b.anchor_actor[u] = nil
      end
    end
  end
  detach_belts(b, anc)
  if b.anchor_list then
    remove_sorted(b.anchor_list, ou)
  end
end

local function remove_actor(b, anc, actor_u)
  local ch = remove_sorted(anc.in_u, actor_u)
  ch = remove_sorted(anc.out_u, actor_u) or ch
  local a = b.actors and b.actors[actor_u]
  if a then
    a.out_pending, a.wrap_wait, a.bq_wait = nil, nil, nil
  end
  if H.cancel_actor then
    H.cancel_actor(b, actor_u)
  end
  if b.anchor_actor and b.anchor_actor[actor_u] == anc.ou then
    b.anchor_actor[actor_u] = nil
  end
  if #anc.in_u == 0 and #anc.out_u == 0 then
    drop_anchor(b, anc.ou)
  elseif ch then
    rebuild_belts(b, anc)
    if anc034() and anc.bq_due then
      local bus = {}
      for bu in pairs(anc.bq_due) do
        bus[#bus + 1] = bu
      end
      if #bus > 1 then
        table.sort(bus)
      end
      for _, bu in ipairs(bus) do
        if not BQ.has_waiter(b, anc, bu) then
          anc.bq_due[bu] = nil
          if anc.bq_snap then anc.bq_snap[bu] = nil end
          local e = b.anchor_bdue and b.anchor_bdue[bu]
          if e and e.ou == anc.ou then
            b.anchor_bdue[bu] = nil
            BQ.rearm_belt(b, bu, anc.ou)
          end
        end
      end
    end
    if anc.is_chest then
      anc.ext_probe_t = nil
    end
  end
end

function M.clear(b)
  if b and (b.anchors or b.anchor_bi or b.anchor_scan_done or b.pnet or b.anchor_bq or b.chest_grid) then
    if b.anchor_actor and b.actors then
      local ks = {}
      for u in pairs(b.anchor_actor) do
        ks[#ks + 1] = u
      end
      table.sort(ks)
      for _, u in ipairs(ks) do
        local a = b.actors[u]
        if a then
          a.out_pending, a.wrap_wait, a.bq_wait = nil, nil, nil
        end
        if H.cancel_actor then
          H.cancel_actor(b, u)
        end
      end
    end
    b.anchors, b.anchor_q, b.anchor_qt, b.anchor_qc = nil, nil, nil, nil
    b.anchor_bq, b.anchor_bqt, b.anchor_bdue = nil, nil, nil
    b.anchor_list, b.anchor_belt, b.anchor_actor, b.chest_grid = nil, nil, nil, nil
    b.anchor_bi, b.anchor_scan_done, b.anchor_rn = nil, nil, nil
    b.chest_audit_tick, b.chest_audit_n = nil, nil
    b.pnet, b.pnet_ids, b.pnet_t = nil, nil, nil
    b.pnet_ou, b.pnet_left, b.pnet_g, b.anchor_li = nil, nil, nil, nil
  end
end

function M.reset()
  ST_MAP = nil
end

function M.has(b, actor_u)
  return O.mach_anchor == true and b ~= nil and b.anchor_actor ~= nil and b.anchor_actor[actor_u] ~= nil
end

function PNET.ensure(b, nid)
  if not (b and nid and nid > 0) then
    return nil
  end
  b.pnet = b.pnet or {}
  b.pnet_ids = b.pnet_ids or {}
  local pn = b.pnet[nid]
  if not pn then
    pn = { probes = {}, epoch = 1, brownout = false }
    b.pnet[nid] = pn
    insert_sorted(b.pnet_ids, nid)
  end
  return pn
end

function PNET.register(b, ent)
  if not (O.anchor_pnet == true and b and ent and ent.valid) then
    return nil
  end
  local ok, nid = pcall(get_net_id, ent)
  if not (ok and nid and nid > 0) then
    return nil
  end
  local pn = PNET.ensure(b, nid)
  if #pn.probes < 3 then
    local found = false
    for i = 1, #pn.probes do
      if pn.probes[i] == ent then
        found = true
        break
      end
    end
    if not found then
      pn.probes[#pn.probes + 1] = ent
    end
  end
  return nid, pn.epoch
end

function PNET.brownout(b, obj)
  if not (O.anchor_pnet == true and b and b.pnet and obj) then
    return false
  end
  -- (A hand's id is read again after the networks changed, pnet_g; an anchor's by PNET.renew.)
  local nid = obj.net_id
  if obj[1] and (not nid or obj.net_g ~= b.pnet_g) and obj[1].valid then
    local ok, n = pcall(get_net_id, obj[1])
    nid = ok and n or nil
    obj.net_id, obj.net_g = nid, b.pnet_g
  end
  local pn = nid and b.pnet[nid]
  return pn ~= nil and pn.brownout == true
end

function M.is_pnet_brownout(b, obj)
  return PNET.brownout(b, obj)
end

function PNET.wake_network(b, nid, epoch, now)
  if b.anchors and b.anchor_list then
    for _, ou in ipairs(b.anchor_list) do
      local anc = b.anchors[ou]
      if anc and anc.net_id == nid then
        anc.conf = 0
        anc.safety_step = 0
        anc.bo = nil
        anc.pnet_epoch = epoch
        anc.r_energy = nil
        anc.spd = nil
        anc.pb = nil
        anc.craft_covered = nil
        anc.craft_audit_t = nil
        if b.actors and anc.out_u then
          for _, au in ipairs(anc.out_u) do
            local aa = b.actors[au]
            if aa then aa.out_retry_n = nil end
          end
        end
        due_at(b, anc, now + 1)
      end
    end
  end
  if b.actors and b.alist then
    for _, u in ipairs(b.alist) do
      local a = b.actors[u]
      if a and not a[4] then
        local anid = a.net_id
        if (anid == nil or a.net_g ~= b.pnet_g) and a[1] and a[1].valid then
          local ok, n = pcall(get_net_id, a[1])
          anid = ok and n or false
          a.net_id, a.net_g = anid, b.pnet_g
        end
        if anid == nid then
          a.conf = 0
          a.vstep = 0
          a.out_retry_n = nil
          a.pnet_epoch = epoch
          if H.schedule_actor then
            H.schedule_actor(b, u, now + 1)
          end
        end
      end
    end
  end
end

-- A pole built or removed gives machines another network id. The networks changed (a probe with another id, a network
-- without a machine, a pole's event): the hands' ids are read again when next asked for, the anchors' soon.
function PNET.changed(b)
  b.pnet_g = (b.pnet_g or 0) + 1
  b.pnet_left = b.anchor_list and #b.anchor_list or nil
end

-- The anchors' network ids read again in the order of their numbers: one a tick, PNET_QUICK a tick for a round after
-- PNET.changed. One that has another id is registered with it and looked at anew.
function PNET.renew(b, now)
  local list = b.anchor_list
  local n = list and #list or 0
  if n == 0 or not (O.anchor_pnet == true) then
    return 0
  end
  local left = b.pnet_left
  local k = math.min(n, left and PNET_QUICK or 1)
  if left then
    b.pnet_left = left > k and left - k or nil
  end
  local lo, hi, last = 1, n + 1, b.pnet_ou or 0
  while lo < hi do
    local mid = floor((lo + hi) / 2)
    if list[mid] > last then
      hi = mid
    else
      lo = mid + 1
    end
  end
  for _ = 1, k do
    if lo > n then
      lo = 1
    end
    local anc = b.anchors[list[lo]]
    b.pnet_ou = list[lo]
    lo = lo + 1
    if anc and anc.m and anc.m.valid then
      local ok, nid = pcall(get_net_id, anc.m)
      nid = ok and nid and nid > 0 and nid or nil
      if nid ~= anc.net_id or (nid and not (b.pnet and b.pnet[nid])) then
        if nid ~= anc.net_id then
          b.pnet_g = (b.pnet_g or 0) + 1
        end
        anc.net_id, anc.pnet_epoch = PNET.register(b, anc.m)
        anc.conf, anc.safety_step = 0, 0
        anc.bo, anc.r_energy, anc.spd, anc.craft_covered, anc.craft_audit_t = nil, nil, nil, nil, nil
        due_at(b, anc, now + 1)
        BS.counts.anchor_pnet_moved = (BS.counts.anchor_pnet_moved or 0) + 1
      end
    end
  end
  return k
end

function PNET.probe_dip(e, smap)
  if write.bytes.on then
    write.count_cause("anc_pnet_probe")
  end
  local ok_s, rst = pcall(H.get_status, e)
  if ok_s and (smap[rst] == "low_power" or rst == defines.entity_status.no_power) then
    return true
  end
  local ok_b, eb = pcall(get_ebuf, e)
  local ok_e, en = pcall(get_energy, e)
  if ok_b and ok_e and eb and eb > 0 and en and en < 0.99 * eb then
    return true
  end
  return false
end

function PNET.tick(b, now)
  if not (O.anchor_pnet == true) then
    b.pnet, b.pnet_ids, b.pnet_t = nil, nil, nil
    return 0
  end
  if not (b.pnet and b.pnet_ids and #b.pnet_ids > 0) then
    return 0
  end
  if b.pnet_t and now - b.pnet_t < PNET_POLL_TICKS * options.pnet_poll_mult() then
    return 0
  end
  b.pnet_t = now
  local smap = st_map()
  local units = 0
  local drop_ids, moved = nil, false
  for _, nid in ipairs(b.pnet_ids) do
    local pn = b.pnet[nid]
    if pn then
      local valid_probes = {}
      for _, e in ipairs(pn.probes) do
        if e and e.valid then
          local ok, enid = pcall(get_net_id, e)
          if ok and enid == nid then
            valid_probes[#valid_probes + 1] = e
          else
            moved = true
          end
        end
      end
      if #valid_probes == 0 and b.anchors and b.anchor_list then
        -- (A few: a network dropped though one has the id still is made again when that one's id is read, renew.)
        local tries = 0
        for _, ou in ipairs(b.anchor_list) do
          local anc = b.anchors[ou]
          if anc and anc.net_id == nid and anc.m and anc.m.valid then
            tries = tries + 1
            if tries > 16 then
              break
            end
            local ok, enid = pcall(get_net_id, anc.m)
            if ok and enid == nid then
              valid_probes[#valid_probes + 1] = anc.m
              if #valid_probes >= 3 then
                break
              end
            end
          end
        end
      end
      pn.probes = valid_probes
      if #valid_probes == 0 then
        drop_ids = drop_ids or {}
        drop_ids[#drop_ids + 1] = nid
      else
        local is_dip = false
        for _, e in ipairs(valid_probes) do
          units = units + 1
          if PNET.probe_dip(e, smap) then
            is_dip = true
            break
          end
        end
        if is_dip then
          pn.clear_t = nil
          if not pn.brownout then
            pn.brownout = true
            pn.epoch = (pn.epoch or 0) + 1
            BS.counts.anchor_pnet_dips = (BS.counts.anchor_pnet_dips or 0) + 1
            PNET.wake_network(b, nid, pn.epoch, now)
          end
        elseif pn.brownout then
          pn.clear_t = pn.clear_t or now
          if now - pn.clear_t >= PNET_CLEAR_TICKS then
            pn.brownout = false
            pn.clear_t = nil
            pn.epoch = (pn.epoch or 0) + 1
            BS.counts.anchor_pnet_recovers = (BS.counts.anchor_pnet_recovers or 0) + 1
            PNET.wake_network(b, nid, pn.epoch, now)
          end
        end
      end
    end
  end
  if drop_ids then
    for _, nid in ipairs(drop_ids) do
      b.pnet[nid] = nil
      remove_sorted(b.pnet_ids, nid)
    end
  end
  if moved or drop_ids then
    PNET.changed(b)
  end
  return units
end

function M.register(b, actor_u, a)
  if not (O.mach_anchor == true and b and a and not a[4] and (a[15] == 1 or a[15] == 2)) then
    if b and actor_u then
      M.drop_actor(b, actor_u)
    end
    return
  end
  local m, ou = a[13], a[14]
  if not (m and m.valid and ou) then
    if b and actor_u then
      M.drop_actor(b, actor_u)
    end
    return
  end
  local is_in = a[2] and not a[3]
  local is_out = a[3] and not a[2]
  if not (is_in or is_out) then
    if b and actor_u then
      M.drop_actor(b, actor_u)
    end
    return
  end
  ensure_state(b)
  local prev_ou = b.anchor_actor[actor_u]
  if prev_ou and prev_ou ~= ou and b.anchors[prev_ou] then
    remove_actor(b, b.anchors[prev_ou], actor_u)
  end
  local mt = m.type
  local anc = b.anchors[ou]
  if not anc then
    local nid, ep = PNET.register(b, m)
    anc = {
      ou = ou,
      m = m,
      mtype = mt,
      is_chest = a[15] == 2,
      is_logistic = mt == "logistic-container",
      is_lab = mt == "lab",
      is_silo = mt == "rocket-silo",
      in_u = {},
      out_u = {},
      belts = {},
      out_has = false,
      conf = 0,
      safety_step = 0,
      net_id = nid,
      pnet_epoch = ep,
    }
    b.anchors[ou] = anc
    insert_sorted(b.anchor_list, ou)
    if anc.is_chest then
      CHEST.grid_register(b, anc, true)
    end
  else
    local prev_m = anc.m
    anc.m = m
    anc.mtype = mt
    anc.is_chest = a[15] == 2
    anc.is_logistic = mt == "logistic-container"
    anc.is_lab = mt == "lab"
    anc.is_silo = mt == "rocket-silo"
    if not anc.net_id then
      local nid, ep = PNET.register(b, m)
      anc.net_id, anc.pnet_epoch = nid, ep
    end
    if anc.is_chest then
      CHEST.grid_register(b, anc, prev_m ~= m or anc.cg_key == nil)
    elseif anc.cg_key ~= nil then
      CHEST.grid_unregister(b, anc)
      anc.pos_x, anc.pos_y = nil, nil
    end
  end
  if is_in then
    remove_sorted(anc.out_u, actor_u)
    insert_sorted(anc.in_u, actor_u)
  else
    remove_sorted(anc.in_u, actor_u)
    insert_sorted(anc.out_u, actor_u)
  end
  b.anchor_actor[actor_u] = ou
  rebuild_belts(b, anc)
  if anc.is_chest then
    anc.ext_probe_t = nil
  end
  local now = game.tick
  if not anc.due or anc.due > now + 1 then
    due_at(b, anc, now + 1)
  end
end

function M.drop_actor(b, actor_u)
  if not (b and b.anchor_actor) then
    return
  end
  local ou = b.anchor_actor[actor_u]
  if ou then
    local anc = b.anchors and b.anchors[ou]
    if anc then
      remove_actor(b, anc, actor_u)
    else
      b.anchor_actor[actor_u] = nil
    end
  end
end

function M.prune_orphans(b)
  if not (b and b.anchors and b.anchor_list) then
    return
  end
  local dead = nil
  for _, ou in ipairs(b.anchor_list) do
    local anc = b.anchors[ou]
    if not anc or not (anc.m and anc.m.valid) or (#anc.in_u == 0 and #anc.out_u == 0) then
      dead = dead or {}
      dead[#dead + 1] = ou
    end
  end
  if dead then
    for _, ou in ipairs(dead) do
      drop_anchor(b, ou)
    end
  end
end

local function recompute_out_blocked(b, anc)
  if not (anc and anc.out_u and b and b.actors) then
    return nil
  end
  local any_actor = false
  for _, ou in ipairs(anc.out_u) do
    local a = b.actors[ou]
    if a then
      any_actor = true
      if not a.out_blk then
        anc.out_blocked = nil
        return nil
      end
    end
  end
  anc.out_blocked = any_actor or nil
  return anc.out_blocked
end

local function clear_out_blk(b, anc, belt_u)
  if not (anc and anc.out_u and b and b.actors) then
    if anc then
      anc.out_blocked = nil
    end
    return
  end
  for _, ou in ipairs(anc.out_u) do
    local a = b.actors[ou]
    if a and (belt_u == nil or a[3] == belt_u) then
      a.out_blk = nil
      a.out_retry_n = nil
    end
  end
  if belt_u == nil then
    anc.out_blocked = nil
  else
    recompute_out_blocked(b, anc)
  end
end

function M.on_touched(b, ou, uncertain)
  if not (O.mach_anchor == true and b and b.anchors and ou) then
    return
  end
  local anc = b.anchors[ou]
  if not anc then
    return
  end
  anc.bo = nil
  clear_out_blk(b, anc, nil)
  anc.conf = 0
  anc.safety_step = 0
  anc.r_energy = nil
  anc.spd = nil
  anc.pb = nil
  anc.rate = nil
  anc.pred_tick = nil
  anc.has_cb = nil
  anc.cb_kind = nil
  anc.cb_sig_t = nil
  anc.craft_wake_out = nil
  anc.craft_covered = nil
  anc.craft_audit_t = nil
  if anc.is_chest then
    CHEST.clear(anc)
    anc.chest_need_audit = true
  end
  if uncertain then
    anc.uncertain = true
  end
  due_at(b, anc, game.tick + 1)
end

function M.on_bre(b, belt_u)
  if not (O.mach_anchor == true and b and b.anchor_belt and belt_u) then
    return
  end
  local map = b.anchor_belt[belt_u]
  if not map then
    return
  end
  local ous = {}
  for ou in pairs(map) do
    ous[#ous + 1] = ou
  end
  table.sort(ous)
  for _, ou in ipairs(ous) do
    local anc = b.anchors[ou]
    if anc then
      anc.conf = 0
      anc.safety_step = 0
      anc.craft_covered = nil
      anc.craft_audit_t = nil
    end
  end
end

-- (anchor_view) Machines and chests out of the client's view aren't followed at the rate levels that say so: one that
-- falls due then waits AWAY_TICKS and a little (spread by its number) and is looked at again, by its place only. Where
-- the client isn't told when a hand puts or takes, its own rules move the belts; nobody sees them. Room beyond the view
-- for a character running there in the meantime.
local AWAY_TICKS, AWAY_SPREAD, AWAY_ROOM = 45, 30, 24

local function view_box()
  local lv = tonumber(O.anchor_view) or 0
  local f = storage.f3d and storage.f3d.focus
  if lv <= 0 or not f or options.pace_level() < lv then
    return nil
  end
  return f.x, f.y, options.screen_ring() + AWAY_ROOM
end

-- Puts `anc` off when it is out of view (true); one that is back starts anew, as after its registration.
local function put_off(b, anc, fx, fy, r, now)
  if fx then
    if not anc.vx then
      local p = get_pos(anc.m)
      anc.vx, anc.vy = p.x, p.y
    end
    if math.abs(anc.vx - fx) > r or math.abs(anc.vy - fy) > r then
      if not anc.away then
        anc.away = true
        BS.counts.anchor_away = (BS.counts.anchor_away or 0) + 1
      end
      anc.due = nil
      due_at(b, anc, now + AWAY_TICKS + anc.ou % AWAY_SPREAD)
      return true
    end
  end
  if anc.away then
    anc.away = nil
    anc.conf, anc.safety_step = 0, 0
    anc.pred_tick, anc.craft_covered, anc.craft_audit_t, anc.bo = nil, nil, nil, nil
    anc.wake_in, anc.wake_out = true, true
    BS.counts.anchor_back = (BS.counts.anchor_back or 0) + 1
  end
  return false
end

function M.covered(b, actor_u)
  if not (O.mach_anchor == true and b and b.anchor_actor and b.anchors) then
    return false
  end
  local ou = b.anchor_actor[actor_u]
  local anc = ou and b.anchors[ou]
  if not anc or anc.away or anc.has_cb or anc.uncertain or PNET.brownout(b, anc) then
    return false
  end
  return (anc.conf or 0) >= CONF_HIGH
end

function M.on_world_mutated_client(b, ent, reason, receivers, target, meta)
  if not b then
    return
  end
  local now = game.tick
  if reason == "research" then
    if b.anchors and b.anchor_list then
      for _, ou in ipairs(b.anchor_list) do
        local anc = b.anchors[ou]
        if anc then
          if anc.is_lab then
            anc.pred_tick = nil
            anc.bo = nil
            due_at(b, anc, now + 1)
          else
            anc.r_energy = nil
            anc.spd = nil
            anc.pb = nil
            anc.craft_covered = nil
            anc.craft_audit_t = nil
            due_at(b, anc, now + 1)
          end
        end
      end
    end
    b.anchor_rn = storage.f3d_research_n or 0
    return
  end
  if not ent then
    return
  end
  if b.pnet and ent.valid and (ent.type == "electric-pole" or ent.type == "power-switch") then
    PNET.changed(b)
  end
  if target and target.valid and target.unit_number then
    local tu = target.unit_number
    if b.anchors and b.anchors[tu] then
      M.on_touched(b, tu, true)
    end
  end
  if receivers then
    for _, r in ipairs(receivers) do
      if r and r.valid and r.unit_number then
        local ru = r.unit_number
        if b.anchors and b.anchors[ru] then
          M.on_touched(b, ru, reason == "proxy")
        end
        local anc = b.anchors and b.anchors[ru]
        if anc and H.hand then
          for _, au in ipairs(anc.in_u) do H.hand.invalidate_actor(b, au) end
          for _, au in ipairs(anc.out_u) do H.hand.invalidate_actor(b, au) end
        end
      end
    end
  end
  local u = ent.valid and ent.unit_number or nil
  local tanc = u and b.anchors and b.anchors[u] or nil
  local prev_uncertain = tanc ~= nil and (tanc.uncertain == true or tanc.chest_swap == true)
  if tanc then
    M.on_touched(b, u, reason == "proxy")
    if reason == "teleport" and tanc.is_chest then
      CHEST.grid_register(b, tanc, true)
    end
    if reason == "fast_transfer" or reason == "drop_into" then
      if tanc.is_chest then
        tanc.chest_need_audit = true
      end
      local from_pl = nil
      if type(meta) == "table" then
        from_pl = meta.from_player
      end
      local wake_in = prev_uncertain or (from_pl ~= true)
      local wake_out = prev_uncertain or (from_pl ~= false)
      if wake_in then
        tanc.wake_in = true
        for _, au in ipairs(tanc.in_u) do
          local a = b.actors and b.actors[au]
          if a then
            a.out_pending, a.wrap_wait, a.bq_wait, a[21] = nil, nil, nil, nil
            if H.schedule_actor then
              H.schedule_actor(b, au, now + 1, nil, "anchor_wake")
            end
          end
        end
      end
      if wake_out then
        tanc.wake_out = true
        for _, au in ipairs(tanc.out_u) do
          local a = b.actors and b.actors[au]
          if a then
            a.out_pending, a.wrap_wait, a.bq_wait, a[21] = nil, nil, nil, nil
            if H.schedule_actor then
              H.schedule_actor(b, au, now + 1, nil, "anchor_wake")
            end
          end
        end
      end
      if BS and BS.counts then
        BS.counts.direct_transfer_wakes = (BS.counts.direct_transfer_wakes or 0) + 1
      end
    end
  end
  if (chest034() or O.anchor_chest_model) and b.anchors and ent.valid
      and (reason == "entity" or reason == "configured" or reason == "proxy"
        or reason == "blueprint" or reason == "teleport") then
    local et = ent.type
    if et == "inserter" or et == "loader" or et == "loader-1x1" or et == "mining-drill"
        or et == "container" or et == "logistic-container" then
      local ok_p, ep = pcall(get_pos, ent)
      if ok_p and ep then
        if not b.chest_grid then
          CHEST.grid_rebuild(b)
        end
        local grid = b.chest_grid
        if grid and next(grid) ~= nil then
          local cx0 = CHEST.grid_cell(ep.x - 4.5)
          local cx1 = CHEST.grid_cell(ep.x + 4.5)
          local cy0 = CHEST.grid_cell(ep.y - 4.5)
          local cy1 = CHEST.grid_cell(ep.y + 4.5)
          local hits = nil
          for cx = cx0, cx1 do
            for cy = cy0, cy1 do
              local cell = grid[CHEST.grid_key(cx, cy)]
              if cell then
                for cou in pairs(cell) do
                  local canc = b.anchors[cou]
                  if canc and canc.is_chest and canc.m and canc.m.valid then
                    local cpx, cpy = canc.pos_x, canc.pos_y
                    if cpx == nil or cpy == nil then
                      local ok_cp, cp = pcall(get_pos, canc.m)
                      if ok_cp and cp then
                        cpx, cpy = cp.x, cp.y
                        canc.pos_x, canc.pos_y = cpx, cpy
                      end
                    end
                    if cpx and cpy and abs(ep.x - cpx) <= 4.5 and abs(ep.y - cpy) <= 4.5 then
                      hits = hits or {}
                      hits[#hits + 1] = cou
                    end
                  end
                end
              end
            end
          end
          if hits then
            if #hits > 1 then
              table.sort(hits)
            end
            for i = 1, #hits do
              local canc = b.anchors[hits[i]]
              if canc then
                canc.ext_probe_t = nil
                canc.chest_closed = nil
                canc.chest_need_audit = true
                if not canc.due or canc.due > now + 1 then
                  due_at(b, canc, now + 1)
                end
              end
            end
          end
        end
      end
    end
  end
  if u and b.actors and b.actors[u] then
    b.actors[u].out_pending, b.actors[u].wrap_wait, b.actors[u].bq_wait = nil, nil, nil
    if H.hand then H.hand.invalidate_actor(b, u) end
    if H.schedule_actor then H.schedule_actor(b, u, now + 1) end
  end
end

-- Wakes anchored machines/chests/labs attached to `belt_u` when that belt's items or count change.
function M.wake_belt(b, belt_u, lane_i, flags, reason, iv_lo, iv_hi)
  if H.wake_belt_actors then
    H.wake_belt_actors(b, belt_u)
  end
  if not (O.mach_anchor == true and b and b.anchor_belt and belt_u) then
    return
  end
  local map = b.anchor_belt[belt_u]
  if not map then
    return
  end
  local now = game.tick
  local is_anc034 = anc034()
  local fl = flags or WAKE_ALL
  local has_nonflow = (not is_anc034) or (band(fl, WAKE_COUNT + WAKE_NONEMPTY + WAKE_SPACE + WAKE_FULL_CLEAR) ~= 0)
  local has_space = (not is_anc034) or (band(fl, WAKE_SPACE + WAKE_FULL_CLEAR) ~= 0)
  local has_item = (not is_anc034) or (band(fl, WAKE_NONEMPTY + WAKE_COUNT) ~= 0)
  local n_ous = 0
  for ou in pairs(map) do
    n_ous = n_ous + 1
    wake_ous[n_ous] = ou
  end
  if n_ous == 0 then
    return
  end
  for i = n_ous + 1, #wake_ous do
    wake_ous[i] = nil
  end
  if n_ous > 1 then
    table.sort(wake_ous)
  end
  for idx = 1, n_ous do
    local ou = wake_ous[idx]
    local anc = b.anchors[ou]
    if anc and not anc.away then
      local wake_in, wake_out = false, false
      local raw_in, raw_out = false, false
      local is_run = anc.st == "working" or anc.st == "low_power"
      for _, u in ipairs(anc.in_u) do
        local a = b.actors[u]
        if a and a[2] == belt_u and a[21] ~= 2 then
          if anc.is_chest or not is_run then
            raw_in = true
            if not is_anc034 then
              wake_in = true
            elseif anc.is_chest then
              wake_in = has_nonflow
            elseif anc.st == "full_output" or (anc.out_blocked and anc.st ~= "starved") then
              wake_in = false
            elseif anc.st == "starved" then
              wake_in = has_item
            else
              wake_in = has_item
            end
            break
          end
        end
      end
      if anc.is_chest or anc.st == "full_output" or anc.out_blocked or anc.out_has then
        for _, u in ipairs(anc.out_u) do
          local a = b.actors[u]
          if a and a[3] == belt_u then
            local blk_out = O.anchor_prod_v2 and anc.out_has
                and ((a.hs and a.hs[5]) or ((a[5] or 0) > 0 and (a[6] or 0) >= 1))
            if anc.is_chest or anc.st == "full_output" or anc.out_blocked or blk_out then
              raw_out = true
              if not is_anc034 then
                wake_out = true
              elseif anc.is_chest then
                wake_out = anc.out_blocked and has_space or has_nonflow
              else
                wake_out = has_space
              end
              break
            end
          end
        end
      end
      if wake_in or wake_out then
        anc.wake_in = anc.wake_in or wake_in
        anc.wake_out = anc.wake_out or wake_out
        if O.anchor_prod_v2 then
          anc.bo = nil
          if (not is_anc034) or wake_out then
            clear_out_blk(b, anc, belt_u)
          end
          if not anc.due or anc.due > now + 1 then
            due_at(b, anc, now + 1)
            BS.counts.anchor_wakes = (BS.counts.anchor_wakes or 0) + 1
          end
        elseif not anc.due or anc.due > now + 1 then
          anc.bo = nil
          if (not is_anc034) or wake_out then
            clear_out_blk(b, anc, belt_u)
          end
          due_at(b, anc, now + 1)
          BS.counts.anchor_wakes = (BS.counts.anchor_wakes or 0) + 1
        end
      elseif is_anc034 and (raw_in or raw_out) then
        note_c1("wake_flow_filtered", 1)
      end
    end
  end
end

local function belt_has_items(b, bu)
  if not bu then
    return false
  end
  for li = 1, LANE_KEYS do
    local lr = b.lanes[bu * LANE_KEYS + li]
    if lr and lr[1] > 0 then
      return true
    end
  end
  return false
end

local UNWATCHED_OUT_CAP = 24

-- Under `ins_driven`, belts watched for inserters alone (`br[16]`) are not in `watch_lane`.
-- Allow mid-craft sleep when every `in_u` is `wait_dest` (`a[21]==2`) or sleeping on its predicted swing/return leg.
-- Do NOT use `empty_idle` here when `br[16]` is true: `b.lanes` on an `ins_driven` belt does not update while unwatched!
local function has_unwatched_in(b, anc, now)
  if not options.ins_driven() then
    return false
  end
  for _, u in ipairs(anc.in_u) do
    local a = b.actors[u]
    local bu = a and a[2]
    local br = bu and b.belts[bu]
    if br and br[16] and a[21] ~= 2 then
      local swing_sleep = O.anchor_swing_sleep and (a.hs ~= nil or (a.swing_t and now < a.swing_t) or (a.ret_t and now < a.ret_t))
      if not swing_sleep then
        return true
      end
    end
  end
  return false
end

local function has_unwatched_out(b, anc)
  if not (options.ins_driven() and anc and anc.out_u) then
    return false
  end
  for _, u in ipairs(anc.out_u) do
    local a = b.actors[u]
    local bu = a and a[3]
    local rb = bu and b.belts[bu]
    if rb and rb[16] then
      return true
    end
  end
  return false
end

local function check_actor(b, anc, u, p, now)
  local a = b.actors[u]
  if not a then
    remove_actor(b, anc, u)
    return 0, false, false, false, nil
  end
  local v = H.actor_value(a)
  if v == nil then
    if H.drop_actor then
      H.drop_actor(b, u, true)
    else
      if a.hs then
        H.hand.gone(b, a, u)
      end
      a.swing_t = nil
      if H.unindex_actor_belt then
        H.unindex_actor_belt(b, u, a)
      end
      b.actors[u] = nil
      b.aver = (b.aver or 0) + 1
      if H.cert and H.cert.on(b) then
        H.cert.on_actor_change(b, a[2], a[3])
      end
      remove_actor(b, anc, u)
    end
    return 1, false, false, false, nil
  end
  local was = a[5]
  a[5] = v
  BS.counts.actors = (BS.counts.actors or 0) + 1
  if a.hs and v == was then
    H.hand.idle(b, a, v, now)
  end
  local chest_pred = false
  if anc.is_chest then
    if chest034() then
      chest_pred = (anc.chest_closed == true and not anc.has_ext_access)
    else
      chest_pred = (O.anchor_chest_model == true)
    end
  end
  if was == nil or v == was then
    if was == nil and v > 0 and chest_pred and not a.chest_item then
      a.chest_item = held_item_key(a[1])
    end
    if was ~= nil then
      a[6] = (a[6] or 0) + 1
      if chest_pred and v > 0 and a[2] and a[6] >= 2 then
        anc.chest_need_audit = true
      end
    end
    a.out_pending, a.wrap_wait, a.bq_wait = nil, nil, nil
    if v > 0 and not a.hs and not a.hp and O.anchor_swing_sleep and not a.swing_t then
      local lt = H.hand.predict_land(b, a, now)
      if lt and lt > now then
        a.swing_t = lt
      end
    end
    a[8] = now
    return H.ACTOR_UNITS, false, v > 0, false, a
  end
  if chest_pred then
    if v > was then
      local ik = held_item_key(a[1])
      a.chest_item = ik
      if a[3] and anc.chest_exp ~= nil then
        CHEST.on_take(b, anc, v - was, ik, now)
      end
    elseif v < was then
      if a[2] and anc.chest_exp ~= nil then
        CHEST.on_put(b, anc, was - v, a.chest_item, v > 0, now)
      end
      if v == 0 then
        a.chest_item = nil
      end
    end
  end
  local prev = a[8] or now
  local was_ic = a[6] or 0
  local was_blk = a.hs and a.hs[5]
  a[6], a[7], a[8] = 0, nil, now
  a[21] = nil
  a.swing_t = nil
  a.out_pending, a.wrap_wait, a.bq_wait = nil, nil, nil
  if v > was then
    a.ret_t = nil
  end
  if O.machine_sleep then
    a[17], a[18] = 0, now
  end
  BS.counts.acted = (BS.counts.acted or 0) + 1
  local u1, x1 = H.acted(b, a, v > was, v < was, now - prev, p, was)
  if v > was and not a.hs and not a.hp and O.anchor_swing_sleep then
    local lt = H.hand.predict_land(b, a, now)
    if lt and lt > now then
      a.swing_t = lt
    end
  elseif O.anchor_swing_sleep and v < was and v == 0 and not a.hs and not a.hp and not a.ret_t
      and not was_blk and was_ic == 0 and H.hand and H.hand.leg_full then
    local lf = H.hand.leg_full(a)
    if lf > 1 then
      a.ret_t = now + lf - 1
    end
  end
  return (u1 or 0) + (x1 or 0), true, v > 0, v < was, a
end

local function list_copy(src)
  local out = {}
  for i = 1, #src do
    out[i] = src[i]
  end
  return out
end

function PLAN.safety_cap(b, anc)
  if anc.has_cb or anc.uncertain or PNET.brownout(b, anc) then
    return PNET_BROWN_POLL
  end
  if anc.is_logistic then
    return LOGISTIC_CAP
  end
  if (anc.conf or 0) >= CONF_HIGH then
    return SAFETY_BACKOFF[math.min(#SAFETY_BACKOFF, (anc.safety_step or 0) + 1)]
  end
  return SAFETY_TICKS
end

function PLAN.rise_conf(b, anc, delta)
  if anc.uncertain or PNET.brownout(b, anc) then
    anc.conf = 0
    anc.safety_step = 0
    return
  end
  local cap = anc.has_cb and CONF_CB_CAP or 1000
  anc.conf = math.min(cap, (anc.conf or 0) + (delta or 150))
end

function PLAN.drop_conf(anc)
  anc.conf = 0
  anc.safety_step = 0
end

function CHEST.clear(anc)
  anc.chest_exp = nil
  anc.chest_items = nil
  anc.chest_items_uncertain = nil
  anc.chest_audit_t = nil
  anc.chest_need_audit = nil
  anc.chest_swap = nil
  anc.chest_closed = nil
  anc.has_ext_access = nil
  anc.ext_probe_t = nil
end

function CHEST.grid_cell(v)
  return floor(v / CHEST_GRID_CELL)
end

function CHEST.grid_key(cx, cy)
  if cx >= -524288 and cx < 524288 and cy >= -524288 and cy < 524288 then
    return cx * 1048576 + (cy + 524288)
  end
  return tostring(cx) .. ":" .. tostring(cy)
end

function CHEST.grid_unregister(b, anc)
  if not (b and anc) then
    return
  end
  local key = anc.cg_key
  if key ~= nil and b.chest_grid then
    local cell = b.chest_grid[key]
    if cell then
      cell[anc.ou] = nil
      if next(cell) == nil then
        b.chest_grid[key] = nil
      end
    end
  end
  anc.cg_key = nil
end

function CHEST.grid_register(b, anc, force_pos)
  if not (b and anc and anc.is_chest) then
    return
  end
  b.chest_grid = b.chest_grid or {}
  if force_pos or anc.pos_x == nil or anc.pos_y == nil then
    local m = anc.m
    if not (m and m.valid) then
      return
    end
    local ok_p, pos = pcall(get_pos, m)
    if not (ok_p and pos) then
      return
    end
    anc.pos_x = pos.x
    anc.pos_y = pos.y
  end
  local key = CHEST.grid_key(CHEST.grid_cell(anc.pos_x), CHEST.grid_cell(anc.pos_y))
  if anc.cg_key == key and b.chest_grid[key] and b.chest_grid[key][anc.ou] then
    return
  end
  if anc.cg_key ~= nil and anc.cg_key ~= key then
    local old_cell = b.chest_grid[anc.cg_key]
    if old_cell then
      old_cell[anc.ou] = nil
      if next(old_cell) == nil then
        b.chest_grid[anc.cg_key] = nil
      end
    end
  end
  local cell = b.chest_grid[key]
  if not cell then
    cell = {}
    b.chest_grid[key] = cell
  end
  cell[anc.ou] = true
  anc.cg_key = key
end

function CHEST.grid_rebuild(b)
  if not (b and b.anchors) then
    return
  end
  b.chest_grid = {}
  if b.anchor_list then
    for _, ou in ipairs(b.anchor_list) do
      local anc = b.anchors[ou]
      if anc and anc.is_chest then
        CHEST.grid_register(b, anc, false)
      end
    end
  end
end

local opened_tick = -1
local opened_units = {}

local function refresh_opened_units(now)
  if opened_tick == now then
    return
  end
  opened_tick = now
  for k in pairs(opened_units) do
    opened_units[k] = nil
  end
  if not (game and game.players) then
    return
  end
  for _, pl in pairs(game.players) do
    if pl and pl.valid and pl.connected then
      local ok_o, u = pcall(opened_unit, pl)
      if not ok_o then
        opened_units._unknown = true
      elseif u then
        opened_units[u] = true
      end
    end
  end
end

local function is_player_opened(m)
  local now = game and game.tick or 0
  refresh_opened_units(now)
  if opened_units._unknown then
    return true
  end
  local u = m and m.unit_number
  return u ~= nil and opened_units[u] == true
end

local function chest_marked_for_bots(m)
  local ok_df, dfn = pcall(get_decon, m)
  if ok_df and dfn ~= nil then
    local ok_d, d = pcall(get_decon_val, m)
    if not ok_d or d == true then
      return true
    end
  end
  local ok_uf, ufn = pcall(get_upgr, m)
  if ok_uf and ufn ~= nil then
    local ok_u, u = pcall(get_upgr_val, m)
    if not ok_u or u == true then
      return true
    end
  end
  return false
end

local function actor_in_list(list, eu)
  for i = 1, #list do
    if list[i] == eu then
      return true
    end
  end
  return false
end

local function actors_closed_ok(b, anc)
  if #anc.in_u == 0 and #anc.out_u == 0 then
    return false
  end
  for _, u in ipairs(anc.in_u) do
    local a = b.actors[u]
    local ae = a and a[1]
    if not (ae and ae.valid and ae.type == "inserter") then
      return false
    end
    local ok_cb, acb = pcall(get_cb, ae)
    if not ok_cb or acb ~= nil then
      return false
    end
  end
  for _, u in ipairs(anc.out_u) do
    local a = b.actors[u]
    local ae = a and a[1]
    if not (ae and ae.valid and ae.type == "inserter") then
      return false
    end
    local ok_cb, acb = pcall(get_cb, ae)
    if not ok_cb or acb ~= nil then
      return false
    end
  end
  return true
end

local chest_probe_seen = {}

local function verify_near_accessors(b, anc, m)
  local ok_bb, bb = pcall(get_bbox, m)
  local area
  if ok_bb and bb and bb.left_top and bb.right_bottom then
    area = {
      { bb.left_top.x - 4.0, bb.left_top.y - 4.0 },
      { bb.right_bottom.x + 4.0, bb.right_bottom.y + 4.0 },
    }
  else
    local ok_p, pos = pcall(get_pos, m)
    if ok_p and pos then
      area = { { pos.x - 4.5, pos.y - 4.5 }, { pos.x + 4.5, pos.y + 4.5 } }
    end
  end
  if not (area and m.surface) then
    return false, 0
  end
  local ok_f, ents = pcall(find_near_accessors, m.surface, area)
  if not (ok_f and type(ents) == "table") then
    return false, 1
  end
  local ou = anc.ou
  local expected_n = #anc.in_u + #anc.out_u
  local verified_n = 0
  for k in pairs(chest_probe_seen) do
    chest_probe_seen[k] = nil
  end
  for i = 1, #ents do
    local e = ents[i]
    if e and e.valid then
      local eu = e.unit_number
      if eu and eu ~= ou then
        local et = e.type
        if et == "inserter" then
          local ok_pt, pt = pcall(get_pickup_target, e)
          local ok_dt, dt = pcall(get_drop_target, e)
          if not (ok_pt and ok_dt) then
            return false, 1
          end
          local picks_m = pt and pt.valid and pt.unit_number == ou
          local drops_m = dt and dt.valid and dt.unit_number == ou
          if b.anchor_actor and b.anchor_actor[eu] == ou then
            if (picks_m and drops_m)
                or (actor_in_list(anc.in_u, eu) and not (drops_m and not picks_m))
                or (actor_in_list(anc.out_u, eu) and not (picks_m and not drops_m)) then
              return false, 1
            end
            if not chest_probe_seen[eu] then
              chest_probe_seen[eu] = true
              verified_n = verified_n + 1
            end
          elseif picks_m or drops_m then
            return false, 1
          end
        elseif et == "loader" or et == "loader-1x1" then
          local ok_lc, lc = pcall(get_loader_container, e)
          if not ok_lc or (lc and lc.valid and lc.unit_number == ou) then
            return false, 1
          end
        elseif et == "mining-drill" then
          local ok_dt, dt = pcall(get_drop_target, e)
          if not ok_dt or (dt and dt.valid and dt.unit_number == ou) then
            return false, 1
          end
        end
      end
    end
  end
  return verified_n == expected_n, 1
end

local function probe_chest_034(b, anc, now)
  local m = anc.m
  local ext = anc.is_logistic or anc.mtype ~= "container" or anc.uncertain == true
      or anc.chest_swap == true or not (m and m.valid)
  local units = 0
  if not ext then
    local ok_cb, cb = pcall(get_cb, m)
    units = units + 1
    if not ok_cb or cb ~= nil then
      anc.has_cb = true
      ext = true
    else
      anc.has_cb = false
    end
  end
  if not ext then
    local ok_px, px = pcall(get_proxy, m)
    units = units + 1
    if not ok_px or (px and px.valid) then
      anc.uncertain = true
      ext = true
    end
  end
  if not ext and (chest_marked_for_bots(m) or is_player_opened(m) or not actors_closed_ok(b, anc)) then
    ext = true
  end
  if not ext then
    local closed_ok, u_probe = verify_near_accessors(b, anc, m)
    units = units + u_probe
    if not closed_ok then
      ext = true
    end
  end
  anc.has_ext_access = ext and true or false
  anc.chest_closed = (not ext) and true or false
  anc.ext_probe_t = now + CHEST_PROBE_TICKS + (anc.ou % 60)
  if anc.has_ext_access then
    BS.counts.anchor_chest_ext = (BS.counts.anchor_chest_ext or 0) + 1
    anc.chest_exp = nil
    anc.chest_items = nil
    anc.chest_items_uncertain = nil
    anc.chest_audit_t = nil
    anc.chest_need_audit = nil
  end
  return units
end

function CHEST.probe_accessors(b, anc, now)
  if chest034() then
    return probe_chest_034(b, anc, now)
  end
  local m = anc.m
  local ext = anc.is_logistic or anc.mtype ~= "container" or anc.uncertain == true
  local units = 0
  if not ext and m and m.valid then
    local ok_bb, bb = pcall(get_bbox, m)
    local area
    if ok_bb and bb and bb.left_top and bb.right_bottom then
      area = {
        { bb.left_top.x - 4.0, bb.left_top.y - 4.0 },
        { bb.right_bottom.x + 4.0, bb.right_bottom.y + 4.0 },
      }
    else
      local ok_p, pos = pcall(get_pos, m)
      if ok_p and pos then
        area = { { pos.x - 4.5, pos.y - 4.5 }, { pos.x + 4.5, pos.y + 4.5 } }
      end
    end
    if area and m.surface then
      units = units + 1
      local ok_f, ents = pcall(find_near_accessors, m.surface, area)
      if ok_f and ents then
        local ou = anc.ou
        for i = 1, #ents do
          local e = ents[i]
          if e and e.valid then
            local eu = e.unit_number
            if eu and eu ~= ou then
              local et = e.type
              if et == "inserter" then
                local ok_pt, pt = pcall(get_pickup_target, e)
                local ok_dt, dt = pcall(get_drop_target, e)
                local picks_m = ok_pt and pt and pt.valid and pt.unit_number == ou
                local drops_m = ok_dt and dt and dt.valid and dt.unit_number == ou
                if b.anchor_actor and b.anchor_actor[eu] == ou then
                  if picks_m and drops_m then
                    ext = true
                    break
                  end
                elseif picks_m or drops_m then
                  ext = true
                  break
                end
              elseif et == "loader" or et == "loader-1x1" then
                local ok_lc, lc = pcall(get_loader_container, e)
                if ok_lc and lc and lc.valid and lc.unit_number == ou then
                  ext = true
                  break
                end
              elseif et == "mining-drill" then
                local ok_dt, dt = pcall(get_drop_target, e)
                if ok_dt and dt and dt.valid and dt.unit_number == ou then
                  ext = true
                  break
                end
              end
            end
          end
        end
      end
    end
  end
  anc.has_ext_access = ext and true or false
  anc.ext_probe_t = now + CHEST_PROBE_TICKS
  if anc.has_ext_access then
    BS.counts.anchor_chest_ext = (BS.counts.anchor_chest_ext or 0) + 1
    local due_a = now + CHEST_EXT_AUDIT_TICKS
    if not anc.chest_audit_t or anc.chest_audit_t > due_a then
      anc.chest_audit_t = due_a
    end
  end
  return units
end

function CHEST.on_put(b, anc, delta, item_key, partial, now)
  if delta <= 0 then
    return
  end
  local was_empty = (anc.chest_exp or 0) == 0
  anc.chest_exp = (anc.chest_exp or 0) + delta
  if item_key and anc.chest_items then
    anc.chest_items[item_key] = (anc.chest_items[item_key] or 0) + delta
  else
    anc.chest_items_uncertain = true
  end
  if partial then
    anc.chest_need_audit = true
  end
  if was_empty and anc.chest_exp > 0 and (anc.chest_cnt or 0) == 0 and (not anc.due or anc.due > now + 1) then
    due_at(b, anc, now + 1)
  end
end

function CHEST.on_take(b, anc, delta, item_key, now)
  if delta <= 0 then
    return
  end
  anc.chest_exp = (anc.chest_exp or 0) - delta
  if anc.chest_exp < 0 then
    anc.chest_exp = 0
    anc.chest_need_audit = true
    BS.counts.anchor_chest_mismatches = (BS.counts.anchor_chest_mismatches or 0) + 1
  end
  if item_key and anc.chest_items then
    local cur = (anc.chest_items[item_key] or 0) - delta
    if cur < 0 then
      anc.chest_items_uncertain = true
      anc.chest_need_audit = true
      anc.chest_swap = true
      BS.counts.anchor_chest_swaps = (BS.counts.anchor_chest_swaps or 0) + 1
    else
      anc.chest_items[item_key] = (cur > 0) and cur or nil
    end
  else
    anc.chest_items_uncertain = true
  end
end

function CHEST.audit(b, anc, m, now)
  local c034 = chest034()
  local ok_c, live_map, cnt = pcall(chest_contents, m, anc.ou)
  if not ok_c then
    local ok_cnt, fallback_cnt = pcall(chest_count, m, anc.ou)
    if not ok_cnt then
      return false, 0, 1
    end
    live_map, cnt = nil, fallback_cnt
  end
  if anc.chest_exp ~= nil then
    local count_mismatch = (cnt ~= anc.chest_exp)
    local swap_mismatch = false
    if not count_mismatch and live_map and anc.chest_items and not anc.chest_items_uncertain then
      swap_mismatch = not maps_equal(live_map, anc.chest_items)
    end
    if count_mismatch or swap_mismatch then
      BS.counts.anchor_chest_mismatches = (BS.counts.anchor_chest_mismatches or 0) + 1
      if swap_mismatch then
        BS.counts.anchor_chest_swaps = (BS.counts.anchor_chest_swaps or 0) + 1
      end
      anc.chest_swap = true
      anc.ext_probe_t = nil
      PLAN.drop_conf(anc)
    else
      anc.chest_swap = nil
      if not anc.has_ext_access then
        PLAN.rise_conf(b, anc, 150)
      end
    end
  end
  anc.chest_exp = cnt
  anc.chest_items = live_map
  anc.chest_items_uncertain = (live_map == nil) or nil
  anc.chest_need_audit = nil
  local step_cap = (anc.has_ext_access or anc.chest_swap) and CHEST_EXT_AUDIT_TICKS or PLAN.safety_cap(b, anc)
  if c034 and not (anc.has_ext_access or anc.chest_swap) then
    local span = math.max(1, math.min(60, floor(step_cap / 4)))
    anc.chest_audit_t = now + step_cap + ((anc.ou * 17) % span)
  else
    anc.chest_audit_t = now + step_cap
  end
  if not anc.has_ext_access and not anc.chest_swap and step_cap >= SAFETY_TICKS and (anc.conf or 0) >= CONF_HIGH then
    anc.safety_step = math.min(#SAFETY_BACKOFF - 1, (anc.safety_step or 0) + 1)
  end
  return true, cnt, 1
end

function PLAN.refresh_meta(anc, m, need_recipe)
  local units = 0
  local c11_on = circ034()
  local cd = c11_on and get_change_detect() or nil
  if not c11_on and anc.cb_kind ~= nil then
    anc.cb_kind = nil
    anc.has_cb = nil
    anc.cb_sig_t = nil
  elseif c11_on and anc.has_cb == true and anc.cb_kind == nil then
    anc.has_cb = nil
  end
  if anc.has_cb == nil then
    if cd and cd.cb_kind then
      local ok_k, kind = pcall(cd.cb_kind, m)
      units = units + 1
      if ok_k and (kind == "none" or kind == "readonly" or kind == "circuit" or kind == "logistic") then
        anc.cb_kind = kind
        anc.has_cb = (kind == "circuit" or kind == "logistic")
      else
        anc.cb_kind = nil
        local ok_cb, cb = pcall(get_cb, m)
        anc.has_cb = (ok_cb and cb ~= nil) or false
      end
    else
      local ok_cb, cb = pcall(get_cb, m)
      anc.has_cb = (ok_cb and cb ~= nil) or false
      units = units + 1
    end
  end
  if c11_on and need_recipe and anc.cb_kind == "circuit" and cd and cd.signals_changed then
    local now = game and game.tick or 0
    local prev_t = anc.cb_sig_t
    local ok_sc, sig_chg = pcall(cd.signals_changed, m, prev_t)
    anc.cb_sig_t = now
    if need_recipe and ok_sc and sig_chg == false and prev_t ~= nil and anc.r_energy ~= nil
        and anc.st ~= nil and not anc.uncertain then
      need_recipe = false
    end
  end
  if anc.has_cb and (anc.conf or 0) > CONF_CB_CAP then
    anc.conf = CONF_CB_CAP
  end
  if anc.uncertain then
    local ok_px, px = pcall(get_proxy, m)
    units = units + 1
    if not (ok_px and px and px.valid) then
      anc.uncertain = nil
    end
  end
  if need_recipe and not anc.is_lab and not anc.is_chest then
    local ok_rec, rec = pcall(get_recipe, m)
    units = units + 1
    if ok_rec and rec then
      local new_name = rec.name
      if anc.r_name ~= nil and anc.r_name ~= new_name then
        PLAN.drop_conf(anc)
        anc.craft_covered = nil
        anc.craft_audit_t = nil
      end
      anc.r_name = new_name
      anc.r_energy = tonumber(rec.energy) or 0.5
      anc.r_cat = rec.categories and rec.categories[1] or nil
    else
      anc.r_name, anc.r_energy, anc.r_cat = nil, nil, nil
      anc.craft_covered = nil
      anc.craft_audit_t = nil
    end
    local usage = get_energy_usage(m)
    local ok_cbn, cbon = pcall(get_cons_bonus, m)
    anc.ep = usage * math.max(0.2, 1 + (ok_cbn and cbon or 0))
    if anc.is_burner == nil then
      local ok_b, bn = pcall(get_burner, m)
      anc.is_burner = (ok_b and bn ~= nil) or false
    end
  end
  if not anc.is_lab and not anc.is_chest and (anc.spd == nil or anc.pb == nil) then
    local ok_sp, spd = pcall(get_craft_speed, m)
    anc.spd = (ok_sp and spd and spd > 0) and spd or 0
    local ok_pb, pb = pcall(get_prod_bonus, m)
    anc.pb = (ok_pb and pb) or 0
    units = units + 2
  end
  return units
end

function PLAN.is_craft_subscribed(r_name)
  if not (craft034() and r_name) then
    return false
  end
  local re = loaded.get("recipe_events")
  return re ~= nil and re.is_recipe_subscribed ~= nil and re.is_recipe_subscribed(r_name) == true
end

function PLAN.is_craft_covered(b, anc)
  if not (craft034() and anc and not anc.is_lab and not anc.is_chest and not anc.is_silo
      and #anc.out_u > 0 and anc.st == "working" and (anc.conf or 0) >= CONF_HIGH
      and not anc.uncertain and not anc.out_blocked and not anc.has_cb
      and anc.r_energy ~= nil and anc.r_energy > 0 and (anc.spd or 0) > 0
      and not PNET.brownout(b, anc)) then
    return false
  end
  return PLAN.is_craft_subscribed(anc.r_name)
end

function PLAN.craft_safety_iv(b, anc)
  local cap = PLAN.safety_cap(b, anc)
  if anc.rate and anc.rate > 0 then
    local ct = ceil(1 / anc.rate)
    local max_h = SAFETY_BACKOFF[#SAFETY_BACKOFF]
    local need = ct + math.max(30, ceil(ct * 0.5))
    if need > cap then
      return math.min(max_h, need)
    end
  end
  return cap
end

function PLAN.mark_out_blocked(b, anc, now, blocked_u)
  if blocked_u ~= nil and b and b.actors then
    local a = b.actors[blocked_u]
    if a then
      a.out_blk = true
    end
    recompute_out_blocked(b, anc)
  else
    anc.out_blocked = true
  end
  if anc.out_blocked and anc.craft_covered then
    anc.craft_covered = nil
    anc.craft_audit_t = nil
    if not anc.due or anc.due > now + 1 then
      due_at(b, anc, now + 1)
    end
  end
end

function PLAN.plan_machine(b, anc, m, st, cp, now, hs_land)
  if anc.is_silo then
    local ok_rs, rst = pcall(get_silo_status, m)
    if ok_rs and rst ~= nil and defines and defines.rocket_silo_status
        and rst ~= defines.rocket_silo_status.building_rocket then
      return nil, 1
    end
  end
  if anc.is_lab then
    if st == "lab_idle" then
      return "indefinite", 0
    end
    if st == "working" or st == "low_power" then
      local ok_sp, spd = pcall(get_lab_speed, m)
      local ok_ue, ue = pcall(get_lab_unit_energy, m)
      if ok_sp and ok_ue and spd > 0 and ue > 0 then
        return math.max(1, ceil(ue / spd)), 2
      end
    end
    return nil, 0
  end
  if st ~= "working" and st ~= "low_power" then
    return nil, 0
  end
  local dp = nil
  local units = 0
  if st == "low_power" then
    if anc.rate and anc.rate > 0 then
      dp = anc.rate
    end
  elseif anc.r_energy and anc.r_energy > 0 and anc.spd and anc.spd > 0 then
    dp = anc.spd / (anc.r_energy * 60)
    anc.rate = dp
  elseif anc.rate and anc.rate > 0 then
    dp = anc.rate
  end
  if not (dp and dp > 0 and cp ~= nil and cp < 1) then
    return nil, units
  end
  local rem_c = math.max(0, 1.0 - cp)
  local dt_craft = (rem_c <= 1.05 * dp) and 1 or (floor((rem_c + 1e-6) / dp) + 1)
  local dt_prod = dt_craft
  if (anc.pb or 0) > 0 then
    local ok_bp, bp = pcall(get_bonus_prog, m)
    units = units + 1
    if ok_bp and bp and bp < 1 then
      local dp_b = dp * anc.pb
      local rem_b = math.max(0, 1.0 - bp)
      local dt_bonus = (rem_b <= 1.05 * dp_b) and 1 or (floor((rem_b + 1e-6) / dp_b) + 1)
      dt_prod = math.min(dt_craft, dt_bonus)
    end
  end
  local dt_fuel = nil
  local dt_wake = dt_prod
  if anc.is_burner then
    local ok_b, bn = pcall(get_burner, m)
    units = units + 1
    if ok_b and bn then
      local ok_r, rem_f = pcall(get_burner_rem, bn)
      local ok_fc, fcnt = pcall(get_burner_cnt, bn)
      units = units + 2
      if ok_r and rem_f and rem_f > 0 and (not ok_fc or fcnt == 0) and anc.ep and anc.ep > 0 then
        dt_fuel = math.max(1, ceil(rem_f / anc.ep))
        dt_wake = math.min(dt_wake, dt_fuel)
      end
    end
  end
  if #anc.out_u > 0 then
    local min_leg = nil
    local min_ret = nil
    local any_idle_out = false
    for _, u in ipairs(anc.out_u) do
      local a = b.actors[u]
      if a and H.hand and H.hand.leg_full then
        local lf = H.hand.leg_full(a)
        if lf > 0 then
          min_leg = min_leg and math.min(min_leg, lf) or lf
        end
        if not a.hs and not a.swing_t then
          if a.ret_t and a.ret_t > now then
            min_ret = min_ret and math.min(min_ret, a.ret_t) or a.ret_t
          else
            any_idle_out = true
          end
        end
      end
    end
    if min_leg and dt_prod < 2 * min_leg then
      if not hs_land and not any_idle_out and min_ret and min_ret > now + dt_prod then
        local boundary = min_ret - now
        if dt_fuel then
          boundary = math.min(boundary, dt_fuel)
        end
        dt_wake = boundary
      end
    end
  end
  return dt_wake, units
end

function BQ.period(anc)
  local rate = anc and anc.rate
  if anc034() and (not rate or rate <= 0) and anc and anc.st == "working" and anc.r_energy and anc.r_energy > 0 and anc.spd and anc.spd > 0 then
    rate = anc.spd / (anc.r_energy * 60)
  end
  if rate and rate > 0 then
    local ct = floor(1 / rate + 0.5)
    if ct > 0 and ct <= 75 then
      return math.max(12, math.min(BQ_POLL_TICKS, floor(ct * 0.4)))
    end
  end
  return BQ_POLL_TICKS
end

local function capture_bq_snap(b, anc, bu)
  local snaps = anc.bq_snap
  if not snaps then
    snaps = {}
    anc.bq_snap = snaps
  end
  local snap = snaps[bu]
  if not snap then
    snap = {}
    snaps[bu] = snap
  end
  local base_u = bu * LANE_KEYS
  local cnt = 0
  for i = 1, LANE_KEYS do
    local lr = b.lanes[base_u + i]
    if lr then
      cnt = i
      local off = (i - 1) * 6
      snap[off + 1] = lr[1] or -1
      snap[off + 2] = lr[2] or -1
      snap[off + 3] = lr[3] or -1
      snap[off + 4] = lr[4] or -1
      snap[off + 5] = lr[10] or false
      snap[off + 6] = lr[11] or false
    end
  end
  for i = 1, cnt - 1 do
    if not b.lanes[base_u + i] then
      local off = (i - 1) * 6
      snap[off + 1], snap[off + 2], snap[off + 3], snap[off + 4] = -1, -1, -1, -1
      snap[off + 5], snap[off + 6] = false, false
    end
  end
  snap.n = cnt
  return snap
end

local function capture_bq_snap_obs(b, anc, bu, n_lines)
  local snaps = anc.bq_snap
  if not snaps then
    snaps = {}
    anc.bq_snap = snaps
  end
  local snap = snaps[bu]
  if not snap then
    snap = {}
    snaps[bu] = snap
  end
  local base_u = bu * LANE_KEYS
  local now = game and game.tick or 0
  local cnt = 0
  for i = 1, n_lines do
    local lr = b.lanes[base_u + i]
    local off = (i - 1) * 6
    if lr and (lr[5] == now or not poll_has_lr[i]) then
      cnt = i
      snap[off + 1] = lr[1] or -1
      snap[off + 2] = lr[2] or -1
      snap[off + 3] = lr[3] or -1
      snap[off + 4] = lr[4] or -1
      snap[off + 5] = lr[10] or false
      snap[off + 6] = lr[11] or false
    elseif poll_has_lr[i] then
      cnt = i
      snap[off + 1] = poll_n[i]
      snap[off + 2] = poll_p1[i]
      snap[off + 3] = poll_pn[i]
      snap[off + 4] = poll_tot[i]
      snap[off + 5] = poll_fu[i]
      snap[off + 6] = poll_bu[i]
    elseif i <= (snap.n or 0) then
      snap[off + 1], snap[off + 2], snap[off + 3], snap[off + 4] = -1, -1, -1, -1
      snap[off + 5], snap[off + 6] = false, false
    end
  end
  snap.n = cnt
end

function BQ.has_waiter(b, anc, bu)
  for _, u in ipairs(anc.in_u) do
    local a = b.actors[u]
    if a and a[2] == bu and (a[21] == 2 or a.bq_wait) then
      return true
    end
  end
  return false
end

function BQ.rearm_belt(b, bu, skip_ou)
  local map = b.anchor_belt and b.anchor_belt[bu]
  local br = b.belts and b.belts[bu]
  if not (map and br and br[1] and br[1].valid and br[16]) then
    return
  end
  local n = 0
  for ou in pairs(map) do
    if ou ~= skip_ou then
      n = n + 1
      rearm_ous[n] = ou
    end
  end
  if n == 0 then
    return
  end
  for i = n + 1, #rearm_ous do
    rearm_ous[i] = nil
  end
  if n > 1 then
    table.sort(rearm_ous)
  end
  local now = game and game.tick or 0
  local best_t, best_ou = nil, nil
  for i = 1, n do
    local ou = rearm_ous[i]
    local anc = b.anchors and b.anchors[ou]
    if anc and not anc.away and BQ.has_waiter(b, anc, bu) then
      local t = anc.bq_due and anc.bq_due[bu]
      if not t or t <= now then
        t = now + math.max(1, BQ.period(anc))
        anc.bq_due = anc.bq_due or {}
        anc.bq_due[bu] = t
      end
      if not best_t or t < best_t then
        best_t = t
        best_ou = ou
      end
    end
  end
  if best_t and best_ou then
    BQ.watch(b, bu, best_ou, now, best_t - now)
  end
end

function BQ.watch(b, bu, ou, now, per_override)
  local br = b and b.belts and b.belts[bu]
  if not (O.mach_anchor == true and br and br[1] and br[1].valid and br[16]) then
    return
  end
  local anc = b.anchors and b.anchors[ou]
  local wait = per_override or BQ.period(anc)
  local t = now + math.max(1, wait)
  b.anchor_bq = b.anchor_bq or {}
  b.anchor_bdue = b.anchor_bdue or {}
  if not anc034() then
    local old = b.anchor_bdue[bu]
    if old and old.ou == ou and old.t <= t then
      return
    end
    b.anchor_bdue[bu] = { t = t, ou = ou }
    local bucket = b.anchor_bq[t]
    if not bucket then
      bucket = {}
      b.anchor_bq[t] = bucket
    end
    bucket[#bucket + 1] = bu
    if not b.anchor_bqt or t < b.anchor_bqt then
      b.anchor_bqt = t
    end
    return
  end
  if anc then
    anc.bq_due = anc.bq_due or {}
    local prev_t = anc.bq_due[bu]
    if prev_t and prev_t > now and prev_t <= t then
      t = prev_t
    else
      anc.bq_due[bu] = t
    end
    if not (anc.bq_snap and anc.bq_snap[bu]) then
      capture_bq_snap(b, anc, bu)
    end
  end
  local old = b.anchor_bdue[bu]
  if old and old.t <= t then
    return
  end
  b.anchor_bdue[bu] = { t = t, ou = ou }
  local bucket = b.anchor_bq[t]
  if not bucket then
    bucket = {}
    b.anchor_bq[t] = bucket
  end
  bucket[#bucket + 1] = bu
  if not b.anchor_bqt or t < b.anchor_bqt then
    b.anchor_bqt = t
  end
end

local function probe_belt_shared(b, bu, lines, n_lines, now, ins_opt)
  local units, probe_changed, any_read_now = 0, false, false
  local changed_lane, multi_changed = nil, false
  local base_u = bu * LANE_KEYS
  for i = 1, n_lines do
    local lr = b.lanes[base_u + i]
    if lr then
      poll_has_lr[i] = true
      if lr[5] == now then
        any_read_now = true
        poll_n[i] = lr[1] or -1
        poll_p1[i] = lr[2] or -1
        poll_pn[i] = lr[3] or -1
        poll_tot[i] = lr[4] or -1
        poll_fu[i] = lr[10] or false
        poll_bu[i] = lr[11] or false
      else
        local f = H.fns(lines, i)
        local n, p1, pn, total
        if O.two_call and BS.two_call_line then
          n, p1, pn, total = BS.two_call_line(lines[i], lr, f)
        else
          n, p1, pn, total = H.check_line(lines[i], f)
        end
        BS.counts.checked = (BS.counts.checked or 0) + 1
        if H.mark then H.mark(base_u + i, "anchor", n) end
        units = units + 1
        local same = (n == lr[1] and p1 == lr[2] and pn == lr[3] and total == lr[4])
        local fu, bu_id = lr[10] or false, lr[11] or false
        if same and n > 0 and BS.identity and (n == 1 or pn - p1 == GAP * (n - 1)) then
          local shifted, nfu, nbu = H.front_moved(lines[i], lr, f, bu, i)
          if shifted then
            same = false
            fu = nfu or false
            bu_id = nbu or false
          end
        end
        poll_n[i] = n
        poll_p1[i] = p1
        poll_pn[i] = pn
        poll_tot[i] = total
        poll_fu[i] = fu
        poll_bu[i] = bu_id
        if not same then
          probe_changed = true
          if ins_opt then
            if not multi_changed and changed_lane == nil then
              changed_lane = i
            else
              changed_lane = nil
              multi_changed = true
            end
          end
        end
      end
    else
      poll_has_lr[i] = false
    end
  end
  return units, probe_changed, any_read_now, changed_lane
end

local function anchor_matches_obs(anc, bu, n_lines, probe_changed, any_read_now)
  local snap = anc.bq_snap and anc.bq_snap[bu]
  if not snap then
    return probe_changed or any_read_now
  end
  local snap_n = snap.n or 0
  for i = 1, n_lines do
    local off = (i - 1) * 6
    if poll_has_lr[i] then
      if i > snap_n
          or poll_n[i] ~= snap[off + 1]
          or poll_p1[i] ~= snap[off + 2]
          or poll_pn[i] ~= snap[off + 3]
          or poll_tot[i] ~= snap[off + 4]
          or poll_fu[i] ~= snap[off + 5]
          or poll_bu[i] ~= snap[off + 6] then
        return true
      end
    elseif i <= snap_n and (snap[off + 1] or -1) ~= -1 then
      return true
    end
  end
  return false
end

local function collect_bq_waiters(b, bu, entry)
  local map = b.anchor_belt and b.anchor_belt[bu]
  local n_ous = 0
  if map then
    for ou in pairs(map) do
      n_ous = n_ous + 1
      bq_ous[n_ous] = ou
    end
  elseif entry.ou then
    n_ous = 1
    bq_ous[1] = entry.ou
  end
  if n_ous == 0 then
    return 0
  end
  for i = n_ous + 1, #bq_ous do
    bq_ous[i] = nil
  end
  if n_ous > 1 then
    table.sort(bq_ous)
  end

  local wn = 0
  for idx = 1, n_ous do
    local ou = bq_ous[idx]
    local anc = b.anchors and b.anchors[ou]
    if anc then
      local tlist = pw_targets[wn + 1]
      if not tlist then
        tlist = {}
        pw_targets[wn + 1] = tlist
      end
      local tn = 0
      for _, u in ipairs(anc.in_u) do
        local a = b.actors[u]
        if a and a[2] == bu and (a[21] == 2 or a.bq_wait) then
          tn = tn + 1
          tlist[tn] = u
        end
      end
      for j = tn + 1, #tlist do
        tlist[j] = nil
      end
      if tn > 0 then
        wn = wn + 1
        pw_ou[wn] = ou
        pw_anc[wn] = anc
        pw_tn[wn] = tn
        pw_due[wn] = (anc.bq_due and anc.bq_due[bu]) or ((ou == entry.ou) and entry.t or nil)
      else
        if anc.bq_due then anc.bq_due[bu] = nil end
        if anc.bq_snap then anc.bq_snap[bu] = nil end
      end
    end
  end
  return wn
end

local function poll_belt_shared(b, p, bu, entry, now, period)
  local br = b.belts and b.belts[bu]
  if not (br and br[1] and br[1].valid and br[16]) then
    return 0
  end
  local wn = collect_bq_waiters(b, bu, entry)
  if wn == 0 then
    return 0
  end

  local belt = br[1]
  local lines = H.lines_of(belt, bu)
  local n_lines = #lines
  local ins_opt = O.det_split and O.det_fullread_opt and O.det_ins_opt
  local units, probe_changed, any_read_now, changed_lane = probe_belt_shared(b, bu, lines, n_lines, now, ins_opt)

  local any_acted_here = false
  local min_ev_period = nil
  for w = 1, wn do
    local anc = pw_anc[w]
    local chg = anchor_matches_obs(anc, bu, n_lines, probe_changed, any_read_now)
    pw_changed[w] = chg
    if chg then
      if anc.bq_due then anc.bq_due[bu] = nil end
      local ep = BQ.period(anc)
      if not min_ev_period or ep < min_ev_period then
        min_ev_period = ep
      end
      local ou = pw_ou[w]
      if b.anchors and b.anchors[ou] == anc then
        local tlist = pw_targets[w]
        local tn = pw_tn[w]
        for ti = 1, tn do
          local cu, acted = check_actor(b, anc, tlist[ti], p, now)
          units = units + cu
          if acted then
            any_acted_here = true
          end
        end
      end
    end
  end

  if probe_changed and not any_acted_here and H.event_belt then
    local ev_per = min_ev_period or BQ.period((b.anchors and entry.ou and b.anchors[entry.ou]) or pw_anc[1])
    local eu, ex = H.event_belt(b, bu, p, ev_per, nil, nil, ins_opt and changed_lane or nil)
    units = units + (eu or 0) + (ex or 0)
  end

  for w = 1, wn do
    if not pw_changed[w] then
      local dt_due = pw_due[w]
      local anc = pw_anc[w]
      if dt_due and dt_due > now and b.anchors and b.anchors[pw_ou[w]] == anc then
        BQ.watch(b, bu, pw_ou[w], now, dt_due - now)
      end
    end
  end
  for w = 1, wn do
    local ou = pw_ou[w]
    local anc = pw_anc[w]
    if b.anchors and b.anchors[ou] == anc then
      if pw_changed[w] then
        local tlist = pw_targets[w]
        local tn = pw_tn[w]
        local still_bq = false
        for ti = 1, tn do
          local u = tlist[ti]
          local ac = b.actors[u]
          if ac and b.anchor_actor and b.anchor_actor[u] == ou then
            units = units + ACT.schedule_next(b, anc, u, now, period, false)
            if ac[21] == 2 or ac.bq_wait then
              still_bq = true
            end
          end
        end
        if still_bq then
          BQ.watch(b, bu, ou, now)
          capture_bq_snap_obs(b, anc, bu, n_lines)
        else
          if anc.bq_due then anc.bq_due[bu] = nil end
          if anc.bq_snap then anc.bq_snap[bu] = nil end
        end
      else
        local dt_due = pw_due[w]
        if not dt_due or dt_due <= now then
          if anc.bq_due then anc.bq_due[bu] = nil end
          BQ.watch(b, bu, ou, now)
        end
        capture_bq_snap_obs(b, anc, bu, n_lines)
      end
    end
  end
  return units
end

function BQ.poll_belt(b, p, bu, entry, now, period)
  if anc034() then
    return poll_belt_shared(b, p, bu, entry, now, period)
  end
  local anc = b.anchors and b.anchors[entry.ou]
  local br = b.belts and b.belts[bu]
  if not (anc and br and br[1] and br[1].valid and br[16]) then
    return 0
  end
  local targets = {}
  for _, u in ipairs(anc.in_u) do
    local a = b.actors[u]
    if a and a[2] == bu and (a[21] == 2 or a.bq_wait) then
      targets[#targets + 1] = u
    end
  end
  if #targets == 0 then
    return 0
  end
  local belt = br[1]
  local lines = H.lines_of(belt, bu)
  local units, changed, unread = 0, false, false
  local ins_opt = O.det_split and O.det_fullread_opt and O.det_ins_opt
  local changed_lane = nil
  for i = 1, #lines do
    local lr = b.lanes[bu * LANE_KEYS + i]
    if lr then
      if lr[5] == now then
        -- Already read this tick by another caller.
      else
        unread = true
        local f = H.fns(lines, i)
        local n, p1, pn, total
        if O.two_call and BS.two_call_line then
          n, p1, pn, total = BS.two_call_line(lines[i], lr, f)
        else
          n, p1, pn, total = H.check_line(lines[i], f)
        end
        BS.counts.checked = (BS.counts.checked or 0) + 1
        if H.mark then H.mark(bu * LANE_KEYS + i, "anchor", n) end
        units = units + 1
        local same = (n == lr[1] and p1 == lr[2] and pn == lr[3] and total == lr[4])
        if same and n > 0 and BS.identity and (n == 1 or pn - p1 == GAP * (n - 1)) then
          if H.front_moved(lines[i], lr, f, bu, i) then
            same = false
          end
        end
        if not same then
          if ins_opt then
            if not changed then
              changed = true
              changed_lane = i
            else
              changed_lane = nil
              break
            end
          else
            changed = true
            break
          end
        end
      end
    end
  end
  if not unread then
    BQ.watch(b, bu, entry.ou, now)
    return units
  end
  if changed then
    local any_acted_here, still_bq = false, false
    for _, u in ipairs(targets) do
      local cu, acted, _, _, ac = check_actor(b, anc, u, p, now)
      units = units + cu
      if acted then
        any_acted_here = true
      end
      if ac then
        units = units + ACT.schedule_next(b, anc, u, now, period, false)
        if ac[21] == 2 or ac.bq_wait then
          still_bq = true
        end
      end
    end
    if not any_acted_here and H.event_belt then
      local eu, ex = H.event_belt(b, bu, p, BQ.period(anc), nil, nil, ins_opt and changed_lane or nil)
      units = units + (eu or 0) + (ex or 0)
    end
    if still_bq then
      BQ.watch(b, bu, entry.ou, now)
    end
  else
    BQ.watch(b, bu, entry.ou, now)
  end
  return units
end

function BQ.drain(b, p, now, period)
  local bq = b.anchor_bq
  if not (bq and b.anchor_bdue) then
    return 0
  end
  local units = 0
  local bt = b.anchor_bqt or now
  local track_stale = anc034() or prof034_on()
  while bt <= now do
    local bucket = bq[bt]
    if bucket then
      bq[bt] = nil
      if #bucket > 1 then
        table.sort(bucket)
      end
      local last_bu = nil
      for i = 1, #bucket do
        local bu = bucket[i]
        if bu ~= last_bu then
          last_bu = bu
          local entry = b.anchor_bdue[bu]
          local anc_e = entry and entry.ou and b.anchors and b.anchors[entry.ou]
          if anc_e and anc_e.away and entry.t == bt then
            b.anchor_bdue[bu] = nil
            BQ.rearm_belt(b, bu, entry.ou)
          elseif entry and entry.t == bt then
            b.anchor_bdue[bu] = nil
            local bq_age = math.max(0, now - bt)
            BS.counts.anchor_bq_age_sum = (BS.counts.anchor_bq_age_sum or 0) + bq_age
            if bq_age > (BS.counts.anchor_bq_age_max or 0) then
              BS.counts.anchor_bq_age_max = bq_age
            end
            BS.counts.anchor_bq_polls = (BS.counts.anchor_bq_polls or 0) + 1
            local chk0, rd0 = BS.counts.checked or 0, BS.counts.read or 0
            local bname, tbq
            if profile.active then
              local banc = entry.ou and b.anchors and b.anchors[entry.ou]
              bname = (banc and banc.is_chest) and "bs.anchor.chest" or "bs.anchor.mach"
              tbq = profile.accum_start(bname)
            end
            local ok, u = requeue.run(b, "belt", bu, BQ.poll_belt, b, p, bu, entry, now, period)
            if ok then
              units = units + u
            else
              b.anchor_bdue[bu] = nil
              BQ.watch(b, bu, entry.ou, now, u)
              requeue.say()
            end
            if profile.active and tbq then
              profile.accum_stop(bname, tbq)
            end
            BS.counts.anchor_bq_lane_checks = (BS.counts.anchor_bq_lane_checks or 0) + ((BS.counts.checked or 0) - chk0)
            BS.counts.anchor_bq_lane_reads = (BS.counts.anchor_bq_lane_reads or 0) + ((BS.counts.read or 0) - rd0)
          elseif track_stale then
            note_c1("q_anchor_stale", 1)
          end
        elseif track_stale then
          note_c1("q_anchor_stale", 1)
        end
      end
    end
    bt = bt + 1
  end
  b.anchor_bqt = now + 1
  return units
end

function ACT.schedule_next(b, anc, u, now, period, from_wrap)
  local ac = b.actors[u]
  if not ac or not H.schedule_actor then
    return 0
  end
  local per = math.max(1, period or 6)
  local smap = st_map()
  local units = 0
  local v = ac[5] or 0

  if ac[3] then
    local lt = (ac.hs and not ac.hs[5] and not ac.hs[7] and now < ac.hs[1] and ac.hs[1])
        or (ac.swing_t and now < ac.swing_t and ac.swing_t)
    if v > 0 then
      ac.out_retry_n = nil
      if lt and lt > now then
        H.schedule_actor(b, u, lt, nil, "anchor")
      else
        local ic = ac[6] or 0
        local rb = ac[3] and b.belts[ac[3]]
        local hand_active
        if O.anchor_prod_v2 then
          hand_active = H.hand and H.hand.on()
              and not anc.out_blocked and anc.st ~= "full_output"
              and (ac.hp ~= nil or (ac.hs ~= nil and not ac.hs[5] and not ac.hs[7]))
        else
          hand_active = H.hand and H.hand.on()
        end
        local wait
        if hand_active or ic <= 2 then
          wait = per
        elseif rb and not rb[16] then
          wait = math.min(PLAN.safety_cap(b, anc), 12 * (2 ^ math.min(4, ic - 3)))
        elseif rb and rb[16] then
          wait = math.min(30, per * (2 ^ math.min(3, ic - 2)))
        else
          wait = math.min(60, per * 2)
        end
        if (O.anchor_prod_v2 and ac.hs and ac.hs[5])
            or (ic >= 1 and anc.st ~= "working" and anc.st ~= "low_power") then
          if O.anchor_prod_v2 and ac.hs and ac.hs[5] then
            PLAN.mark_out_blocked(b, anc, now, u)
          else
            local ok_os, ost = pcall(H.get_status, ac[1])
            units = units + 1
            if ok_os and smap[ost] == "wait_dest" then
              PLAN.mark_out_blocked(b, anc, now, u)
            end
          end
        end
        H.schedule_actor(b, u, now + wait, ac[3], "anchor")
      end
      return units
    end

    if not anc.is_chest and (anc.out_has or anc.st == "full_output") then
      if write.bytes.on then
        write.count_cause("anc_out_retry")
      end
      local ok_o, oc = pcall(out_count, anc.m)
      units = units + 1
      if ok_o then
        anc.out_has = oc > 0
      end
    end
    if not anc.is_chest and anc.out_has then
      local ok_os, ost = pcall(H.get_status, ac[1])
      units = units + 1
      if ok_os and smap[ost] == "wait_dest" then
        ac.out_retry_n = nil
        PLAN.mark_out_blocked(b, anc, now, u)
        local wait = math.min(30, per * 2)
        if O.anchor_prod_v2 then
          local ic = ac[6] or 0
          local rb = ac[3] and b.belts[ac[3]]
          if ic <= 1 then
            wait = math.min(30, per * 2)
          elseif rb and not rb[16] then
            wait = math.min(PLAN.safety_cap(b, anc), 12 * (2 ^ math.min(4, ic - 2)))
          elseif rb and rb[16] then
            wait = math.min(30, per * (2 ^ math.min(3, ic - 1)))
          end
        end
        H.schedule_actor(b, u, now + wait, ac[3], "anchor")
      else
        ac.out_blk = nil
        anc.out_blocked = nil
        if O.anchor_swing_sleep and ac.ret_t and now < ac.ret_t + 1 then
          ac.out_retry_n = nil
          H.schedule_actor(b, u, math.max(now + 1, ac.ret_t + 1), nil, "anchor")
        elseif from_wrap then
          ac.out_retry_n = nil
          H.schedule_actor(b, u, now + 1, nil, "anchor")
        else
          local rn = (ac.out_retry_n or 0) + 1
          ac.out_retry_n = rn
          local cap = PLAN.safety_cap(b, anc)
          local wait = math.min(cap, per * (2 ^ math.min(8, rn - 1)))
          H.schedule_actor(b, u, now + wait, nil, "anchor")
        end
      end
    else
      ac.out_blk = nil
      ac.out_retry_n = nil
      anc.out_blocked = nil
      if H.cancel_actor then
        H.cancel_actor(b, u)
      end
    end
    return units
  end

  -- Input inserter (`ac[3] == nil`).
  local lt = (ac.hs and not ac.hs[5] and not ac.hs[7] and now < ac.hs[1] and ac.hs[1])
      or (ac.swing_t and now < ac.swing_t and ac.swing_t)
  if v > 0 then
    if not (lt and lt > now) and H.hand and H.hand.predict_land then
      lt = H.hand.predict_land(b, ac, now)
    end
    local nxt = (lt and lt > now) and lt or (now + per)
    ac[21] = nil
    H.schedule_actor(b, u, nxt, nil, "anchor")
    if anc.st == "starved" and (not anc.due or anc.due > nxt) then
      due_at(b, anc, nxt)
    end
    return units
  end

  if from_wrap then
    local lf = (H.hand and H.hand.leg_full) and H.hand.leg_full(ac) or 0
    local fdt = (lf > 1) and math.min(10, math.max(2, lf - 1)) or 6
    ac[21] = nil
    ac.wrap_wait = now
    H.schedule_actor(b, u, now + fdt, nil, "anchor")
    return units
  end

  local ok_is, ist = pcall(H.get_status, ac[1])
  units = units + 1
  local st_in = ok_is and smap[ist] or nil
  if st_in == "wait_dest" then
    ac[21] = 2
    ac.bq_wait = nil
    if H.cancel_actor then
      H.cancel_actor(b, u)
    end
    if ac[2] and b.belts[ac[2]] and b.belts[ac[2]][16] then
      BQ.watch(b, ac[2], anc.ou, now)
    end
    return units
  end

  ac[21] = 1
  ac.bq_wait = nil
  if O.anchor_swing_sleep and ac.ret_t and now < ac.ret_t + 1 then
    H.schedule_actor(b, u, math.max(now + 1, ac.ret_t + 1), nil, "anchor")
    return units
  end
  local lf = (H.hand and H.hand.leg_full) and H.hand.leg_full(ac) or 0
  local br2 = ac[2] and b.belts[ac[2]]
  local has_it = br2 and belt_has_items(b, ac[2])
  if st_in == "wait_src" and br2 and not has_it then
    if br2[16] then
      ac.bq_wait = true
      if H.cancel_actor then
        H.cancel_actor(b, u)
      end
      BQ.watch(b, ac[2], anc.ou, now)
    else
      H.schedule_actor(b, u, now + PLAN.safety_cap(b, anc), ac[2], "anchor")
    end
    return units
  end
  local ic = ac[6] or 0
  local dt = (ic <= 0) and per or math.min(24, math.max(per, lf > 1 and (lf - 1) or per))
  H.schedule_actor(b, u, now + dt, nil, "anchor")
  return units
end

function ACT.step(b, u, p, period)
  if not (O.mach_anchor == true and b and b.anchors) then
    return 0
  end
  local a = b.actors and b.actors[u]
  local now = game.tick
  if not a or a[8] == now then
    return 0
  end
  local ou = b.anchor_actor and b.anchor_actor[u]
  local anc = ou and b.anchors[ou]
  if not (anc and anc.m and anc.m.valid) then
    return 0
  end
  local per = math.max(1, period or 6)

  if a.out_pending then
    local op_t = a.out_pending
    a.out_pending = nil
    local v = H.actor_value(a)
    if v == nil then
      local cu = check_actor(b, anc, u, p, now)
      return cu
    end
    local dt = math.max(1, now - op_t)
    local was = a[5]
    a[5], a[6], a[7], a[8] = v, 0, nil, now
    a[21] = nil
    a.swing_t = nil
    a.wrap_wait = nil
    if O.machine_sleep then
      a[17], a[18] = 0, now
    end
    BS.counts.actors = (BS.counts.actors or 0) + 1
    BS.counts.acted = (BS.counts.acted or 0) + 1
    if v == 0 then
      local u1, x1 = H.acted(b, a, false, true, dt, p, was)
      if O.anchor_swing_sleep and not a.ret_t and H.hand and H.hand.leg_full then
        local lf = H.hand.leg_full(a)
        if lf > 1 then
          a.ret_t = now + lf - 1
        end
      end
      a.out_blk = nil
      anc.out_blocked = nil
      local units = (u1 or 0) + (x1 or 0)
      if O.anchor_prod_v2 then
        if anc.st == "full_output" and (not anc.due or anc.due > now + 1) then
          due_at(b, anc, now + 1)
        end
        return units + ACT.schedule_next(b, anc, u, now, per, false)
      end
      return units
    end
    local u1, x1 = H.acted(b, a, true, false, dt, p, was)
    local units = (u1 or 0) + (x1 or 0)
    return units + ACT.schedule_next(b, anc, u, now, per, false)
  end

  local cu, acted, _, did_put, ac = check_actor(b, anc, u, p, now)
  if not ac then
    return cu
  end
  if ac[3] then
    if did_put and ac[5] == 0 then
      ac.out_blk = nil
      anc.out_blocked = nil
      if anc.st == "full_output" and (not anc.due or anc.due > now + 1) then
        due_at(b, anc, now + 1)
      end
    end
  elseif did_put and ac[5] == 0 and anc.st == "starved" and (not anc.due or anc.due > now + 1) then
    due_at(b, anc, now + 1)
  end
  return cu + ACT.schedule_next(b, anc, u, now, per, false)
end

local function chest_need_meta(anc)
  return anc.has_cb == nil or anc.uncertain
      or (not circ034() and anc.cb_kind ~= nil)
      or (circ034() and anc.has_cb == true and anc.cb_kind == nil)
end

local function check_chest_anchor(b, anc, p, now, period)
  local m = anc.m
  if anc.cg_key == nil then
    CHEST.grid_register(b, anc, false)
  end
  local c034 = chest034()
  local legacy_model = (not c034) and (O.anchor_chest_model == true)
  local units = 0
  local cnt, changed
  local use_pred = legacy_model
  local did_meta = false
  if c034 then
    if anc.is_logistic or anc.mtype ~= "container" or anc.uncertain or anc.chest_swap then
      anc.chest_closed = false
      anc.has_ext_access = true
    else
      if chest_need_meta(anc) then
        did_meta = true
        units = units + PLAN.refresh_meta(anc, m, false)
      end
      if anc.has_cb ~= false or (anc.cb_kind ~= nil and anc.cb_kind ~= "none") then
        anc.chest_closed = false
        anc.has_ext_access = true
      elseif anc.chest_closed == nil or anc.has_ext_access == nil or anc.ext_probe_t == nil or now >= anc.ext_probe_t then
        units = units + CHEST.probe_accessors(b, anc, now)
      elseif anc.chest_closed == true and is_player_opened(m) then
        anc.chest_closed = false
        anc.has_ext_access = true
        anc.ext_probe_t = now + CHEST_PROBE_TICKS + (anc.ou % 60)
        BS.counts.anchor_chest_ext = (BS.counts.anchor_chest_ext or 0) + 1
      end
    end
    use_pred = (anc.chest_closed == true and not anc.has_ext_access)
  end

  if not use_pred then
    if c034 then
      anc.chest_exp = nil
      anc.chest_items = nil
      anc.chest_items_uncertain = nil
      anc.chest_audit_t = nil
      anc.chest_need_audit = nil
      anc.chest_swap = nil
      anc.chest_closed = false
    elseif anc.chest_exp ~= nil or anc.has_ext_access ~= nil or anc.chest_audit_t ~= nil then
      CHEST.clear(anc)
    end
    local ok_c
    ok_c, cnt = pcall(chest_count, m, anc.ou)
    if not ok_c then
      drop_anchor(b, anc.ou)
      return 1
    end
    units = units + 1 + ((not did_meta and chest_need_meta(anc)) and PLAN.refresh_meta(anc, m, false) or 0)
    BS.counts.anchor_checks = (BS.counts.anchor_checks or 0) + 1
    changed = (anc.chest_cnt == nil) or (cnt ~= anc.chest_cnt)
    anc.chest_cnt = cnt
    anc.st = cnt > 0 and "working" or "starved"
    if anc.safety_t and now >= anc.safety_t then
      anc.safety_t = nil
      if not changed and (anc.conf or 0) >= CONF_HIGH then
        anc.safety_step = math.min(#SAFETY_BACKOFF - 1, (anc.safety_step or 0) + 1)
      end
    end
    if not changed then
      PLAN.rise_conf(b, anc, 150)
    end
  else
    if chest_need_meta(anc) then
      units = units + PLAN.refresh_meta(anc, m, false)
    end
    if legacy_model and (anc.has_ext_access == nil or anc.ext_probe_t == nil or now >= anc.ext_probe_t) then
      units = units + CHEST.probe_accessors(b, anc, now)
    end
    BS.counts.anchor_checks = (BS.counts.anchor_checks or 0) + 1
    if anc.safety_t and now >= anc.safety_t then
      anc.safety_t = nil
    end
    cnt = anc.chest_exp or anc.chest_cnt or 0
    changed = (anc.chest_cnt == nil)
  end

  local mandatory_audit = use_pred and (anc.chest_cnt == nil or anc.chest_exp == nil or anc.chest_need_audit == true)
  local periodic_due = use_pred and (anc.chest_audit_t == nil or now >= anc.chest_audit_t)
  local do_audit = mandatory_audit or periodic_due
  local check_all_in = changed or anc.wake_in or has_unwatched_in(b, anc, now)
  local check_all_out = changed or anc.wake_out or (cnt > 0 and not anc.out_blocked) or false
  anc.wake_in, anc.wake_out = nil, nil

  local smap = st_map()
  local any_acted, any_swing, hs_land, min_ret = false, false, nil, nil
  local out_acted, out_idles, has_active_out = false, nil, false

  local in_n = #anc.in_u
  if in_n > 0 then
    local in_list = (in_n == 1) and anc.in_u or list_copy(anc.in_u)
    local in_single = (in_n == 1) and in_list[1] or nil
    for in_idx = 1, in_n do
      local u = in_single or in_list[in_idx]
      local a = b.actors[u]
      local swinging = a and (a.hs ~= nil or (a.swing_t and now < a.swing_t) or a.hp ~= nil)
      local returning = a and O.anchor_swing_sleep and a.ret_t and now < a.ret_t
      if a and O.anchor_swing_sleep and ((a.hs and not a.hs[5] and not a.hs[7] and now < a.hs[1])
          or (a.swing_t and now < a.swing_t) or returning) then
        if a.hs and a.hs[1] and now < a.hs[1] then
          hs_land = hs_land and math.min(hs_land, a.hs[1]) or a.hs[1]
          any_swing = true
        elseif a.swing_t and now < a.swing_t then
          hs_land = hs_land and math.min(hs_land, a.swing_t) or a.swing_t
          any_swing = true
        elseif returning then
          min_ret = min_ret and math.min(min_ret, a.ret_t) or a.ret_t
        end
      elseif check_all_in or (a and ((a[5] and a[5] > 0) or a.hs ~= nil)) then
        local cu, acted, swing, _, ac = check_actor(b, anc, u, p, now)
        units = units + cu
        any_acted = any_acted or acted
        any_swing = any_swing or swing
        if ac then
          local lt = (ac.hs and ac.hs[1]) or ac.swing_t
          if lt and lt > now then
            hs_land = hs_land and math.min(hs_land, lt) or lt
          end
          if ac.ret_t and ac.ret_t > now then
            min_ret = min_ret and math.min(min_ret, ac.ret_t) or ac.ret_t
          end
          if not acted and not swing and ac[5] == 0 then
            local ok_is, ist = pcall(H.get_status, ac[1])
            units = units + 1
            ac[21] = (ok_is and smap[ist] == "wait_dest") and 2 or 1
          end
        end
      end
    end
  end

  if use_pred and anc.chest_exp ~= nil and anc.chest_exp > 0 and cnt == 0 then
    check_all_out = true
  end

  local out_n = #anc.out_u
  if out_n > 0 then
    local out_list = (out_n == 1) and anc.out_u or list_copy(anc.out_u)
    local out_single = (out_n == 1) and out_list[1] or nil
    for out_idx = 1, out_n do
      local u = out_single or out_list[out_idx]
      local a = b.actors[u]
      local swinging = a and ((a.hs ~= nil and not a.hs[5] and not a.hs[7] and now < a.hs[1])
          or (a.swing_t and now < a.swing_t))
      local returning = a and O.anchor_swing_sleep and a.ret_t and now < a.ret_t
      if a and O.anchor_swing_sleep and (swinging or returning) then
        if swinging then
          local lt = (a.hs and a.hs[1]) or a.swing_t
          hs_land = hs_land and math.min(hs_land, lt) or lt
          any_swing = true
        else
          min_ret = min_ret and math.min(min_ret, a.ret_t) or a.ret_t
        end
      elseif check_all_out or (a and ((a[5] and a[5] > 0) or a.hs ~= nil)) then
        local cu, acted, swing, _, ac = check_actor(b, anc, u, p, now)
        units = units + cu
        any_acted = any_acted or acted
        out_acted = out_acted or acted
        if ac then
          local lt = (ac.hs and ac.hs[1]) or ac.swing_t
          if lt and lt > now then
            hs_land = hs_land and math.min(hs_land, lt) or lt
          end
          if ac.ret_t and ac.ret_t > now then
            min_ret = min_ret and math.min(min_ret, ac.ret_t) or ac.ret_t
          end
          local active_swing = swing and (
            ac.hp ~= nil
            or (ac.hs ~= nil and not ac.hs[5] and not ac.hs[7] and now < ac.hs[1])
            or (ac.swing_t ~= nil and now < ac.swing_t)
            or (not acted and ac[5] and ac[5] > 0 and (ac[6] or 0) < 2)
          )
          any_swing = any_swing or active_swing
          if not acted and not active_swing then
            if not out_idles then out_idles = {} end
            out_idles[#out_idles + 1] = ac
          end
        end
      end
    end
  end

  if #anc.in_u == 0 and #anc.out_u == 0 then
    drop_anchor(b, anc.ou)
    return units
  end

  local audit_woke_out = false
  if use_pred then
    local pre_cnt = anc.chest_cnt
    local run_audit = do_audit or anc.chest_need_audit
    if c034 and run_audit and not mandatory_audit and not anc.chest_need_audit then
      if b.chest_audit_tick ~= now then
        b.chest_audit_tick = now
        b.chest_audit_n = 0
      end
      if (b.chest_audit_n or 0) >= CHEST_AUDIT_TICK_CAP then
        run_audit = false
        anc.chest_audit_t = now + 1 + (anc.ou % 8)
      else
        b.chest_audit_n = (b.chest_audit_n or 0) + 1
      end
    end
    if run_audit then
      BS.counts.anchor_chest_audits = (BS.counts.anchor_chest_audits or 0) + 1
      local ok_a, acnt, au = CHEST.audit(b, anc, m, now)
      units = units + au
      if not ok_a then
        drop_anchor(b, anc.ou)
        return units
      end
      cnt = acnt
      if cnt > 0 and (pre_cnt or 0) == 0 and not check_all_out and out_n > 0 then
        audit_woke_out = true
      end
      if c034 and anc.chest_swap then
        anc.chest_closed = false
        anc.has_ext_access = true
        anc.ext_probe_t = now + CHEST_PROBE_TICKS + (anc.ou % 60)
        anc.chest_swap = nil
        anc.chest_exp = nil
        anc.chest_items = nil
        anc.chest_items_uncertain = nil
        anc.chest_audit_t = nil
        anc.chest_need_audit = nil
      end
    else
      BS.counts.anchor_chest_skipped = (BS.counts.anchor_chest_skipped or 0) + 1
      cnt = math.max(0, anc.chest_exp or 0)
    end
    changed = (pre_cnt == nil) or (cnt ~= pre_cnt)
    anc.chest_cnt = cnt
    anc.st = cnt > 0 and "working" or "starved"
    if not run_audit and not changed then
      PLAN.rise_conf(b, anc, 50)
    end
  end

  if cnt > 0 and not out_acted and not any_swing and out_idles and #out_idles == out_n then
    local all_wait_dest = true
    for i = 1, #out_idles do
      local ok_os, ost = pcall(H.get_status, out_idles[i][1])
      units = units + 1
      if not (ok_os and smap[ost] == "wait_dest") then
        all_wait_dest = false
        break
      end
    end
    anc.out_blocked = all_wait_dest or nil
  elseif out_acted or any_swing or cnt == 0 then
    anc.out_blocked = nil
  end
  if cnt > 0 and not anc.out_blocked and #anc.out_u > 0 then
    has_active_out = true
  end

  local per = math.max(1, period or 6)
  local ext_mode = legacy_model and (anc.has_ext_access or anc.chest_swap)
  local cap = ext_mode and CHEST_EXT_AUDIT_TICKS or PLAN.safety_cap(b, anc)
  if audit_woke_out then
    anc.bo = nil
    anc.wake_out = true
    due_at(b, anc, now + 1)
    return units
  end
  if any_swing then
    anc.bo = nil
    local nxt = (O.anchor_swing_sleep and hs_land and hs_land > now) and hs_land or (now + per)
    if hs_land and hs_land > now and hs_land < nxt then
      nxt = hs_land
    end
    due_at(b, anc, nxt)
    return units
  end
  if any_acted or has_active_out then
    anc.bo = nil
    local nxt = now + per
    if O.anchor_swing_sleep and min_ret and min_ret > now and (not has_active_out or min_ret > nxt) then
      -- Wake when returning inserter lands back at pickup if no idle inserter is waiting.
      local has_idle = false
      for _, u in ipairs(anc.out_u) do
        local a = b.actors[u]
        if a and not (a.ret_t and now < a.ret_t) and not a.hs then
          has_idle = true
          break
        end
      end
      if not has_idle then
        nxt = min_ret
      end
    end
    due_at(b, anc, nxt)
    return units
  end

  if anc.out_blocked and has_unwatched_out(b, anc) then
    cap = math.min(cap, UNWATCHED_OUT_CAP)
  end
  anc.bo = math.min(cap, (anc.bo or FULL_BACKOFF0) * 2)
  if (ext_mode or (c034 and use_pred)) and anc.chest_audit_t and anc.chest_audit_t > now and now + anc.bo > anc.chest_audit_t then
    anc.bo = math.max(1, anc.chest_audit_t - now)
  end
  BS.counts.anchor_sleeps = (BS.counts.anchor_sleeps or 0) + 1
  BS.counts.anchor_sleep_chest = (BS.counts.anchor_sleep_chest or 0) + 1
  if anc.bo >= cap then
    anc.safety_t = now + anc.bo
  end
  due_at(b, anc, now + anc.bo)
  return units
end

local function check_anchor_mach(b, anc, p, now, period)
  local m = anc.m
  local ok_s, raw_st
  if anc.can_st == nil then
    ok_s, raw_st = pcall(H.get_status, m)
    anc.can_st = ok_s and true or false
  elseif anc.can_st then
    ok_s, raw_st = true, H.get_status(m)
  else
    drop_anchor(b, anc.ou)
    return 1
  end
  if not ok_s then
    drop_anchor(b, anc.ou)
    return 1
  end
  local ok_p, pf = false, nil
  local ok_c, cp = false, nil
  if not anc.is_lab then
    if anc.can_pf == nil then
      ok_p, pf = pcall(H.get_products, m)
      anc.can_pf = ok_p and true or false
    elseif anc.can_pf then
      ok_p, pf = true, H.get_products(m)
    end
    if anc.can_cp == nil then
      ok_c, cp = pcall(craft_progress, m)
      anc.can_cp = ok_c and true or false
    elseif anc.can_cp then
      ok_c, cp = true, craft_progress(m)
    end
  end
  BS.counts.anchor_checks = (BS.counts.anchor_checks or 0) + 1
  if not anc.is_lab and write.bytes.on then
    write.count_cause("anc_craft_verif_sum")
  end
  local units = anc.is_lab and 1 or 3
  local smap = st_map()
  local st = smap[raw_st] or "other"
  local prev_st = anc.st
  local transition = (prev_st == nil) or (prev_st ~= st)
  local wrapped = (not anc.is_lab) and ((anc.pf ~= nil and ok_p and pf > anc.pf) or (anc.cp ~= nil and ok_c and cp < anc.cp - 0.5))

  if anc.pred_tick then
    if wrapped and abs(now - anc.pred_tick) <= 1 then
      PLAN.rise_conf(b, anc, 150)
      anc.miss_n = 0
      anc.pred_tick = nil
    elseif anc.is_lab and (st == "working" or st == "low_power") and now >= anc.pred_tick then
      PLAN.rise_conf(b, anc, 150)
      anc.miss_n = 0
      anc.pred_tick = nil
    elseif now >= anc.pred_tick and not wrapped then
      PLAN.drop_conf(anc)
      anc.miss_n = (anc.miss_n or 0) + 1
      anc.r_energy = nil
      if transition or anc.miss_n >= 2 then
        anc.spd = nil
        anc.pb = nil
      end
      anc.pred_tick = nil
    end
  end
  local was_craft_cov = anc.craft_covered == true
  local audit_due = was_craft_cov and anc.craft_audit_t ~= nil and now >= anc.craft_audit_t
  local safety_hit = anc.safety_t and now >= anc.safety_t
  local stalled_cov = false
  if was_craft_cov then
    anc.craft_audit_t = nil
    if st == "working" and anc.lt and now > anc.lt and ok_c and ok_p then
      local dp_chk = (cp - (anc.cp or cp)) + (pf - (anc.pf or pf))
      local recent_craft = anc.last_craft and anc.last_craft.tick and anc.last_craft.tick > anc.lt
      if dp_chk <= 0 and not recent_craft and (safety_hit or audit_due) then
        stalled_cov = true
      end
    end
  end
  if safety_hit then
    anc.safety_t = nil
    if (anc.conf or 0) >= CONF_HIGH and not was_craft_cov then
      anc.safety_step = math.min(#SAFETY_BACKOFF - 1, (anc.safety_step or 0) + 1)
    end
  elseif audit_due and not stalled_cov and st == "working" and (anc.conf or 0) >= CONF_HIGH then
    anc.safety_step = math.min(#SAFETY_BACKOFF - 1, (anc.safety_step or 0) + 1)
  end
  if stalled_cov then
    PLAN.drop_conf(anc)
    anc.r_energy = nil
    anc.craft_covered = nil
  elseif was_craft_cov and safety_hit then
    anc.craft_covered = nil
  end

  local need_rec = (anc.r_energy == nil) or transition or anc.uncertain or (anc.conf or 0) == 0
      or (wrapped and (anc.mtype == "furnace" or (anc.conf or 0) < CONF_HIGH))
  units = units + PLAN.refresh_meta(anc, m, need_rec)

  if (st == "working" or st == "low_power") and anc.lt and now > anc.lt and ok_c and ok_p then
    local dt = now - anc.lt
    local dp = (cp - (anc.cp or cp)) + (pf - (anc.pf or pf))
    if dp > 0 and dt > 0 then
      anc.rate = dp / dt
    elseif dp <= 0 then
      anc.rate = nil
    end
  elseif st ~= "working" and st ~= "low_power" then
    anc.rate = nil
  end
  anc.st = st
  anc.pf = ok_p and pf or anc.pf
  anc.cp = ok_c and cp or anc.cp
  anc.lt = now

  local oc_now = nil
  if #anc.out_u > 0 and not anc.is_lab then
    if wrapped or st == "full_output" then
      local ok_o, oc = pcall(out_count, m)
      units = units + 1
      oc_now = ok_o and oc or 1
      anc.out_has = (oc_now > 0) or (st == "full_output")
      if not O.anchor_prod_v2 or wrapped or transition or anc.wake_out or safety_hit then
        clear_out_blk(b, anc, nil)
      end
    elseif transition or anc.wake_out or anc.craft_wake_out then
      local ok_o, oc = pcall(out_count, m)
      units = units + 1
      if ok_o then
        oc_now = oc
        anc.out_has = oc > 0
      end
    end
  else
    anc.out_has = false
  end

  if wrapped and #anc.out_u > 0 and b.actors then
    for _, u in ipairs(anc.out_u) do
      local a = b.actors[u]
      if a then
        a.out_retry_n = nil
      end
    end
  end
  if wrapped and #anc.in_u > 0 then
    for _, u in ipairs(anc.in_u) do
      local a = b.actors[u]
      if a then
        a[21] = nil
      end
    end
  end
  anc.wrap_watch = nil
  local check_all_in = wrapped or transition or anc.wake_in
  local check_all_out = wrapped or transition or anc.wake_out or anc.craft_wake_out or (anc.out_has and not anc.out_blocked) or false
  anc.wake_in, anc.wake_out, anc.craft_wake_out = nil, nil, nil

  local any_acted, any_swing = false, false
  local hs_land, min_ret = nil, nil
  local per = math.max(1, period or 6)

  local in_n = #anc.in_u
  if in_n > 0 then
    local in_list = (in_n == 1) and anc.in_u or list_copy(anc.in_u)
    local in_single = (in_n == 1) and in_list[1] or nil
    for in_idx = 1, in_n do
      local u = in_single or in_list[in_idx]
      local a = b.actors[u]
      local swinging = a and ((a.hs ~= nil and not a.hs[5] and not a.hs[7] and now < a.hs[1])
          or (a.swing_t and now < a.swing_t))
      local returning = a and O.anchor_swing_sleep and a.ret_t and now < a.ret_t + 1
      if a and O.anchor_swing_sleep and (swinging or returning) then
        if swinging then
          local lt = (a.hs and a.hs[1]) or a.swing_t
          hs_land = hs_land and math.min(hs_land, lt) or lt
          any_swing = true
          if H.schedule_actor and not (b.act_due and b.act_due[u]) then
            H.schedule_actor(b, u, lt, nil, "anchor")
          end
        else
          min_ret = min_ret and math.min(min_ret, a.ret_t) or a.ret_t
          if H.schedule_actor and not (b.act_due and b.act_due[u]) then
            H.schedule_actor(b, u, math.max(now + 1, a.ret_t + 1), nil, "anchor")
          end
        end
      elseif check_all_in or (a and ((a[5] and a[5] > 0) or a.hs ~= nil)) then
        local cu, acted, swing, _, ac = check_actor(b, anc, u, p, now)
        units = units + cu
        any_acted = any_acted or acted
        any_swing = any_swing or swing
        if ac then
          local lt = (ac.hs and ac.hs[1]) or ac.swing_t
          if lt and lt > now then
            hs_land = hs_land and math.min(hs_land, lt) or lt
          end
          if ac.ret_t and ac.ret_t > now then
            min_ret = min_ret and math.min(min_ret, ac.ret_t) or ac.ret_t
          end
          units = units + ACT.schedule_next(b, anc, u, now, per, wrapped)
        end
      end
    end
  end

  local skip_out = false
  local sc_cli = storage.f3d and storage.f3d.client
  if wrapped and #anc.out_u == 1 and oc_now == 0 and st == "working"
      and not anc.has_cb and not anc.uncertain and not PNET.brownout(b, anc)
      and not (sc_cli and sc_cli.hp == true)
      and (not H.hand or not H.hand.on()) then
    local pu = anc.out_u[1]
    local pa = b.actors[pu]
    if pa and pa[3] and pa[5] == 0 and not pa.hs and not pa.hp
        and not (H.put_told and H.put_told(pa))
        and (not pa.ret_t or now >= pa.ret_t + 1) then
      local sc = (H.hand and H.hand.stack_cap) and H.hand.stack_cap(pa[1]) or 99
      local lf = (H.hand and H.hand.leg_full) and H.hand.leg_full(pa) or 0
      if sc <= 1 and lf > 1 then
        pa.out_pending = now
        pa.wrap_wait = nil
        pa[6] = 0
        if H.schedule_actor then
          H.schedule_actor(b, pu, now + lf, nil, "anchor")
        end
        skip_out = true
      end
    end
  end

  if not skip_out then
    local out_n = #anc.out_u
    if out_n > 0 then
      local out_list = (out_n == 1) and anc.out_u or list_copy(anc.out_u)
      local out_single = (out_n == 1) and out_list[1] or nil
      for out_idx = 1, out_n do
        local u = out_single or out_list[out_idx]
        local a = b.actors[u]
        local swinging = a and ((a.hs ~= nil and not a.hs[5] and not a.hs[7] and now < a.hs[1])
            or (a.swing_t and now < a.swing_t))
        local returning = a and O.anchor_swing_sleep and a.ret_t and now < a.ret_t + 1
        if a and O.anchor_swing_sleep and (swinging or returning) then
          if swinging then
            local lt = (a.hs and a.hs[1]) or a.swing_t
            hs_land = hs_land and math.min(hs_land, lt) or lt
            any_swing = true
            if H.schedule_actor and not (b.act_due and b.act_due[u]) then
              H.schedule_actor(b, u, lt, nil, "anchor")
            end
          else
            min_ret = min_ret and math.min(min_ret, a.ret_t) or a.ret_t
            if H.schedule_actor and not (b.act_due and b.act_due[u]) then
              H.schedule_actor(b, u, math.max(now + 1, a.ret_t + 1), nil, "anchor")
            end
          end
        elseif O.anchor_prod_v2 and not check_all_out and (anc.out_blocked or a.out_blk)
            and a and a.hs and a.hs[5] and b.act_due and b.act_due[u] and b.act_due[u].t > now
            and b.act_due[u].belt_u == a[3] then
          -- Blocked output actor is already sleeping in ACTQ on its drop belt.
        elseif check_all_out or (a and ((a[5] and a[5] > 0) or a.hs ~= nil)) then
          local cu, acted, swing, _, ac = check_actor(b, anc, u, p, now)
          units = units + cu
          any_acted = any_acted or acted
          any_swing = any_swing or swing
          if ac then
            local lt = (ac.hs and ac.hs[1]) or ac.swing_t
            if lt and lt > now then
              hs_land = hs_land and math.min(hs_land, lt) or lt
            end
            if ac.ret_t and ac.ret_t > now then
              min_ret = min_ret and math.min(min_ret, ac.ret_t) or ac.ret_t
            end
            units = units + ACT.schedule_next(b, anc, u, now, per, wrapped)
          end
        end
      end
    end
  end

  if #anc.in_u == 0 and #anc.out_u == 0 then
    drop_anchor(b, anc.ou)
    return units
  end

  local craft_cov_now = (not (was_craft_cov and safety_hit)) and PLAN.is_craft_covered(b, anc)
  if craft_cov_now then
    anc.craft_covered = true
    anc.bo = nil
    anc.pred_tick = nil
    local safety_iv = PLAN.craft_safety_iv(b, anc)
    local wait = safety_iv
    if anc.is_burner then
      local ok_b, bn = pcall(get_burner, m)
      units = units + 1
      if ok_b and bn then
        local ok_r, rem_f = pcall(get_burner_rem, bn)
        local ok_fc, fcnt = pcall(get_burner_cnt, bn)
        units = units + 2
        if ok_r and rem_f and rem_f > 0 and (not ok_fc or fcnt == 0) and anc.ep and anc.ep > 0 then
          local dt_fuel = math.max(1, ceil(rem_f / anc.ep))
          if dt_fuel < wait then
            wait = dt_fuel
          end
        end
      end
    end
    anc.safety_t = now + safety_iv
    anc.craft_audit_t = now + safety_iv
    BS.counts.anchor_craft_poll_skipped = (BS.counts.anchor_craft_poll_skipped or 0) + 1
    BS.counts.anchor_sleeps = (BS.counts.anchor_sleeps or 0) + 1
    BS.counts.anchor_sleep_craft = (BS.counts.anchor_sleep_craft or 0) + 1
    due_at(b, anc, now + wait)
    return units
  end

  anc.craft_covered = nil
  anc.craft_audit_t = nil
  if was_craft_cov and not safety_hit and st ~= "working" then
    anc.safety_t = nil
  end

  local dt_wake, pu = PLAN.plan_machine(b, anc, m, st, cp, now, hs_land)
  units = units + pu
  if dt_wake == "indefinite" and not any_swing and not any_acted then
    anc.bo = nil
    anc.due, anc.asleep = nil, true  -- (asleep: in no queue on purpose, look_lost)
    anc.pred_tick = nil
    BS.counts.anchor_sleeps = (BS.counts.anchor_sleeps or 0) + 1
    BS.counts.anchor_sleep_lab_idle = (BS.counts.anchor_sleep_lab_idle or 0) + 1
    return units
  end

  local cap = PLAN.safety_cap(b, anc)
  if st == "working" or st == "low_power" then
    anc.bo = nil
    if type(dt_wake) == "number" and dt_wake > 0 then
      if dt_wake > per or ((anc.r_energy ~= nil or (anc.rate and anc.rate > 0)) and dt_wake >= 1) then
        local wait = math.min(dt_wake, cap)
        anc.pred_tick = (wait == dt_wake) and (now + dt_wake) or nil
        if wait == cap and cap >= SAFETY_TICKS then
          anc.safety_t = now + wait
        end
        BS.counts.anchor_sleeps = (BS.counts.anchor_sleeps or 0) + 1
        BS.counts.anchor_sleep_craft = (BS.counts.anchor_sleep_craft or 0) + 1
        due_at(b, anc, now + wait)
        return units
      end
    end
    due_at(b, anc, now + per)
    return units
  end

  if st == "full_output" or anc.out_blocked then
    if has_unwatched_out(b, anc) then
      cap = math.min(cap, UNWATCHED_OUT_CAP)
    end
    anc.bo = math.min(cap, (anc.bo or FULL_BACKOFF0) * 2)
    if anc.bo >= cap then anc.safety_t = now + anc.bo end
    BS.counts.anchor_sleeps = (BS.counts.anchor_sleeps or 0) + 1
    BS.counts.anchor_sleep_full = (BS.counts.anchor_sleep_full or 0) + 1
    due_at(b, anc, now + anc.bo)
    return units
  end

  if st == "starved" then
    anc.bo = math.min(cap, (anc.bo or FULL_BACKOFF0) * 2)
    if anc.bo >= cap then anc.safety_t = now + anc.bo end
    BS.counts.anchor_sleeps = (BS.counts.anchor_sleeps or 0) + 1
    BS.counts.anchor_sleep_starved = (BS.counts.anchor_sleep_starved or 0) + 1
    due_at(b, anc, now + anc.bo)
    return units
  end

  local bmax = math.min(BACKOFF_MAX, cap)
  anc.bo = math.min(bmax, (anc.bo or BACKOFF0) * 2)
  BS.counts.anchor_sleeps = (BS.counts.anchor_sleeps or 0) + 1
  BS.counts.anchor_sleep_stopped = (BS.counts.anchor_sleep_stopped or 0) + 1
  due_at(b, anc, now + anc.bo)
  return units
end

local function check_anchor(b, anc, p, now, period)
  local m = anc.m
  if not (m and m.valid) then
    drop_anchor(b, anc.ou)
    return 1
  end
  local chk0, rd0 = BS.counts.checked or 0, BS.counts.read or 0
  if anc.is_chest then
    BS.counts.anchor_chest_checks = (BS.counts.anchor_chest_checks or 0) + 1
    local tc
    if profile.active then
      tc = profile.accum_start("bs.anchor.chest")
    end
    local u = check_chest_anchor(b, anc, p, now, period)
    if profile.active and tc then
      profile.accum_stop("bs.anchor.chest", tc)
    end
    BS.counts.anchor_chest_lane_checks = (BS.counts.anchor_chest_lane_checks or 0) + ((BS.counts.checked or 0) - chk0)
    BS.counts.anchor_chest_lane_reads = (BS.counts.anchor_chest_lane_reads or 0) + ((BS.counts.read or 0) - rd0)
    return u
  end
  BS.counts.anchor_mach_checks = (BS.counts.anchor_mach_checks or 0) + 1
  local tm
  if profile.active then
    tm = profile.accum_start("bs.anchor.mach")
  end
  local u = check_anchor_mach(b, anc, p, now, period)
  if profile.active and tm then
    profile.accum_stop("bs.anchor.mach", tm)
  end
  BS.counts.anchor_mach_lane_checks = (BS.counts.anchor_mach_lane_checks or 0) + ((BS.counts.checked or 0) - chk0)
  BS.counts.anchor_mach_lane_reads = (BS.counts.anchor_mach_lane_reads or 0) + ((BS.counts.read or 0) - rd0)
  return u
end

-- An anchor's check that is due (since tick t). One that fails is tried again later, everything it knew read anew; it
-- stays in its queue whatever happens.
local function look_at(b, anc, t, p, now, period)
  anc.due = nil
  anc.ran = now
  local q_age = math.max(0, now - t)
  BS.counts.anchor_q_age_sum = (BS.counts.anchor_q_age_sum or 0) + q_age
  if q_age > (BS.counts.anchor_q_age_max or 0) then
    BS.counts.anchor_q_age_max = q_age
  end
  if q_age > 0 then
    BS.counts.anchor_q_lagged = (BS.counts.anchor_q_lagged or 0) + 1
  end
  local ok, r = requeue.run(b, "anchor", anc.ou, check_anchor, b, anc, p, now, period)
  if ok then
    return r
  end
  M.on_touched(b, anc.ou)
  due_at(b, anc, now + r)
  requeue.say()
  return 1
end

-- (requeue.look) An anchor due but in no queue (not asleep, and past due though not carried over, `car`) looked at as one
-- just touched, next tick; the belts polled for it likewise.
local function look_lost(b, ou, now)
  local anc = b.anchors[ou]
  if not anc then
    return false
  end
  local found = false
  local due = anc.due
  if (due == nil and not anc.asleep) or (due and due <= now and anc.car ~= now) then
    M.on_touched(b, ou)
    found = true
  end
  local bdue = b.anchor_bdue
  if bdue then
    for _, bu in ipairs(anc.belts) do
      local e = bdue[bu]
      if e and e.t <= now then
        bdue[bu] = nil
        BQ.watch(b, bu, e.ou, now)
        found = true
      end
    end
  end
  return found
end

function M.tick(b, p, period)
  if not O.mach_anchor then
    M.clear(b)
    return 0
  end
  local now = game.tick
  ensure_state(b)
  local tpnet
  if profile.active then
    tpnet = profile.accum_start("bs.anchor.mach")
  end
  local units = PNET.tick(b, now) + PNET.renew(b, now)
  if profile.active and tpnet then
    profile.accum_stop("bs.anchor.mach", tpnet)
  end

  -- Research invalidation: wake labs and productivity-affected anchors when f3d_research_n bumps.
  local rn = storage.f3d_research_n or 0
  if b.anchor_rn ~= rn then
    if b.anchor_rn ~= nil and b.anchors and b.anchor_list then
      for _, ou in ipairs(b.anchor_list) do
        local anc = b.anchors[ou]
        if anc and (anc.is_lab or (anc.pb and anc.pb > 0) or anc.mtype == "assembling-machine" or anc.mtype == "furnace" or anc.is_silo) then
          anc.conf = 0
          anc.safety_step = 0
          anc.r_energy = nil
          anc.spd = nil
          anc.pb = nil
          anc.bo = nil
          anc.pred_tick = nil
          anc.craft_covered = nil
          anc.craft_audit_t = nil
          due_at(b, anc, now + 1)
        end
      end
      if BS and BS.counts then
        BS.counts.anchor_research_wakes = (BS.counts.anchor_research_wakes or 0) + 1
      end
    end
    b.anchor_rn = rn
  end

  if not b.anchor_scan_done then
    local list = b.alist
    local i = b.anchor_bi or 1
    local stop = math.min(#list, i + 255)
    for j = i, stop do
      local u = list[j]
      local a = b.actors[u]
      if a and not a[4] and (a[15] == 1 or a[15] == 2) and not b.anchor_actor[u] then
        M.register(b, u, a)
        units = units + 1
      end
    end
    if stop >= #list then
      b.anchor_bi = nil
      b.anchor_scan_done = true
    else
      b.anchor_bi = stop + 1
    end
  end

  local track_stale = anc034() or prof034_on()
  local cap = options.anchor_cap(O.anchor_cap)
  local done = 0
  local new_carry = {}
  local fx, fy, fr = view_box()
  local away = 0
  local carry = b.anchor_qc
  for x = 1, #carry, 2 do
    local ou, t = carry[x], carry[x + 1]
    local anc = b.anchors[ou]
    if anc and anc.due == t and anc.ran ~= now then
      if (fx or anc.away) and anc.m and anc.m.valid and put_off(b, anc, fx, fy, fr, now) then
        away = away + 1
      elseif done >= cap then
        new_carry[#new_carry + 1] = ou
        new_carry[#new_carry + 1] = t
        anc.car = now
      else
        done = done + 1
        units = units + look_at(b, anc, t, p, now, period)
      end
    elseif track_stale then
      note_c1("q_anchor_stale", 1)
    end
  end
  local q = b.anchor_q
  for t = b.anchor_qt or now, now do
    local bucket = q[t]
    if bucket then
      q[t] = nil
      for x = 1, #bucket do
        local ou = bucket[x]
        local anc = b.anchors[ou]
        if anc and anc.due == t and anc.ran ~= now then
          if (fx or anc.away) and anc.m and anc.m.valid and put_off(b, anc, fx, fy, fr, now) then
            away = away + 1
          elseif done >= cap then
            new_carry[#new_carry + 1] = ou
            new_carry[#new_carry + 1] = t
            anc.car = now
          else
            done = done + 1
            units = units + look_at(b, anc, t, p, now, period)
          end
        elseif track_stale then
          note_c1("q_anchor_stale", 1)
        end
      end
    end
  end
  b.anchor_qt = now + 1
  b.anchor_qc = new_carry
  if away > 0 then
    BS.counts.anchor_away_looks = (BS.counts.anchor_away_looks or 0) + away
  end
  local cdepth = floor(#new_carry / 2)
  if cdepth > (BS.counts.anchor_carry_depth or 0) then
    BS.counts.anchor_carry_depth = cdepth
  end
  units = units + BQ.drain(b, p, now, period)
  requeue.look(b, "anchor_li", b.anchor_list, look_lost, now)
  BS.counts.anchor_units = (BS.counts.anchor_units or 0) + units
  return units
end

function M.on_craft_event(b, unit, payload)
  if not (O.mach_anchor == true and craft034() and b and unit and b.anchors) then
    return
  end
  local anc = b.anchors[unit]
  if not anc or anc.away or anc.is_chest or anc.is_lab or not (anc.m and anc.m.valid) then
    return
  end
  local now = (game and game.tick) or (payload and payload.tick) or 0
  if payload then
    local quals = nil
    if type(payload.qualities) == "table" then
      quals = {}
      for qk, qv in pairs(payload.qualities) do
        quals[qk] = qv
      end
    end
    anc.last_craft = {
      tick = payload.tick or now,
      bonus = payload.bonus,
      bonus_count = payload.bonus_count,
      quality = payload.quality,
      qualities = quals,
      multi_count = payload.multi_count,
    }
  end
  if #anc.out_u == 0 then
    return
  end
  if b.actors then
    for _, u in ipairs(anc.out_u) do
      local a = b.actors[u]
      if a then
        a.out_retry_n = nil
      end
    end
  end
  local covered_ready = anc.craft_covered == true
    and anc.st == "working"
    and not anc.out_blocked
    and anc.st ~= "full_output"
    and not anc.uncertain
    and (anc.conf or 0) >= CONF_HIGH
    and PLAN.is_craft_subscribed(anc.r_name)
  if covered_ready then
    local safety_iv = PLAN.craft_safety_iv(b, anc)
    local need_verify = (not anc.due) or (anc.due <= now + 1) or (anc.safety_t ~= nil and now >= anc.safety_t)
    anc.out_has = true
    local max_t = now + SAFETY_BACKOFF[#SAFETY_BACKOFF]
    local next_st = math.min(max_t, now + safety_iv)
    if not anc.safety_t or anc.safety_t < next_st then
      anc.safety_t = next_st
    end
    if H and H.schedule_actor then
      for _, u in ipairs(anc.out_u) do
        local a = b.actors and b.actors[u]
        if a and not a.out_blk then
          local swinging = a.hs ~= nil or a.hp ~= nil or (a.swing_t ~= nil and now < a.swing_t)
          local returning = a.ret_t ~= nil and now < a.ret_t
          if not swinging and not returning then
            local due = b.act_due and b.act_due[u]
            if not (due and due.t == now + 1 and due.belt_u == nil and due.kind == "craft_ev") then
              H.schedule_actor(b, u, now + 1, nil, "craft_ev")
              if BS and BS.counts then
                BS.counts.anchor_craft_direct_ins_wakes = (BS.counts.anchor_craft_direct_ins_wakes or 0) + 1
              end
            end
          elseif returning and not swinging then
            local ret_done = math.max(now + 1, a.ret_t + 1)
            local due = b.act_due and b.act_due[u]
            if not (due and due.t <= ret_done) then
              H.schedule_actor(b, u, ret_done, nil, "anchor")
            end
          end
        end
      end
    end
    if need_verify then
      anc.craft_wake_out = true
      if BS and BS.counts then
        BS.counts.anchor_craft_wakes = (BS.counts.anchor_craft_wakes or 0) + 1
      end
      if not anc.due or anc.due > now + 1 then
        due_at(b, anc, now + 1)
      end
    end
    return
  end
  if anc.out_blocked or anc.st == "full_output" then
    if anc.craft_covered then
      anc.craft_covered = nil
      anc.craft_audit_t = nil
      anc.craft_wake_out = true
      if BS and BS.counts then
        BS.counts.anchor_craft_wakes = (BS.counts.anchor_craft_wakes or 0) + 1
      end
      if not anc.due or anc.due > now + 1 then
        due_at(b, anc, now + 1)
      end
    end
    return
  end
  anc.craft_covered = nil
  anc.craft_audit_t = nil
  anc.craft_wake_out = true
  if BS and BS.counts then
    BS.counts.anchor_craft_wakes = (BS.counts.anchor_craft_wakes or 0) + 1
  end
  if not anc.due or anc.due > now + 1 then
    due_at(b, anc, now + 1)
  end
end

-- (circuit_ev_034) A research finishing or starting changes every lab's state whatever the technology's
-- effects are (a "none" effect skips on_change_wake): labs asleep indefinitely (`due == nil`) would never wake.
-- Legacy woke every anchor through on_world_mutated_client(b, nil, "research"); this wakes the labs only.
function M.wake_labs(b)
  if not (O.mach_anchor == true and b and b.anchors and b.anchor_list) then
    return
  end
  local now = game and game.tick or 0
  for _, ou in ipairs(b.anchor_list) do
    local anc = b.anchors[ou]
    if anc and anc.is_lab then
      anc.pred_tick = nil
      anc.bo = nil
      if not anc.due or anc.due > now + 1 then
        due_at(b, anc, now + 1)
      end
    end
  end
end

function M.on_change_wake(b, unit, reason)
  if not (O.mach_anchor == true and circ034() and b) then
    return
  end
  local now = game and game.tick or 0
  if unit == nil then
    if reason == "none" then
      return
    end
    if reason == "mining_prod" or reason == "belt_stack" then
      b.anchor_rn = storage and storage.f3d_research_n or 0
      return
    end
    if b.anchors and b.anchor_list then
      local is_stack = (reason == "inserter_stack" or reason == "all")
      local is_mach = (reason == "research" or reason == "all" or reason == "craft_speed" or reason == nil)
      for _, ou in ipairs(b.anchor_list) do
        local anc = b.anchors[ou]
        if anc then
          if is_stack then
            if H.hand and H.hand.invalidate_actor then
              for _, au in ipairs(anc.in_u) do H.hand.invalidate_actor(b, au) end
              for _, au in ipairs(anc.out_u) do H.hand.invalidate_actor(b, au) end
            end
            anc.wake_in = true
            anc.wake_out = true
            clear_out_blk(b, anc, nil)
            due_at(b, anc, now + 1)
          end
          if reason ~= "inserter_stack" and (anc.is_lab or (not anc.is_chest and is_mach)) then
            anc.conf = 0
            anc.safety_step = 0
            anc.r_energy = nil
            anc.spd = nil
            anc.pb = nil
            anc.bo = nil
            anc.pred_tick = nil
            anc.craft_covered = nil
            anc.craft_audit_t = nil
            due_at(b, anc, now + 1)
          end
        end
      end
      if BS and BS.counts then
        BS.counts.anchor_research_wakes = (BS.counts.anchor_research_wakes or 0) + 1
      end
    end
    if reason == "research" or reason == "all" or reason == "craft_speed" or reason == "inserter_stack" or reason == nil then
      b.anchor_rn = storage and storage.f3d_research_n or 0
    end
    return
  end

  local anc = b.anchors and b.anchors[unit]
  if anc then
    anc.bo = nil
    clear_out_blk(b, anc, nil)
    anc.conf = 0
    anc.safety_step = 0
    anc.r_energy = nil
    anc.spd = nil
    anc.pb = nil
    anc.rate = nil
    anc.pred_tick = nil
    anc.has_cb = nil
    anc.cb_kind = nil
    anc.cb_sig_t = nil
    anc.craft_covered = nil
    anc.craft_audit_t = nil
    anc.wake_in = true
    anc.wake_out = true
    if reason == "teleport" or reason == "blueprint" or reason == "geometry" then
      anc.can_st, anc.can_pf, anc.can_cp = nil, nil, nil
      anc.net_id, anc.pnet_epoch = nil, nil
      if anc.m and anc.m.valid then
        local nid, ep = PNET.register(b, anc.m)
        anc.net_id, anc.pnet_epoch = nid, ep
        if anc.is_chest and (reason == "teleport" or reason == "geometry") then
          CHEST.grid_register(b, anc, true)
        end
      end
      if H.hand and H.hand.invalidate_actor then
        for _, au in ipairs(anc.in_u) do H.hand.invalidate_actor(b, au) end
        for _, au in ipairs(anc.out_u) do H.hand.invalidate_actor(b, au) end
      end
    end
    if anc.is_chest then
      CHEST.clear(anc)
      anc.chest_need_audit = true
    end
    due_at(b, anc, now + 1)
    if BS and BS.counts then
      BS.counts.anchor_wakes = (BS.counts.anchor_wakes or 0) + 1
    end
  end

  local actor_ou = b.anchor_actor and b.anchor_actor[unit]
  if actor_ou then
    local a = b.actors and b.actors[unit]
    if a then
      a.out_pending, a.wrap_wait, a.bq_wait = nil, nil, nil
      a.swing_t, a.ret_t = nil, nil
    end
    if H.hand and H.hand.invalidate_actor then
      H.hand.invalidate_actor(b, unit)
    end
    if H.schedule_actor then
      H.schedule_actor(b, unit, now + 1, nil, "anchor")
    end
    local aanc = b.anchors and b.anchors[actor_ou]
    if aanc then
      aanc.bo = nil
      aanc.wake_in = true
      aanc.wake_out = true
      if aanc.is_chest then
        aanc.ext_probe_t = nil
        aanc.chest_closed = nil
        aanc.chest_need_audit = true
      end
      due_at(b, aanc, now + 1)
      if BS and BS.counts then
        BS.counts.anchor_wakes = (BS.counts.anchor_wakes or 0) + 1
      end
    end
  end

  if b.anchor_belt and b.anchor_belt[unit] then
    M.wake_belt(b, unit, nil, WAKE_ALL, reason or "change")
  end
end

function M.on_removed(b, ou)
  if b and ou then
    drop_anchor(b, ou)
  end
end

function M.step_actor(b, u, p, period)
  return ACT.step(b, u, p, period)
end

function M.report(b)
  local na, ni = 0, 0
  local by = { working = 0, full_output = 0, starved = 0, stopped = 0 }
  if b and b.anchors and b.anchor_list then
    for _, ou in ipairs(b.anchor_list) do
      local anc = b.anchors[ou]
      if anc then
        na = na + 1
        ni = ni + #anc.in_u + #anc.out_u
        local cat = anc.st == "low_power" and "working" or anc.st
        if by[cat] ~= nil then
          by[cat] = by[cat] + 1
        else
          by.stopped = by.stopped + 1
        end
      end
    end
  end
  local c = BS.counts
  return string.format(
    "[Zenith] bs anchor %d: mach_anchor=%s chest_model=%s prod_v2=%s anchors=%d actors=%d (working=%d full=%d starved=%d stopped=%d) "
      .. "checks=%d sleeps=%d (craft=%d full=%d starved=%d stopped=%d) wakes=%d polls_skipped=%d craft_skip=%d craft_ins=%d chest_skip=%d chest_audit=%d units=%d",
    game.tick, tostring(O.mach_anchor == true), tostring(O.anchor_chest_model == true), tostring(O.anchor_prod_v2 == true),
    na, ni, by.working, by.full_output, by.starved, by.stopped,
    c.anchor_checks or 0, c.anchor_sleeps or 0, c.anchor_sleep_craft or 0, c.anchor_sleep_full or 0,
    c.anchor_sleep_starved or 0, c.anchor_sleep_stopped or 0, c.anchor_wakes or 0,
    c.anchor_polls_skipped or 0, c.anchor_craft_poll_skipped or 0, c.anchor_craft_direct_ins_wakes or 0,
    c.anchor_chest_skipped or 0, c.anchor_chest_audits or 0, c.anchor_units or 0) .. requeue.report()
end

function M.init(h, bs)
  H, BS = h, bs
  requeue.init(bs)
end

return M
