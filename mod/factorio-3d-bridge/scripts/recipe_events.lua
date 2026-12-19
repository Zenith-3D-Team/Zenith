-- Recipe craft completion event subscription (`on_crafted_event`, Factorio 2.1).
--
-- Subscribed ONLY when startup setting `f3d-craft-events` is true AND
-- `f3d-craft-events-allowlist` is non-empty (`""` -> 0 subscriptions; `"*"` -> all recipes
-- with `on_crafted_event`; otherwise trimmed comma-separated recipe names).
-- Factorio raises `on_crafted_event` on dynamic per-recipe event IDs outside `defines.events`,
-- so `control.lua`'s `defines.events` wrapper does not wrap them; this module fans out
-- explicitly via `session.each_client(barrier.call, "recipe_crafted", ...)`.
--
-- Modes (strictly independent under `O.opt_034_master ~= false`):
--   Disabled:   neither `craft_events_034` nor `craft_events_count_only` is true (or master off).
--   Count-Only: `craft_events_count_only == true` (works even when `craft_events_034 == false`).
--   Active:     `craft_events_034 == true` and `craft_events_count_only ~= true`.
--
-- Coalescing queue lives per-client on `storage.f3d.bs.craft_evq` and is drained in sorted
-- `(client_port, tick, unit)` order so every multiplayer peer stays deterministic across
-- save/load and mid-game joins.

local session = require("scripts.session")
local barrier = require("scripts.barrier")
local profile = require("scripts.profile")
local belt_sim = require("scripts.belt_sim")
local options = require("scripts.belt_sim_options")

local O = options.O

local M = {}

local DEFAULT_QUALITY_LEVELS = {
  normal = 0,
  uncommon = 1,
  rare = 2,
  epic = 3,
  legendary = 5,
}

local RO_MT = {
  __newindex = function()
    error("recipe_events.subscribed_recipes() table is read-only", 2)
  end,
}

local registered = false
local registered_ids = {}
local allow_mode = "none" -- "none" | "all" | "list"
local allowed_recipes = nil
local subscribed_map = {}
local subscribed_count = 0
local custom_dispatch = nil
local synced_storage = false
local last_opt_bs = nil
local cb_tracked = false
local sort_ticks = {}
local sort_units = {}
local quality_rank_cache = {}

local stats = {
  events_registered = 0,
  recipes_enabled = 0,
  cb_craft_total = 0,
  cb_craft_tracked = 0,
  cb_craft_offview = 0,
  enqueued = 0,
  coalesced = 0,
  flushed = 0,
}

local function get_field(tbl, key)
  return tbl[key]
end

local function read_startup_value(name)
  local st = settings and settings.startup
  if not st then
    return nil
  end
  local ok_s, s = pcall(get_field, st, name)
  if not ok_s or s == nil then
    return nil
  end
  local ok_v, val = pcall(get_field, s, "value")
  if not ok_v then
    return nil
  end
  return val
end

local function startup_enabled()
  return read_startup_value("f3d-craft-events") == true
end

local function parse_allowlist()
  local raw = read_startup_value("f3d-craft-events-allowlist")
  if type(raw) ~= "string" then
    return "none", nil
  end
  local spec = raw:match("^%s*(.-)%s*$")
  if spec == "" then
    return "none", nil
  end
  if spec == "*" then
    return "all", nil
  end
  local allowed = {}
  local any = false
  for token in spec:gmatch("[^,]+") do
    local name = token:match("^%s*(.-)%s*$")
    if name ~= "" then
      allowed[name] = true
      any = true
    end
  end
  if not any then
    return "none", nil
  end
  return "list", allowed
end

local function sync_options()
  if storage == nil then
    if O.craft_events_034 == nil or O.craft_events_count_only == nil or O.opt_034_master == nil then
      options.read_options()
    end
    return
  end
  local cur_bs = storage.f3d_bs
  if not synced_storage
      or last_opt_bs ~= cur_bs
      or O.craft_events_034 == nil
      or O.craft_events_count_only == nil
      or O.opt_034_master == nil then
    synced_storage = true
    last_opt_bs = cur_bs
    options.read_options()
  end
end

local function active_enabled()
  return O.opt_034_master ~= false
    and O.craft_events_034 == true
    and O.craft_events_count_only ~= true
end

local function callback_enabled()
  return O.opt_034_master ~= false
    and (O.craft_events_034 == true or O.craft_events_count_only == true)
end

local function prof034_on()
  local fn = profile.prof034_on
  return fn ~= nil and fn() == true
end

local function bump_count(key)
  stats[key] = stats[key] + 1
  local counts = belt_sim and belt_sim.counts
  if counts then
    counts[key] = (counts[key] or 0) + 1
  end
end

local function read_crafted_event(proto)
  local ok, ev_id = pcall(get_field, proto, "on_crafted_event")
  if ok then
    return ev_id
  end
  -- Fallback for mocks exposing LuaRecipe in `prototypes.recipe` with `.prototype.on_crafted_event`.
  local ok_p, sub = pcall(get_field, proto, "prototype")
  if ok_p and sub ~= nil then
    local ok_sub, sub_ev = pcall(get_field, sub, "on_crafted_event")
    if ok_sub then
      return sub_ev
    end
  end
  return nil
end

local function read_recipe_name(event)
  local ok_r, rec = pcall(get_field, event, "recipe")
  if not ok_r or rec == nil then
    return nil
  end
  if type(rec) == "string" then
    return rec ~= "" and rec or nil
  end
  local ok_n, name = pcall(get_field, rec, "name")
  if ok_n and type(name) == "string" and name ~= "" then
    return name
  end
  return nil
end

local function read_quality_name(q)
  if q == nil then
    return nil
  end
  if type(q) == "string" then
    return q ~= "" and q or nil
  end
  local ok, name = pcall(get_field, q, "name")
  if ok and type(name) == "string" and name ~= "" then
    return name
  end
  return nil
end

local function read_quality(event)
  local ok_p, pq = pcall(get_field, event, "product_quality")
  local name = ok_p and read_quality_name(pq) or nil
  if name then
    return name
  end
  local ok_r, rq = pcall(get_field, event, "recipe_quality")
  name = ok_r and read_quality_name(rq) or nil
  if name then
    return name
  end
  return "normal"
end

local function quality_rank(name)
  if type(name) ~= "string" or name == "" or name == "normal" then
    return 0
  end
  local cached = quality_rank_cache[name]
  if cached ~= nil then
    return cached
  end
  local rank = DEFAULT_QUALITY_LEVELS[name]
  if prototypes ~= nil then
    local ok_p, qprotos = pcall(get_field, prototypes, "quality")
    if ok_p and qprotos ~= nil then
      local ok_q, qp = pcall(get_field, qprotos, name)
      if ok_q and qp ~= nil then
        local ok_l, lvl = pcall(get_field, qp, "level")
        if ok_l and type(lvl) == "number" then
          rank = lvl
        end
      end
    end
  end
  if rank == nil then
    rank = 1
  end
  quality_rank_cache[name] = rank
  return rank
end

local function merge_quality(existing, incoming)
  if not incoming then
    return existing
  end
  if not existing or existing == incoming then
    return incoming
  end
  if existing == "normal" then
    return incoming
  end
  if incoming == "normal" then
    return existing
  end
  local er = quality_rank(existing)
  local ir = quality_rank(incoming)
  if ir > er then
    return incoming
  elseif er > ir then
    return existing
  end
  return incoming > existing and incoming or existing
end

local function on_client_craft(unit, tick, bonus, quality)
  local s = storage and storage.f3d
  local b = s and s.bs
  if not (b and b.anchors and b.anchors[unit]) then
    return
  end
  cb_tracked = true
  if not active_enabled() then
    return
  end
  local evq = b.craft_evq
  if not evq then
    evq = {}
    b.craft_evq = evq
  end
  local by_unit = evq[tick]
  if not by_unit then
    by_unit = {}
    evq[tick] = by_unit
  end
  local entry = by_unit[unit]
  if entry then
    entry.multi_count = entry.multi_count + 1
    if bonus then
      entry.bonus = true
      entry.bonus_count = (entry.bonus_count or 0) + 1
    end
    entry.quality = merge_quality(entry.quality, quality)
    local qs = entry.qualities
    if not qs then
      qs = {}
      entry.qualities = qs
    end
    qs[quality] = (qs[quality] or 0) + 1
    stats.coalesced = stats.coalesced + 1
  else
    by_unit[unit] = {
      tick = tick,
      bonus = bonus,
      bonus_count = bonus and 1 or 0,
      quality = quality,
      qualities = { [quality] = 1 },
      multi_count = 1,
    }
    stats.enqueued = stats.enqueued + 1
  end
end

local function any_anchor_tracks(unit)
  local st0 = storage and storage.f3d
  local b0 = st0 and st0.bs
  if b0 and b0.anchors and b0.anchors[unit] then
    return true
  end
  local extra = storage and storage.f3d_extra
  if extra and next(extra) ~= nil then
    for _, st in pairs(extra) do
      local bx = st and st.bs
      if bx and bx.anchors and bx.anchors[unit] then
        return true
      end
    end
  end
  return false
end

local function on_crafted_body(event)
  if type(event) ~= "table" then
    if allow_mode == "list" then
      return
    end
    bump_count("cb_craft_total")
    bump_count("cb_craft_offview")
    return
  end
  if allow_mode == "list" then
    local rname = read_recipe_name(event)
    if not (rname and allowed_recipes and allowed_recipes[rname]) then
      return
    end
  end
  bump_count("cb_craft_total")
  local ok_e, ent = pcall(get_field, event, "entity")
  if not ok_e then
    ent = nil
  end
  local unit = ent and ent.valid and ent.unit_number or nil
  if not unit or not any_anchor_tracks(unit) then
    bump_count("cb_craft_offview")
    return
  end
  if O.craft_events_count_only == true then
    bump_count("cb_craft_tracked")
    return
  end
  local ok_t, raw_tick = pcall(get_field, event, "tick")
  local tick = (ok_t and type(raw_tick) == "number" and raw_tick) or (game and game.tick) or 0
  local ok_b, raw_bonus = pcall(get_field, event, "bonus")
  local bonus = ok_b and raw_bonus == true
  local quality = read_quality(event)
  cb_tracked = false
  session.each_client(barrier.call, "recipe_crafted", on_client_craft, unit, tick, bonus, quality)
  if cb_tracked then
    bump_count("cb_craft_tracked")
  else
    bump_count("cb_craft_offview")
  end
end

local function on_crafted_cb(event)
  if not registered then
    return
  end
  sync_options()
  if not callback_enabled() then
    return
  end
  if prof034_on() and profile.run_callback then
    return profile.run_callback("craft", on_crafted_body, event)
  end
  return on_crafted_body(event)
end

local function resolve_dispatch()
  if custom_dispatch then
    return custom_dispatch
  end
  local anc = belt_sim and belt_sim.anchor
  return anc and anc.on_craft_event or nil
end

local function flush_current_client()
  local s = storage and storage.f3d
  local b = s and s.bs
  local evq = b and b.craft_evq
  if not evq then
    return 0
  end
  b.craft_evq = nil
  if not active_enabled() then
    return 0
  end
  local fn = resolve_dispatch()
  if type(fn) ~= "function" then
    return 0
  end
  local tn = 0
  for t in pairs(evq) do
    tn = tn + 1
    sort_ticks[tn] = t
  end
  for i = tn + 1, #sort_ticks do
    sort_ticks[i] = nil
  end
  if tn > 1 then
    table.sort(sort_ticks)
  end
  local dispatched = 0
  for ti = 1, tn do
    local by_unit = evq[sort_ticks[ti]]
    local un = 0
    for u in pairs(by_unit) do
      un = un + 1
      sort_units[un] = u
    end
    for i = un + 1, #sort_units do
      sort_units[i] = nil
    end
    if un > 1 then
      table.sort(sort_units)
    end
    for ui = 1, un do
      local u = sort_units[ui]
      if b.anchors and b.anchors[u] then
        fn(b, u, by_unit[u])
        dispatched = dispatched + 1
      end
    end
  end
  stats.flushed = stats.flushed + dispatched
  return dispatched
end

local function clear_client_evq(s)
  if s and s.bs and s.bs.craft_evq ~= nil then
    s.bs.craft_evq = nil
  end
end

local function clear_all_evq()
  local st0 = session.first_state and session.first_state() or (storage and storage.f3d)
  if storage and st0 and storage.f3d ~= st0 then
    clear_client_evq(storage.f3d)
    return
  end
  clear_client_evq(st0)
  local extras = storage and storage.f3d_extra
  if extras then
    for _, st in pairs(extras) do
      if st ~= st0 then
        clear_client_evq(st)
      end
    end
  end
end

local function unregister_previous()
  for i = 1, #registered_ids do
    pcall(script.on_event, registered_ids[i], nil)
  end
  registered_ids = {}
  allow_mode = "none"
  allowed_recipes = nil
  subscribed_map = {}
  subscribed_count = 0
  stats.events_registered = 0
  stats.recipes_enabled = 0
  registered = false
end

local function collect_recipe_names(recipes, mode, allowed)
  local names = {}
  if mode == "all" then
    for name in pairs(recipes) do
      names[#names + 1] = name
    end
  elseif allowed then
    for name in pairs(allowed) do
      local ok, proto = pcall(get_field, recipes, name)
      if ok and proto ~= nil then
        names[#names + 1] = name
      end
    end
  end
  table.sort(names)
  return names
end

local function collect_craft_events(recipes, names)
  local seen_ids = {}
  local ids = {}
  local recipes_by_id = {}
  for i = 1, #names do
    local name = names[i]
    local ok, proto = pcall(get_field, recipes, name)
    if ok and proto ~= nil then
      local ev_id = read_crafted_event(proto)
      if ev_id ~= nil and ev_id ~= false then
        if not seen_ids[ev_id] then
          seen_ids[ev_id] = true
          ids[#ids + 1] = ev_id
          recipes_by_id[ev_id] = { name }
        else
          local list = recipes_by_id[ev_id]
          list[#list + 1] = name
        end
      end
    end
  end
  return ids, recipes_by_id
end

local function bind_craft_events(ids, recipes_by_id)
  local reg_count = 0
  local enabled_recipes = 0
  for i = 1, #ids do
    local ev_id = ids[i]
    local ok_reg = pcall(script.on_event, ev_id, on_crafted_cb)
    if ok_reg then
      reg_count = reg_count + 1
      registered_ids[reg_count] = ev_id
      local list = recipes_by_id[ev_id]
      for j = 1, #list do
        local rname = list[j]
        if not subscribed_map[rname] then
          subscribed_map[rname] = true
          enabled_recipes = enabled_recipes + 1
        end
      end
    end
  end
  return reg_count, enabled_recipes
end

-- Registers unique `on_crafted_event` handlers in deterministic sorted recipe order,
-- filtered strictly by `f3d-craft-events` and `f3d-craft-events-allowlist`.
-- Optional `dispatch_fn(b, unit, payload)` overrides `belt_sim.anchor.on_craft_event`.
function M.register(dispatch_fn)
  unregister_previous()
  quality_rank_cache = {}
  custom_dispatch = type(dispatch_fn) == "function" and dispatch_fn or nil
  if not startup_enabled() then
    return 0
  end
  local mode, allowed = parse_allowlist()
  if mode == "none" or prototypes == nil then
    return 0
  end
  local ok_r, recipes = pcall(get_field, prototypes, "recipe")
  if not (ok_r and recipes) then
    return 0
  end

  local names = collect_recipe_names(recipes, mode, allowed)
  local ids, recipes_by_id = collect_craft_events(recipes, names)
  local reg_count, enabled_recipes = bind_craft_events(ids, recipes_by_id)

  local counts = belt_sim and belt_sim.counts
  if counts then
    counts.cb_craft_total = counts.cb_craft_total or 0
    counts.cb_craft_tracked = counts.cb_craft_tracked or 0
    counts.cb_craft_offview = counts.cb_craft_offview or 0
  end

  allow_mode = mode
  allowed_recipes = allowed
  subscribed_count = enabled_recipes
  stats.events_registered = reg_count
  stats.recipes_enabled = enabled_recipes
  registered = reg_count > 0
  return reg_count
end

-- Flushes coalesced per-(client_port, unit, tick) craft events in deterministic order.
function M.flush_tick()
  if not registered then
    return 0
  end
  sync_options()
  if not active_enabled() then
    clear_all_evq()
    return 0
  end
  local st0 = session.first_state and session.first_state() or (storage and storage.f3d)
  if storage and st0 and storage.f3d ~= st0 then
    local b = storage.f3d and storage.f3d.bs
    if not (b and b.craft_evq) then
      return 0
    end
    return barrier.call("recipe_events", flush_current_client) or 0
  end
  local total = 0
  if st0 and st0.bs and st0.bs.craft_evq then
    if storage and storage.f3d == st0 then
      total = total + (barrier.call("recipe_events", flush_current_client) or 0)
    else
      total = total + (session.serve(st0, barrier.call, "recipe_events", flush_current_client) or 0)
    end
  end
  local extras = storage and storage.f3d_extra
  if extras and next(extras) ~= nil then
    local ports = nil
    for port, st in pairs(extras) do
      if st and st ~= st0 and st.bs and st.bs.craft_evq then
        if not ports then
          ports = {}
        end
        ports[#ports + 1] = port
      end
    end
    if ports then
      if #ports > 1 then
        table.sort(ports)
      end
      for i = 1, #ports do
        local st = extras[ports[i]]
        if st then
          total = total + (session.serve(st, barrier.call, "recipe_events", flush_current_client) or 0)
        end
      end
    end
  end
  return total
end

M.on_tick = M.flush_tick

function M.enabled()
  return registered
end

-- Returns true iff `recipe_name` is subscribed and active dispatch (not disabled or count-only) is enabled.
function M.is_recipe_subscribed(recipe_name)
  if not registered or type(recipe_name) ~= "string" then
    return false
  end
  sync_options()
  if not active_enabled() then
    return false
  end
  return subscribed_map[recipe_name] == true
end

-- Returns (read_only_map, count) of recipes subscribed by the current M.register() pass.
function M.subscribed_recipes()
  local copy = {}
  for name, v in pairs(subscribed_map) do
    if v then
      copy[name] = true
    end
  end
  setmetatable(copy, RO_MT)
  return copy, subscribed_count
end

local function count_pending_in(s)
  local evq = s and s.bs and s.bs.craft_evq
  if not evq then
    return 0
  end
  local n = 0
  for _, by_unit in pairs(evq) do
    for _ in pairs(by_unit) do
      n = n + 1
    end
  end
  return n
end

function M.reset()
  synced_storage = false
  last_opt_bs = nil
  quality_rank_cache = {}
  stats.cb_craft_total = 0
  stats.cb_craft_tracked = 0
  stats.cb_craft_offview = 0
  stats.enqueued = 0
  stats.coalesced = 0
  stats.flushed = 0
  clear_all_evq()
end

function M.stats()
  local pending = 0
  local st0 = session.first_state and session.first_state() or (storage and storage.f3d)
  if st0 then
    pending = pending + count_pending_in(st0)
  end
  local extras = storage and storage.f3d_extra
  if extras then
    for _, st in pairs(extras) do
      if st and st ~= st0 then
        pending = pending + count_pending_in(st)
      end
    end
  end
  return {
    enabled = registered,
    events_registered = stats.events_registered,
    recipes_enabled = stats.recipes_enabled,
    cb_craft_total = stats.cb_craft_total,
    cb_craft_tracked = stats.cb_craft_tracked,
    cb_craft_offview = stats.cb_craft_offview,
    enqueued = stats.enqueued,
    coalesced = stats.coalesced,
    flushed = stats.flushed,
    pending = pending,
  }
end

return M
