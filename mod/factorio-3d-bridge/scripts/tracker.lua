-- Turns game events into add / remove / update deltas for chunks the client is watching.

local registry = require("scripts.registry")
local transport = require("scripts.transport")
local world = require("scripts.world")
local rate = require("scripts.rate")
local alt_mode = require("scripts.alt_mode")
local belt_switch = require("scripts.belt_switch")
local perf = require("scripts.perf")
local budget = require("scripts.budget")
local profile = require("scripts.profile")
local corpses = require("scripts.corpses")
local world_chunk = require("scripts.world_chunk")
local change_detect = require("scripts.change_detect")
local nests = require("scripts.nests")
local tree_looks = require("scripts.tree_looks")
local blasts = require("scripts.blasts")
local remains = require("scripts.remains")
local circuits = require("scripts.circuits")
local loaded = require("scripts.loaded")
local bs_options = require("scripts.belt_sim_options")

local M = {}

local function cev034()
  local f = perf.F
  return f ~= nil and f.opt_034_master == true and f.circuit_ev_034 == true
end

local function hand034()
  local o = bs_options.O
  return o.opt_034_master ~= false and o.hand_geom_034 == true
end

local function obs034()
  local f = perf.F
  return f ~= nil and f.opt_034_master == true and f.obs_cache_034 == true
end

local function notify_hand_geom(si, unit)
  if obs034() then
    loaded.tell("obs_cache", "invalidate_geometry", si, unit)
  end
  if hand034() then
    loaded.tell("inserters", "invalidate_geometry", si, unit)  -- (which tells belt_sim_hand.lua)
  end
end

local function get_wire_connectors_false(e) return e.get_wire_connectors(false) end
local function read_conn_count(c) return c.connection_count end
local function read_wire_type(c) return c.wire_type end
local function read_connections(c) return c.connections end
local function read_conn_target_unit(conn) return conn.target.owner.unit_number end
local function read_conn_target(conn)
  local target = conn.target
  return target.owner.unit_number, target.wire_connector_id
end

-- Avoids allocating connector.connections tables for unwired connectors while falling back to
-- world.wire_signature if any connector property is missing or raises an error.
local function fast_wire_signature(entity)
  local wire_keys, second = world_chunk.wire_defines()
  local two -- does the entity have second connectors: its type, read once it has a wire
  local ok_c, conns = pcall(get_wire_connectors_false, entity)
  if not ok_c or type(conns) ~= "table" then
    return world.wire_signature(entity)
  end
  local out = nil
  for id, connector in pairs(conns) do
    local ok_n, cnt = pcall(read_conn_count, connector)
    if not ok_n or type(cnt) ~= "number" then
      return world.wire_signature(entity)
    end
    if cnt > 0 then
      local ok_w, wt = pcall(read_wire_type, connector)
      local key = ok_w and wire_keys[wt] or nil
      if key then
        local ok_list, list = pcall(read_connections, connector)
        if not ok_list or type(list) ~= "table" then
          return world.wire_signature(entity)
        end
        if two == nil then
          two = world_chunk.TWO_CONNECTORS[entity.type] or false
        end
        for _, connection in pairs(list) do
          local ok_u, unit, far = pcall(two and read_conn_target or read_conn_target_unit, connection)
          if not ok_u then
            return world.wire_signature(entity)
          end
          if unit then
            if two then
              unit = unit * 4 + (second[far] and 2 or 0) + (second[id] and 1 or 0)
            end
            out = out or {}
            local bucket = out[key]
            if not bucket then
              bucket = {}
              out[key] = bucket
            end
            bucket[#bucket + 1] = unit
          end
        end
      end
    end
  end
  if not out then
    return ""
  end
  if out.w then table.sort(out.w) end
  if out.r then table.sort(out.r) end
  if out.g then table.sort(out.g) end
  return "w" .. (out.w and table.concat(out.w, ",") or "")
    .. ";r" .. (out.r and table.concat(out.r, ",") or "")
    .. ";g" .. (out.g and table.concat(out.g, ",") or "")
end

local function entity_wire_sig(entity)
  if cev034() then
    return fast_wire_signature(entity)
  end
  return world.wire_signature(entity)
end

local WIRE_INTERVAL = 30

-- Belt shapes depend on their neighbours, so a change to one belt can bend the ones next to it.
local BELT_TYPES = registry.BELT_SET

-- (Not another team's out of sight, world.hidden.)
local function watched(entity)
  return entity and entity.valid and registry.is_static(entity.type) and world.is_subscribed(entity.surface, entity.position)
    and not world.hidden(entity)
end

-- The wires the client was just sent with an entity's record, as the wire look's last look
-- (s.wire_sigs): without it the strips' first look at a new pole (up to 4 s later) was taken as the
-- start, so a wire a script, a blueprint or another player's hand changed in between was never sent
-- (live_check's two poles, disconnected and wired again by script, passed only when their strip came
-- round in time). Wired types from the prototypes alone (registry), the same on every peer.
local wired_set
local function note_wires(entity)
  local s = storage.f3d
  local unit = entity.unit_number
  if not (s.wire_sigs and unit) then
    return
  end
  if not wired_set then
    wired_set = {}
    for _, t in pairs(registry.wired_types()) do
      wired_set[t] = true
    end
  end
  if wired_set[entity.type] then
    s.wire_sigs[unit] = entity_wire_sig(entity)
  end
end

-- refresh_dedupe (perf.lua): while on_tick's step runs (M.tick), the belts and pipes beside what was built or
-- removed are collected here and each read and sent once at the step's end, with its final shape, instead of
-- once per neighbour that changed (a belt blueprint landing sent as many `upd` as `add`: each belt placed
-- re-read the belts beside it, most of them placed the same tick). One still queued as `add` (events_enqueue)
-- is skipped: its first record is read when its turn comes. Module-local, set and cleared within one
-- on_tick (no state crosses ticks); outside the step (an event's direct send) they are nil and the
-- neighbour is sent at once, as before.
local refresh_set, refresh_list
local pending_add  -- (defined with the event queue below)
-- send_once (perf.lua, with refresh_dedupe): the unit numbers whose record went out during this step. Nothing
-- changes the world inside the bridge's on_tick step, so a record read in it is current: a belt whose `add` the
-- drain sent this tick needs no `upd` when a belt beside it is drained later the same tick (a row of 40 belts:
-- 40 `add` and 39 `upd` -> 40 `add`). Nil outside the step or with the switch off.
local sent_set
-- (send_once) The queue item being drained was queued at this tick (nil outside the drain); a neighbour whose
-- `add` the drain sent at a later tick than that (storage.f3d.evq.sa_u[unit] = tick, kept SENT_KEEP ticks in
-- sa[tick] buckets) was read with that neighbour in the world already: no `upd` for it either.
local drain_item_tick
local SENT_KEEP = 120

local function sent_after(u, tick)
  local q = storage.f3d and storage.f3d.evq
  local st = q and q.sa_u and q.sa_u[u]
  return st ~= nil and st > tick
end

local function send_entity(t, e)
  local p = e.position
  transport.send_reliable_priority({ t = t, e = world.record(e) }, math.floor(p.x / 32), math.floor(p.y / 32))
  if sent_set then
    local u = e.unit_number
    if u then
      sent_set[u] = true
    end
  end
end

local function refresh_send(e)
  if refresh_set then
    if pending_add(e) then
      return
    end
    local u = e.unit_number
    if u then
      if not refresh_set[u] and not (sent_set and sent_set[u])
          and not (sent_set and drain_item_tick and sent_after(u, drain_item_tick)) then
        refresh_set[u] = true
        refresh_list[#refresh_list + 1] = e
      end
      return
    end
  end
  send_entity("upd", e)
end

local function flush_refresh()
  local list, sent = refresh_list, sent_set
  refresh_set, refresh_list, sent_set = nil, nil, nil
  if not list then
    return
  end
  for _, e in ipairs(list) do
    if watched(e) and not pending_add(e) and not (sent and e.unit_number and sent[e.unit_number]) then
      send_entity("upd", e)
    end
  end
end

local function refresh_neighbour_belts(entity)
  local p = entity.position
  local belts = entity.surface.find_entities_filtered({
    area = { { p.x - 1.5, p.y - 1.5 }, { p.x + 1.5, p.y + 1.5 } },
    type = "transport-belt",
  })
  for _, belt in pairs(belts) do
    if belt ~= entity and watched(belt) then
      refresh_send(belt)
    end
  end
end

-- A pump's record says when it is joined to rails on supports (world_chunk.lua `er`), so those beside such a rail just
-- built are told again. (Once the rail is gone no wagon stands there: nothing to tell.)
local function refresh_pumps_near(entity)
  local p = entity.position
  for _, pump in pairs(entity.surface.find_entities_filtered({
    area = { { p.x - 5, p.y - 5 }, { p.x + 5, p.y + 5 } }, type = "pump",
  })) do
    world.bump(pump.surface.index, pump.position, pump) -- (its chunk may be another than the rail's, and out of the client's square)
    if watched(pump) then
      refresh_send(pump)
    end
  end
end

-- Pipes next to an entity with fluid boxes connect to it (or stop connecting when it goes), so
-- their records change. Removals are looked at next tick, once the entity is gone.
local function refresh_pipes_near(surface, box)
  local types = registry.pipe_types()
  if #types == 0 then
    return
  end
  local pipes = surface.find_entities_filtered({
    area = { { box.left_top.x - 1, box.left_top.y - 1 }, { box.right_bottom.x + 1, box.right_bottom.y + 1 } },
    type = types,
  })
  for _, pipe in pairs(pipes) do
    if watched(pipe) then
      refresh_send(pipe)
    end
  end
end

-- Only with a client: tracker.tick, which empties `pipe_refresh`, runs only then, and the list is
-- saved with the game (on a server nobody plays through, it grew with every pipe removed).
local function fluid_neighbours_changed(entity, later)
  if not (storage.f3d.client and entity and entity.valid and registry.is_fluid(entity.type)) then
    return
  end
  -- Only pipes the client watches are sent (watched: a client, its surface), and tick() only runs
  -- with a client: without this every fluid entity removed on a server with no client connected
  -- was queued in storage until the next handshake, and every one built anywhere searched its box.
  local s = storage.f3d
  if not (s.client and entity.surface.index == s.surface_index) then
    return
  end
  local b = entity.bounding_box
  if later then
    s.pipe_refresh[#s.pipe_refresh + 1] = {
      surface = entity.surface.index,
      box = { left_top = { x = b.left_top.x, y = b.left_top.y }, right_bottom = { x = b.right_bottom.x, y = b.right_bottom.y } },
    }
  else
    refresh_pipes_near(entity.surface, b)
  end
end

-- A circuit network's recipe raises no event: alt_mode's watch of wired machines sees it (it can't require this module).
alt_mode.on_watched_change = function(e)
  if e.type == "assembling-machine" or e.type == "rocket-silo" then
    fluid_neighbours_changed(e, false)
  end
end

-- Functions called with each entity built, changed or removed (map.lua forgets its charts there).
M.listeners = {}
-- Functions called with an entity whose settings were set again (pasted, its window closed, Zenith's own screen):
-- belt_sim.lua wakes the belts after a splitter (quiet_pc).
M.configure_listeners = {}
-- Functions called with an entity about to be removed (M.removed, still valid; an event): belt_sim_splitq.lua
-- forgets a splitter's last-set tick.
M.remove_listeners = {}
-- Called when rolling stock is recoloured (trains.lua M.mark_dirty, Q20; avoids circular require).
M.on_stock_recoloured = nil
-- Called with a client's state and the unit of a machine that lives on where the client is sent its `del`: a mod moved
-- it (machine_state.lua, which reaches this module by way of obs_cache.lua).
M.on_moved_away = nil

local function run_configure_listeners(entity)
  for _, f in ipairs(M.configure_listeners) do
    f(entity)
  end
end

function M.configured(entity, geom_reason)
  if entity and entity.valid then
    -- A recipe set in the game's window or pasted there can give or take a machine's pipe connections.
    fluid_neighbours_changed(entity, false)
    if geom_reason ~= false and cev034() then
      local si = entity.surface and entity.surface.index or nil
      change_detect.notify_geometry(si, entity.unit_number, geom_reason or "configured", entity)
    end
    if cev034() then
      change_detect.update_settings_sig(entity)
    end
    run_configure_listeners(entity)
    loaded.tell("belt_sim", "on_world_mutated", entity, "configured")
  end
end

local function tell(entity, force_shared)
  world.touched(entity, force_shared)
  alt_mode.on_entity_changed(entity)
  for _, f in ipairs(M.listeners) do
    f(entity)
  end
  loaded.tell("belt_sim", "on_world_mutated", entity, "entity")
end

-- events_enqueue (perf.lua, the bridge UPS plan's step 5): a game event about an entity the client watches
-- (built, marked, cancelled, flipped, rotated, recoloured) only tells the listeners and queues the entity;
-- its record (`add` / `upd`), its wires, the belts and pipes beside it and the decoratives under it are read
-- from on_tick (M.tick), nearest the focus first, EVENT_PRICE units each from the work budget (at least
-- EVENT_LEAST a tick). A thousand deconstruction marks in one tick made a 132 ms tick on the megabase.
-- The queue lives in storage.f3d.evq {pend = {key -> item}, list = {item...}, seq, sorted}: one item an
-- entity (key: unit number, or surface:name:x,y for those without one), its kind "add" or "upd" ("add" wins).
-- Order per entity is kept: an entity removed while queued has its record sent first (M.removed, still
-- valid), then its `del`, and nothing of it stays queued; one gone without M.removed (died, revived ghost)
-- is invalid by the drain and skipped. A direct call (the client's own actions) sends at once and takes
-- the entity off the queue (an `add` still queued goes out as `add`). Written only from events and
-- on_tick; the order from the focus in storage and a sequence number, so the same on every peer.
-- Off: each event does all of it at once, as before.
local EVENT_PRICE = 2
local EVENT_SHARE = 0.5
local EVENT_LEAST = 8
local EVENT_SORT_MIN = 32  -- shorter queues go oldest first, unsorted

local function event_key_at(entity, si, x, y)
  local u = entity.unit_number
  if u then
    return u
  end
  return si .. ":" .. entity.name .. ":" .. x .. "," .. y
end

local function event_key(entity)
  local u = entity.unit_number
  if u then
    return u
  end
  local p = entity.position
  return event_key_at(entity, entity.surface.index, p.x, p.y)
end

pending_add = function(entity)
  local q = storage.f3d and storage.f3d.evq
  if not q then
    return false
  end
  local it = q.pend[event_key(entity)]
  return it ~= nil and it.k == "add"
end

local function event_queue()
  local s = storage.f3d
  local q = s.evq
  if not q then
    q = { pend = {}, list = {}, seq = 0, sorted = true }
    s.evq = q
  end
  return q
end

-- Takes an entity off the queue: its kind ("add" or "upd"), or nil when it wasn't queued.
local function clear_pending_key(q, key)
  local item = q.pend[key]
  if not item then
    return nil
  end
  q.pend[key] = nil
  item.done = true  -- left in the list, dropped when the drain reaches it
  return item.k
end

local function take_pending(entity, old_si, ox, oy)
  local q = storage.f3d and storage.f3d.evq
  if not (q and entity and entity.valid) then
    return nil
  end
  local k = clear_pending_key(q, event_key(entity))
  if not entity.unit_number and old_si and ox and oy then
    local ok2 = clear_pending_key(q, event_key_at(entity, old_si, ox, oy))
    if k == nil then
      k = ok2
    elseif ok2 == "add" then
      k = "add"
    end
  end
  return k
end

local function enqueue(entity, kind)
  local q = event_queue()
  local key = event_key(entity)
  local item = q.pend[key]
  if item then
    local p = entity.position
    item.t = game.tick  -- newest change: send_once's "read after it" test needs this
    if item.x ~= p.x or item.y ~= p.y then
      item.x, item.y = p.x, p.y
      q.sorted = false
    end
    item.e = entity
    if kind == "add" then
      item.k = "add"
    end
    return
  end
  q.seq = q.seq + 1
  local p = entity.position
  item = { e = entity, k = kind, key = key, x = p.x, y = p.y, n = q.seq, t = game.tick }
  q.pend[key] = item
  q.list[#q.list + 1] = item
  q.sorted = false
end

-- Entities queued (/f3d-status, the budget's `wb`, tests).
function M.event_queue_length()
  local q = storage.f3d and storage.f3d.evq
  if not q then
    return 0
  end
  local n = 0
  for _ in pairs(q.pend) do
    n = n + 1
  end
  return n
end
budget.register_queue("events", M.event_queue_length)

local added_work, changed_work

function M.added(entity)
  if cev034() and entity and entity.valid then
    change_detect.update_settings_sig(entity)
  end
  tell(entity)
  added_work(entity, take_pending(entity))
end

added_work = function(entity)
  fluid_neighbours_changed(entity, false)
  -- Building removes the decoratives under the entity: in every chunk its box reaches (a rocket
  -- silo by a chunk's edge cleared its neighbour's too, which wasn't sent again).
  if entity and entity.valid and not world.hidden(entity) then
    world.decoratives_changed_in(entity.surface, entity.bounding_box)
    remains.built(entity)
  end
  if watched(entity) then
    send_entity("add", entity)
    note_wires(entity)
    if BELT_TYPES[entity.type] then
      refresh_neighbour_belts(entity)
    end
  end
  if entity and entity.valid and string.sub(entity.type, 1, 9) == "elevated-" then
    refresh_pumps_near(entity)
  end
end

local RECOLOURED = { locomotive = true, ["cargo-wagon"] = true, ["fluid-wagon"] = true, ["artillery-wagon"] = true,
  ["train-stop"] = true }

function M.changed(entity, force_shared)
  if cev034() and entity and entity.valid then
    change_detect.update_settings_sig(entity)
  end
  tell(entity, force_shared)
  changed_work(entity, take_pending(entity))
end

-- `pending`: what was still queued for it ("add": the client hasn't had it yet).
changed_work = function(entity, pending)
  fluid_neighbours_changed(entity, false)
  if watched(entity) then
    send_entity(pending == "add" and "add" or "upd", entity)
    note_wires(entity)
    if BELT_TYPES[entity.type] then
      refresh_neighbour_belts(entity)
    end
  end
end

-- Runs fn(...) for every client; session.lua puts its own in (it requires this module).
M.everyone = function(fn, ...)
  fn(...)
end

-- A command of this client's set an entity's settings: M.changed, for every client. `told`: Factorio's own event told the
-- others, so for this client alone, unless the operation on a combinator's display (`before`: circuits.operation until
-- then) is another one now.
function M.settings_changed(entity, before, told)
  if told and circuits.operation(entity) == before then
    M.changed(entity)
  else
    M.everyone(M.changed, entity)
  end
end

local function underground_other(entity)
  if not (entity and entity.valid and entity.type == "underground-belt") then
    return nil
  end
  local ok, other = pcall(function() return entity.underground_belt_neighbour end)
  if not ok then
    ok, other = pcall(function() return entity.neighbours end) -- 2.0's name for it
  end
  if ok and other and other.valid then
    return other
  end
  return nil
end

-- An entity turned (the client's R, a player's in the game, undo): its record, and an underground
-- belt's other end's too. LuaEntity.rotate turns a connected pair together, both swapping entrance
-- and exit and facing the other way (measured in 2.1.24), and nothing tells of the other end (J23:
-- the client drew only the one turned).
local function rotated(entity, changed)
  if obs034() and entity and entity.valid then
    loaded.tell("obs_cache", "invalidate_entity", entity)
  end
  if cev034() and entity and entity.valid then
    local si = entity.surface and entity.surface.index or nil
    change_detect.notify_geometry(si, entity.unit_number, "rotated", entity)
  end
  changed(entity)
  local other = underground_other(entity)
  if other then
    if cev034() then
      local osi = other.surface and other.surface.index or nil
      change_detect.notify_geometry(osi, other.unit_number, "rotated", other)
    end
    changed(other)
  end
end

function M.rotated(entity)
  rotated(entity, M.changed)
end

-- The events' side (events_enqueue): the listeners told now, the rest queued for M.tick. An entity the client
-- doesn't watch has nothing to queue (no record goes): the old path, which reads nothing more for it.
local function event_with(entity, kind, force_shared)
  if not (perf.on("events_enqueue") and watched(entity)) then
    if kind == "add" then
      M.added(entity)
    else
      M.changed(entity, force_shared)
    end
    return
  end
  if cev034() and entity and entity.valid then
    change_detect.update_settings_sig(entity)
  end
  tell(entity, force_shared)
  enqueue(entity, kind)
end

function M.event_added(entity)
  event_with(entity, "add")
end

function M.event_changed(entity, force_shared)
  event_with(entity, "upd", force_shared)
end

function M.event_rotated(entity)
  rotated(entity, M.event_changed)
end

-- Queued entities' work, nearest the focus first, under the budget (from on_tick, before anything else
-- reads the deltas' order: tracker is the second step).
local function drain_events(s)
  local q = s.evq
  if not q or #q.list == 0 then
    return
  end
  local list = q.list
  local n = #list
  if not q.sorted and n > EVENT_SORT_MIN then
    -- Farthest first, so the nearest is taken off the end; ties by queue order (the oldest last, taken first).
    local f = s.focus
    local fx, fy = f.x, f.y
    for i = 1, n do
      local it = list[i]
      local dx, dy = it.x - fx, it.y - fy
      it.d = dx * dx + dy * dy
    end
    table.sort(list, function(a, b)
      if a.d ~= b.d then
        return a.d > b.d
      end
      return a.n > b.n
    end)
    q.sorted = true
  end
  local tp = profile.start()
  if q.sa then
    for tick, b in pairs(q.sa) do
      if tick < game.tick - SENT_KEEP then
        for _, u in ipairs(b) do
          if q.sa_u[u] == tick then
            q.sa_u[u] = nil
          end
        end
        q.sa[tick] = nil
      end
    end
  end
  local done = 0
  local sorted = q.sorted
  -- (A sorted queue stays nearest first, taken from the end, however short it gets; an unsorted, short
  -- queue goes oldest first.)
  local i, last = sorted and n or 1, n
  while (sorted and i >= 1) or (not sorted and i <= last) do
    local it = list[i]
    if not it.done then
      if done >= EVENT_LEAST and not budget.can(EVENT_PRICE, "events", EVENT_SHARE) then
        break
      end
      it.done = true
      q.pend[it.key] = nil
      local e = it.e
      if e and e.valid then
        drain_item_tick = sent_set and it.t or nil
        if it.k == "add" then
          if sent_set and e.unit_number then
            local tick = game.tick
            q.sa, q.sa_u = q.sa or {}, q.sa_u or {}
            local b = q.sa[tick]
            if not b then
              b = {}
              q.sa[tick] = b
            end
            b[#b + 1] = e.unit_number
            q.sa_u[e.unit_number] = tick
          end
          added_work(e)
        else
          changed_work(e, nil)
        end
        drain_item_tick = nil
      end
      budget.spend(EVENT_PRICE, "events")
      done = done + 1
    end
    if sorted then
      list[i] = nil
    end
    i = sorted and i - 1 or i + 1
  end
  if sorted then
    -- Taken off the end: what is left is list[1..i].
    if next(q.pend) == nil then
      q.list, q.sorted = {}, true
    end
  else
    -- Taken from the front: keep list[i..last].
    local rest = {}
    for j = i, last do
      if not list[j].done then
        rest[#rest + 1] = list[j]
      end
    end
    q.list = rest
    if #rest == 0 then
      q.sorted = true
    end
  end
  profile.stop("tracker.events", tp)
end

-- The "del" message for an entity, built while it is still valid. Nil if the client can't see it.
function M.removal_message(entity)
  if not watched(entity) then
    return nil
  end
  local p = entity.position
  return {
    t = "del",
    u = entity.unit_number or 0,
    p = registry.entity_id(entity.name),
    x = world.fixed(p.x),
    y = world.fixed(p.y),
  }
end

-- Entities the bridge itself is about to take away where Factorio raises nothing. Returns what to call once it has: each
-- client that saw one that is gone gets its `del`. Read before, as only a valid entity says where it is and who sees it.
-- `mined`: by this client's character, for the others a player's mining (`by`).
function M.leaving(list, mined)
  local acting, msgs, units = storage.f3d, {}, {}
  for i, e in ipairs(list) do
    units[i] = e.unit_number
  end
  M.everyone(function()
    local s = storage.f3d
    for i, e in ipairs(list) do
      local msg = M.removal_message(e)
      if msg then
        msg.by = mined and s ~= acting and "p" or nil
        msgs[s] = msgs[s] or {}
        msgs[s][i] = msg
      end
    end
  end)
  return function()
    M.everyone(function()
      local s = storage.f3d
      local own, colors = msgs[s], s.turret_colors
      for i, e in ipairs(list) do
        if not e.valid then
          if colors and units[i] then
            colors[units[i]] = nil
          end
          local msg = own and own[i]
          if msg then
            transport.send_reliable_priority(msg, math.floor(msg.x / 8192), math.floor(msg.y / 8192))
          end
        end
      end
    end)
  end
end

-- (K22, /f3d-perf mined_tell) An entity the bridge itself is about to remove where Factorio raises nothing (a
-- player-less character's mining): what listens hears of it now, as M.removed's listeners do (the belt simulation
-- drops its lanes next tick). The removal message is the caller's, once it happened: should the mining fail, what
-- listened only works the place out again.
function M.removing(entity)
  if entity and entity.valid then
    tell(entity)
    remains.going(entity)
    tree_looks.gone(entity)
  end
end

-- (/f3d-perf mined_neighbours) An entity the bridge itself is about to remove where Factorio raises nothing (a
-- player-less character's mining): the pipes and belts beside it change shape once it is gone, so they are looked
-- at next tick, as M.removed has them. Should the mining fail, they are only sent again as they are.
function M.neighbours_change(entity)
  if not (entity and entity.valid) then
    return
  end
  fluid_neighbours_changed(entity, true)
  if BELT_TYPES[entity.type] and watched(entity) then
    local s = storage.f3d
    local p = entity.position
    s.belt_refresh[#s.belt_refresh + 1] = { surface = entity.surface.index, x = p.x, y = p.y }
  end
end

-- Called while the entity is still valid (before it is removed). `by` (optional): "p" a player mined it,
-- "r" a robot (its `del` says so).
function M.removed(entity, by)
  -- (events_enqueue) Still queued: its record first, while it is valid, so its `del` comes after it.
  local pending = take_pending(entity)
  if pending == "add" then
    added_work(entity)
  elseif pending then
    changed_work(entity, nil)
  end
  tell(entity)
  remains.going(entity)
  if entity.valid then
    for _, f in ipairs(M.remove_listeners) do
      f(entity)
    end
  end
  local s = storage.f3d
  if entity.valid and entity.unit_number then
    local unit = entity.unit_number
    change_detect.forget_settings_sig(unit)
    if s.wire_sigs then
      s.wire_sigs[unit] = nil
      if s.wire_at then
        s.wire_at[unit] = nil
      end
    end
    if s.turret_colors then
      s.turret_colors[unit] = nil
    end
  end
  fluid_neighbours_changed(entity, true)
  local pos = entity.valid and entity.position or nil
  local msg = M.removal_message(entity)
  if msg then
    msg.by = by
    local cx = pos and math.floor(pos.x / 32) or math.floor(msg.x / 8192)
    local cy = pos and math.floor(pos.y / 32) or math.floor(msg.y / 8192)
    transport.send_reliable_priority(msg, cx, cy)
    -- Neighbouring belts only change shape once this one is gone, so look at them next tick.
    if BELT_TYPES[entity.type] then
      local s = storage.f3d
      local p = entity.position
      s.belt_refresh[#s.belt_refresh + 1] = { surface = entity.surface.index, x = p.x, y = p.y }
    end
  end
end

-- Q6 (`/f3d-perf cliff_destroy`): watch cliffs near thrown cliff explosives or marked for
-- deconstruction via register_on_object_destroyed, so exploded cliffs send `del` immediately
-- and surviving neighbours within 6 tiles send `upd` on the next tick.
local WATCHED_CLIFF_TTL = 300
local WATCHED_CLIFF_DECON_TTL = 3600

local function prune_watched_cliffs(s)
  local wc = s and s.watched_cliffs
  if not wc or s.watched_cliffs_pruned == game.tick then
    return
  end
  s.watched_cliffs_pruned = game.tick
  local now = game.tick
  for reg, entry in pairs(wc) do
    local ttl = entry.ttl or WATCHED_CLIFF_TTL
    if (entry.tick or 0) + ttl < now then
      wc[reg] = nil
    end
  end
end

local function queue_cliff_refresh(si, x, y)
  local s = storage.f3d
  if not (s and s.client and si == s.surface_index) then
    return
  end
  s.cliff_refresh = s.cliff_refresh or {}
  s.cliff_refresh[#s.cliff_refresh + 1] = { surface = si, x = x, y = y }
end

local function watch_cliff(e, ttl)
  if not (perf.on("cliff_destroy") and e and e.valid and e.type == "cliff" and script.register_on_object_destroyed) then
    return
  end
  local s = storage.f3d
  if not s then
    return
  end
  local ok, reg = pcall(script.register_on_object_destroyed, e)
  if ok and reg then
    s.watched_cliffs = s.watched_cliffs or {}
    local p = e.position
    s.watched_cliffs[reg] = {
      s = e.surface.index,
      p = registry.entity_id(e.name),
      x = p.x,
      y = p.y,
      u = e.unit_number or 0,
      tick = game.tick,
      ttl = ttl or WATCHED_CLIFF_TTL,
    }
  end
end

function M.watch_cliffs_around(surface, pos, radius)
  if not (perf.on("cliff_destroy") and surface and pos and script.register_on_object_destroyed) then
    return
  end
  prune_watched_cliffs(storage.f3d)
  local r = tonumber(radius) or 6.5
  local found = surface.find_entities_filtered({
    type = "cliff",
    position = pos,
    radius = r,
  })
  for _, e in pairs(found) do
    watch_cliff(e)
  end
end

-- A rolling stock ghost the client was sent is gone (world.lua, stock_ghost): built by robots,
-- mined or cancelled, none of which the client otherwise hears of for a ghost of a mover.
-- Also handles cliffs registered in `watched_cliffs` (Q6).
function M.on_object_destroyed(event)
  local s = storage.f3d
  if not s then
    return
  end
  local g = s.stock_ghosts and s.stock_ghosts[event.registration_number]
  if g then
    s.stock_ghosts[event.registration_number] = nil
    local surface = game.get_surface(g.s)
    if surface and world.is_subscribed(surface, { x = g.x / 256, y = g.y / 256 }) then
      transport.send_reliable_priority({ t = "del", u = g.u, p = g.p, x = g.x, y = g.y },
        math.floor(g.x / 8192), math.floor(g.y / 8192))
    end
    return
  end
  local wc = s.watched_cliffs and s.watched_cliffs[event.registration_number]
  if wc then
    s.watched_cliffs[event.registration_number] = nil
    if not perf.on("cliff_destroy") then
      return
    end
    local pos = { x = wc.x, y = wc.y }
    world.bump(wc.s, pos, nil, nil, "watched_cliff")
    local surface = game.get_surface(wc.s)
    if surface and world.is_subscribed(surface, pos) then
      transport.send_reliable_priority({
        t = "del",
        u = wc.u,
        p = wc.p,
        x = world.fixed(wc.x),
        y = world.fixed(wc.y),
      }, math.floor(wc.x / 32), math.floor(wc.y / 32))
    end
    queue_cliff_refresh(wc.s, wc.x, wc.y)
  end
end

-- Deconstructing an area (planner, shortcut, cut) deletes the ghosts in it at once and raises no
-- event for them, so `act` runs between a look at the ghosts before and after: those gone get `del`.
function M.deconstructing(surface, area, force, act)
  local gone = M.leaving(surface.find_entities_filtered({ area = area, type = { "entity-ghost", "tile-ghost" }, force = force }))
  act()
  gone()
end

-- Wires added or removed between existing poles and combinators near the focus raise no event in
-- 2.x, so their wires are compared with the last look every half second; a change sends `upd`.
-- The last look is kept in storage (it decides what goes into the reliable stream).
local function watch_wires(s)
  local types = registry.wired_types()
  if #types == 0 then
    return
  end
  local f = s.focus
  local seen = {}
  local found = world.surface().find_entities_filtered({
    area = { { f.x - f.r, f.y - f.r }, { f.x + f.r, f.y + f.r } },
    type = types,
  })
  rate.read("wires", #found)
  for _, e in pairs(found) do
    local unit = e.unit_number
    if unit then
      local sig = entity_wire_sig(e)
      local before = s.wire_sigs[unit]
      seen[unit] = sig
      if before and before ~= sig then
        local si = (e.surface and e.surface.index) or (storage and storage.f3d and storage.f3d.surface_index) or (world.surface() and world.surface().index)
        if cev034() then
          change_detect.notify_geometry(si, unit, "wires", e)
        end
        if perf.on("rev_extra_events") and si then
          world.bump(si, e.position, e, nil, "watch_wires", true)
        end
        if watched(e) then
          send_entity("upd", e)
          pcall(belt_switch.rewired, e)
        end
      end
    end
  end
  s.wire_sigs = seen
  s.wire_at, s.wire_in = nil, nil
end

-- wire_strips (perf.lua): the focus square in WIRE_STRIPS strips of rows, one each run, so each wire is
-- looked at every 4 s (8 x 30 ticks) instead of every half second; the whole square cost 13.5 ms (up to
-- 49) on one tick twice a second on the owner's base. The client's own wire tools send their change at
-- once (wiring.lua) and built or mined entities carry their wires in their records: what is left for
-- this look is another player's hand, a blueprint pasted over poles and scripts, now up to 4 s late.
-- An entity belongs to the strip its centre is in. Each strip's signatures are merged into
-- s.wire_sigs (unit -> signature); s.wire_at (unit -> strip) and s.wire_in (strip -> {unit = true})
-- forget the ones a strip no longer finds. All in storage, from on_tick.
local WIRE_STRIPS = 8

local function watch_wire_strip(s)
  local types = registry.wired_types()
  if #types == 0 then
    return
  end
  local strip = (s.wire_strip or 0) % WIRE_STRIPS + 1
  s.wire_strip = strip
  s.wire_at = s.wire_at or {}
  s.wire_in = s.wire_in or {}
  local f = s.focus
  local h = 2 * f.r / WIRE_STRIPS
  local ya = f.y - f.r + (strip - 1) * h
  local yb = strip == WIRE_STRIPS and f.y + f.r or ya + h
  local found = world.surface().find_entities_filtered({
    area = { { f.x - f.r, ya }, { f.x + f.r, yb } },
    type = types,
  })
  rate.read("wires", #found)
  local sigs, at = s.wire_sigs, s.wire_at
  local mine = {}
  for _, e in pairs(found) do
    local unit = e.unit_number
    local y = unit and e.position.y
    if unit and y >= ya and (y < yb or strip == WIRE_STRIPS) then
      local sig = entity_wire_sig(e)
      local before = sigs[unit]
      sigs[unit], at[unit], mine[unit] = sig, strip, true
      if before and before ~= sig then
        local si = (e.surface and e.surface.index) or (storage and storage.f3d and storage.f3d.surface_index) or (world.surface() and world.surface().index)
        if cev034() then
          change_detect.notify_geometry(si, unit, "wires", e)
        end
        if perf.on("rev_extra_events") and si then
          world.bump(si, e.position, e, nil, "watch_wires", true)
        end
        if watched(e) then
          send_entity("upd", e)
          pcall(belt_switch.rewired, e)
        end
      end
    end
  end
  -- Gone from this strip, and not found in another since: forgotten (as the whole look's replace did).
  for unit in pairs(s.wire_in[strip] or {}) do
    if not mine[unit] and at[unit] == strip then
      sigs[unit], at[unit] = nil, nil
    end
  end
  s.wire_in[strip] = mine
end

-- (refresh_dedupe) The pipes' and belts' refresh lists (what was removed last tick) drained REFRESH_PRICE units
-- an entry from the events' share of the work budget, at least REFRESH_LEAST a tick, the rest next tick: 300
-- belts deconstructed in one tick made 150 searches and their records on the next. Off: all at once, as before.
local REFRESH_PRICE = 2
local REFRESH_LEAST = 16

local function drain_refresh(s, field, fn)
  local pending = s[field]
  if not pending then
    return
  end
  local n = #pending
  if n == 0 then
    return
  end
  if not perf.on("refresh_dedupe") then
    s[field] = {}
    for _, at in pairs(pending) do
      fn(at)
    end
    return
  end
  local i, done = 1, 0
  while i <= n do
    if done >= REFRESH_LEAST and not budget.can(REFRESH_PRICE, "events", EVENT_SHARE) then
      break
    end
    fn(pending[i])
    budget.spend(REFRESH_PRICE, "events")
    done, i = done + 1, i + 1
  end
  if i > n then
    s[field] = {}
  else
    local rest = {}
    for j = i, n do
      rest[#rest + 1] = pending[j]
    end
    s[field] = rest
  end
end

local function get_surface_safe(si)
  if not (si and game and game.get_surface) then
    return nil
  end
  local ok, surf = pcall(game.get_surface, si)
  if ok and surf and surf.valid then
    return surf
  end
  return nil
end

local function refresh_pipe_at(at)
  local surface = at and at.box and get_surface_safe(at.surface) or nil
  if surface then
    refresh_pipes_near(surface, at.box)
  end
end

local function refresh_belts_at(at)
  local surface = at and at.x and at.y and get_surface_safe(at.surface) or nil
  if surface then
    local belts = surface.find_entities_filtered({
      area = { { at.x - 1.5, at.y - 1.5 }, { at.x + 1.5, at.y + 1.5 } },
      type = "transport-belt",
    })
    for _, belt in pairs(belts) do
      if watched(belt) then
        refresh_send(belt)
      end
    end
  end
end

local function refresh_cliffs_at(at)
  local surface = at and at.x and at.y and get_surface_safe(at.surface) or nil
  if not surface then
    return
  end
  local cliffs = surface.find_entities_filtered({
    area = { { at.x - 6, at.y - 6 }, { at.x + 6, at.y + 6 } },
    type = "cliff",
  })
  for _, cliff in pairs(cliffs) do
    world.bump(at.surface, cliff.position, nil, nil, "refresh_cliffs")
    if watched(cliff) then
      refresh_send(cliff)
    end
  end
end

function M.tick()
  local s = storage.f3d
  if perf.on("refresh_dedupe") then
    refresh_set, refresh_list = {}, {}
    if perf.on("send_once") then
      sent_set = {}
    end
  end
  drain_events(s)
  blasts.tick()
  if rate.due("wires", WIRE_INTERVAL) then
    if perf.on("wire_strips") then
      watch_wire_strip(s)
    else
      watch_wires(s)
    end
  end
  drain_refresh(s, "pipe_refresh", refresh_pipe_at)
  drain_refresh(s, "belt_refresh", refresh_belts_at)
  drain_refresh(s, "cliff_refresh", refresh_cliffs_at)
  flush_refresh()
end

-- Re-emit and update turrets tracked by `player` or `storage.f3d.turret_colors` after a colour change.
function M.refresh_turrets(force, player, new_col)
  if not perf.on("turret_color") then
    return
  end
  local s = storage.f3d
  local tc = s and s.turret_colors or nil
  local ok_s, list = pcall(function() return game.surfaces end)
  if not ok_s or not list then
    return
  end
  for _, surf in pairs(list) do
    if surf and surf.valid then
      local filter = { type = world_chunk.TURRET_TYPE_LIST }
      if force then
        filter.force = force
      end
      local ok_f, turrets = pcall(surf.find_entities_filtered, filter)
      if ok_f and turrets then
        for _, e in pairs(turrets) do
          if e and e.valid then
            local unit = e.unit_number
            local matched = false
            if player then
              local ok_u, u = pcall(function() return e.last_user end)
              if ok_u and u == player then
                matched = true
              end
            end
            if not matched and unit and tc and tc[unit] ~= nil then
              matched = true
              if new_col then
                tc[unit] = { r = new_col.r or 0, g = new_col.g or 0, b = new_col.b or 0, a = new_col.a or 1 }
              end
            end
            if matched then
              M.event_changed(e, "refresh_turrets")
            end
          end
        end
      end
    end
  end
end

local hooked_events = {}
local function hook_event(id, fn)
  if not id then
    return
  end
  local cur = script.get_event_handler and script.get_event_handler(id) or nil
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

local function read_ev_field(ev, key)
  return ev[key]
end

local function on_pre_entity_settings_pasted(event)
  if not cev034() or not event then
    return
  end
  local ok_d, e = pcall(read_ev_field, event, "destination")
  e = ok_d and e or nil
  if e and e.valid then
    change_detect.note_pre_paste(e)
  end
end

local function on_entity_settings_pasted(event)
  if not event then
    return
  end
  local ok_d, e = pcall(read_ev_field, event, "destination")
  e = ok_d and e or nil
  if not (e and e.valid) then
    return
  end
  local c_on = cev034()
  local noop = c_on and change_detect.is_paste_noop and change_detect.is_paste_noop(e, true) or false
  alt_mode.check(e)
  belt_switch.configured(e)
  local ok_s, surf = pcall(read_ev_field, e, "surface")
  local si = (ok_s and surf and surf.valid) and surf.index or nil
  if noop then
    if change_detect.confirm_paste_noop then
      change_detect.confirm_paste_noop(e)
    end
    if si then
      world.bump(si, e.position)
    end
    if storage and storage.f3d then
      note_wires(e)
    end
    return
  end
  if c_on or not hand034() then
    M.configured(e, c_on and "entity_paste" or nil)
  else
    M.configured(e, false)
    notify_hand_geom(si, e.unit_number)
  end
  if circuits.OPERATION[e.type] then
    M.event_changed(e) -- its record has the symbol on its display
  end
  if si then
    world.bump(si, e.position)
  end
end

local function on_blueprint_settings_pasted(event)
  local c_on = cev034()
  local h_on = hand034()
  local rev_on = perf.on("rev_extra_events")
  if not event then
    return
  end
  local ok_e, e = pcall(read_ev_field, event, "entity")
  if not ok_e or not e then
    local ok_d, d = pcall(read_ev_field, event, "destination")
    e = ok_d and d or nil
  end
  if not (e and e.valid) then
    return
  end
  if not (c_on or h_on) then
    fluid_neighbours_changed(e, false) -- (a blueprint's recipe; the paths below send the pipes themselves)
    if rev_on then
      world.touched(e, nil, true)
    end
    return
  end
  local ok_s, surf = pcall(read_ev_field, e, "surface")
  local si = (ok_s and surf and surf.valid) and surf.index or nil
  if not c_on then
    fluid_neighbours_changed(e, false)
    if rev_on then
      world.touched(e, nil, true)
    end
    notify_hand_geom(si, e.unit_number)
    return
  end
  local ok_pd, prev_dir = pcall(read_ev_field, event, "previous_direction")
  local dir_changed = ok_pd and prev_dir ~= nil and e.direction ~= prev_dir
  local noop = (not dir_changed) and change_detect.is_paste_noop and change_detect.is_paste_noop(e, true) or false
  if noop and storage and storage.f3d and e.unit_number then
    if not wired_set then
      wired_set = {}
      for _, t in pairs(registry.wired_types()) do
        wired_set[t] = true
      end
    end
    local cur_w = entity_wire_sig(e)
    if wired_set[e.type] then
      if storage.f3d.wire_sigs and cur_w ~= storage.f3d.wire_sigs[e.unit_number] then
        noop = false
      end
    elseif cur_w ~= nil and cur_w ~= "" then
      noop = false
    end
  end
  alt_mode.check(e)
  belt_switch.configured(e)
  pcall(belt_switch.rewired, e)
  if noop then
    if change_detect.confirm_paste_noop then
      change_detect.confirm_paste_noop(e)
    end
    if si then
      world.bump(si, e.position)
    end
    return
  end
  change_detect.notify_geometry(si, e.unit_number, dir_changed and "rotated" or "blueprint_paste", e)
  run_configure_listeners(e)
  event_with(e, "upd")
  if e.type == "underground-belt" and dir_changed then
    local other = underground_other(e)
    if other then
      local osi = other.surface and other.surface.index or nil
      change_detect.notify_geometry(osi, other.unit_number, "rotated", other)
      M.event_changed(other)
    end
  end
end

local function prune_teleport_refresh(s, new_si, nx, ny)
  local br = s.belt_refresh
  if br and #br > 0 then
    local kept = {}
    for i = 1, #br do
      local at = br[i]
      if at and get_surface_safe(at.surface)
          and not (new_si and nx and ny and at.surface == new_si and at.x == nx and at.y == ny) then
        kept[#kept + 1] = at
      end
    end
    s.belt_refresh = kept
  end
  local pr = s.pipe_refresh
  if pr and #pr > 0 then
    local kept = {}
    for i = 1, #pr do
      local at = pr[i]
      if at and get_surface_safe(at.surface)
          and not (new_si and nx and ny and at.surface == new_si and at.cx == nx and at.cy == ny) then
        kept[#kept + 1] = at
      end
    end
    s.pipe_refresh = kept
  end
end

local function notify_teleport_old(s, e, old_si, new_si, ox, oy, moved)
  if not (moved and ox and oy and old_si) then
    return
  end
  local old_p = { x = ox, y = oy }
  local old_surf = (old_si == new_si and e.surface and e.surface.valid and e.surface) or get_surface_safe(old_si)
  if not old_surf then
    return
  end
  world.bump(old_si, old_p)
  if registry.is_static(e.type) and world.is_subscribed(old_surf, old_p) and not world.hidden(e, old_surf, old_p) then
    transport.send_reliable_priority({
      t = "del",
      u = e.unit_number or 0,
      p = registry.entity_id(e.name),
      x = world.fixed(ox),
      y = world.fixed(oy),
    }, math.floor(ox / 32), math.floor(oy / 32))
    if s and e.unit_number and M.on_moved_away then
      M.on_moved_away(s, e.unit_number)
    end
    if s and BELT_TYPES[e.type] then
      s.belt_refresh = s.belt_refresh or {}
      s.belt_refresh[#s.belt_refresh + 1] = { surface = old_si, x = ox, y = oy }
    end
  end
  if s and s.client and old_si == s.surface_index and registry.is_fluid(e.type) then
    s.pipe_refresh = s.pipe_refresh or {}
    s.pipe_refresh[#s.pipe_refresh + 1] = {
      surface = old_si,
      cx = ox,
      cy = oy,
      box = { left_top = { x = ox - 1, y = oy - 1 }, right_bottom = { x = ox + 1, y = oy + 1 } },
    }
  end
end

local function on_script_raised_teleported(event)
  local c_on = cev034()
  local h_on = hand034()
  local bso = bs_options.O
  local bs_tel = h_on or (bso.opt_034_master ~= false
      and (bso.anchor_034 == true or bso.anchor_chest_034 == true or bso.hand_geom_034 == true))
  local rev_on = perf.on("rev_extra_events")
  if not (c_on or bs_tel or rev_on) or not event then
    return
  end
  local ok_e, e = pcall(read_ev_field, event, "entity")
  e = ok_e and e or nil
  if not (e and e.valid) then
    return
  end
  local s = storage and storage.f3d or nil
  local ok_ns, nsurf = pcall(read_ev_field, e, "surface")
  local new_si = (ok_ns and nsurf and nsurf.valid) and nsurf.index or nil
  local u = e.unit_number
  local ok_osi, osi = pcall(read_ev_field, event, "old_surface_index")
  local old_si = (ok_osi and osi) or new_si
  local ok_op, old_pos = pcall(read_ev_field, event, "old_position")
  old_pos = ok_op and old_pos or nil
  local ox = old_pos and (old_pos.x or old_pos[1]) or nil
  local oy = old_pos and (old_pos.y or old_pos[2]) or nil
  local pos = e.position
  local nx, ny = pos and pos.x or nil, pos and pos.y or nil
  local moved = (old_si ~= new_si) or (ox ~= nil and oy ~= nil and nx ~= nil and ny ~= nil and (ox ~= nx or oy ~= ny))
  if not c_on then
    if rev_on then
      if moved and old_si and ox and oy then
        world.bump(old_si, { x = ox, y = oy }, e, nil, nil, true)
      end
      world.touched(e, nil, true)
    end
    if h_on then
      if old_si and old_si ~= new_si then
        notify_hand_geom(old_si, u)
      end
      notify_hand_geom(new_si, u)
    end
    loaded.tell("belt_sim", "on_entity_teleported", e, old_si, ox, oy, new_si, nx, ny)
    return
  end

  take_pending(e, old_si, ox, oy)
  if s and s.evq and s.evq.sa_u and u then
    s.evq.sa_u[u] = nil
  end
  if refresh_set and u then
    refresh_set[u] = nil
  end
  if s then
    prune_teleport_refresh(s, new_si, nx, ny)
  end

  if moved then
    if old_si and old_si ~= new_si then
      change_detect.notify_geometry(old_si, u, "teleport_old", e)
    end
    change_detect.notify_geometry(new_si, u, "teleport", e)
    notify_teleport_old(s, e, old_si, new_si, ox, oy, true)
    if s and u and s.wire_sigs then
      s.wire_sigs[u] = nil
      if s.wire_at then
        s.wire_at[u] = nil
      end
    end
    loaded.tell("belt_sim", "on_entity_teleported", e, old_si, ox, oy, new_si, nx, ny)
    for _, f in ipairs(M.remove_listeners) do
      f(e)
    end
  else
    change_detect.notify_geometry(new_si, u, "teleport", e)
  end

  alt_mode.check(e)
  belt_switch.configured(e)
  change_detect.update_settings_sig(e)
  run_configure_listeners(e)
  if moved then
    M.event_added(e)
  else
    M.event_changed(e)
  end
end

function M.register()
  nests.init({ built = M.event_added })
  -- Blasts that change the ground (blasts.lua).
  blasts.init({ world = world, budget = budget, perf = perf, registry = registry, profile = profile,
    watch_cliffs = M.watch_cliffs_around })
  if defines.events.on_script_trigger_effect then
    script.on_event(defines.events.on_script_trigger_effect, blasts.on_effect)
  end
  local function on_added(event)
    local entity = event.entity or event.destination
    if not nests.built(entity) then
      M.event_added(entity)
    end
  end
  script.on_event({
    defines.events.on_built_entity,
    defines.events.on_robot_built_entity,
    defines.events.on_space_platform_built_entity,
    defines.events.script_raised_built,
    defines.events.script_raised_revive,
    defines.events.on_entity_cloned,
  }, on_added)

  -- Biters settled (event_sounds.lua's handler runs this one first). In sight the nest is sent at once; Factorio
  -- raises nothing else for it.
  script.on_event(defines.events.on_biter_base_built, function(event)
    if perf.on("nests_seen") then
      on_added(event)
    end
  end)

  script.on_event({
    defines.events.on_space_platform_mined_entity,
    defines.events.script_raised_destroy,
    defines.events.on_resource_depleted,
  }, function(event)
    M.removed(event.entity)
  end)
  -- Who mined it goes on its `del` (`by`, v032-snd-w3): the client plays a robot's deconstruct sound, and
  -- another player's mining, as Factorio does.
  script.on_event(defines.events.on_player_mined_entity, function(event)
    M.removed(event.entity, "p")
  end)
  script.on_event(defines.events.on_robot_mined_entity, function(event)
    M.removed(event.entity, "r")
  end)
  -- Q6: robot exploded a cliff: send `del` now and refresh surviving neighbours' cliff_orientation next tick.
  if defines.events.on_pre_robot_exploded_cliff then
    script.on_event(defines.events.on_pre_robot_exploded_cliff, function(event)
      local cliff = event.cliff
      if not (cliff and cliff.valid) then
        return
      end
      if not perf.on("cliff_destroy") then
        if perf.on("rev_extra_events") then
          world.touched(cliff, nil, true)
        end
        return
      end
      local si = cliff.surface.index
      local p = cliff.position
      local wc = storage.f3d and storage.f3d.watched_cliffs
      if wc then
        local fx, fy = world.fixed(p.x), world.fixed(p.y)
        for reg, entry in pairs(wc) do
          if entry.s == si and world.fixed(entry.x) == fx and world.fixed(entry.y) == fy then
            wc[reg] = nil
          end
        end
      end
      M.removed(cliff, "r")
      queue_cliff_refresh(si, p.x, p.y)
    end)
  end
  -- Q6: a player in Factorio (hybrid / MP) threw a destroy-cliffs capsule: watch nearby cliffs so
  -- exploded cliffs send `del` immediately via on_object_destroyed and refresh neighbours.
  if defines.events.on_player_used_capsule then
    script.on_event(defines.events.on_player_used_capsule, function(event)
      if not perf.on("cliff_destroy") then
        return
      end
      local item = event.item
      local ok, action = pcall(function() return item and item.capsule_action end)
      if not ok or not action or action.type ~= "destroy-cliffs" then
        return
      end
      local player = event.player_index and game.get_player(event.player_index)
      if not (player and player.valid and event.position) then
        return
      end
      local ok_surf, surface = pcall(function() return player.surface end)
      if ok_surf and surface then
        M.watch_cliffs_around(surface, event.position, (action.radius or 1.5) + 5)
      end
    end)
  end
  -- on_entity_died is registered by combat.lua, which also tells the client about the death.
  -- What a building leaves when destroyed: its remnants, sent like a new entity.
  -- A character's corpse too (corpses.lua).
  script.on_event(defines.events.on_post_entity_died, function(event)
    local ok, err = pcall(corpses.on_post_entity_died, event)
    if not ok then
      log("[factorio-3d-bridge] corpses: " .. tostring(err))
    end
    for _, corpse in pairs(event.corpses or {}) do
      if corpse.valid and registry.remnant_of(corpse.name) then
        world.bump(corpse.surface.index, corpse.position)
      end
      if corpse.valid and registry.remnant_of(corpse.name)
          and world.is_subscribed(corpse.surface, corpse.position)
          and not world.dark(corpse.surface, corpse.position) then
        send_entity("add", corpse)
      end
    end
    -- The ghost left for the robots to rebuild it (its record says it stands on a wreck, extra.wk).
    local ghost = event.ghost
    if ghost and ghost.valid then
      world.bump(ghost.surface.index, ghost.position)
      if watched(ghost) then
        send_entity("add", ghost)
      end
    end
  end)

  -- Alt-mode's icon (issue #9) after settings pasted in the real game or a player there closing the
  -- machine's window (where its recipe or filters are set). The bridge's own paste sends `upd`.
  local ok_pre_ep, id_pre_ep = pcall(function() return defines.events.on_pre_entity_settings_pasted end)
  if ok_pre_ep and id_pre_ep then
    hook_event(id_pre_ep, on_pre_entity_settings_pasted)
  end
  local ok_ep, id_ep = pcall(function() return defines.events.on_entity_settings_pasted end)
  if ok_ep and id_ep then
    hook_event(id_ep, on_entity_settings_pasted)
  end
  -- A train or stop repainted, from Zenith's screen or in the real game (H21, Q20).
  script.on_event(defines.events.on_entity_color_changed, function(event)
    local e = event.entity
    if e and e.valid then
      if RECOLOURED[e.type] then
        if e.type == "train-stop" then
          M.event_changed(e)
        elseif M.on_stock_recoloured then
          M.on_stock_recoloured(e)
        end
      elseif world_chunk.TURRET_TYPES[e.type] and perf.on("turret_color") then
        M.event_changed(e)
      end
    end
  end)
  if defines.events.on_player_changed_color then
    script.on_event(defines.events.on_player_changed_color, function(event)
      if not perf.on("turret_color") then
        return
      end
      local p = event.player_index and game.get_player(event.player_index)
      if p and p.valid then
        M.refresh_turrets(p.force, p, p.color)
      end
    end)
  end
  script.on_event(defines.events.on_gui_closed, function(event)
    local e = event and event.entity
    if e and e.valid then
      alt_mode.check(e)
      belt_switch.configured(e)
      M.configured(e)
      if e.valid and circuits.OPERATION[e.type] then
        M.event_changed(e) -- its record has the symbol on its display
      end
      if e.valid then
        world.bump(e.surface.index, e.position)
      end
    end
  end)

  -- A player's R in the game: an underground pair turns together (M.rotated).
  script.on_event(defines.events.on_player_rotated_entity, function(event)
    M.event_rotated(event.entity)
  end)
  -- Marks for deconstruction and upgrade show in the record (extra.d, extra.up).
  script.on_event(defines.events.on_marked_for_deconstruction, function(event)
    local e = event.entity
    if perf.on("cliff_destroy") and e and e.valid and e.type == "cliff" then
      prune_watched_cliffs(storage.f3d)
      watch_cliff(e, WATCHED_CLIFF_DECON_TTL)
    end
    M.event_changed(e)
  end)
  script.on_event(defines.events.on_player_flipped_entity, function(event)
    local e = event.entity
    if cev034() and e and e.valid then
      local si = e.surface and e.surface.index or nil
      change_detect.notify_geometry(si, e.unit_number, "flipped", e)
    end
    M.event_changed(e)
  end)
  script.on_event({
    defines.events.on_cancelled_deconstruction,
    defines.events.on_marked_for_upgrade,
    defines.events.on_cancelled_upgrade,
  }, function(event)
    M.event_changed(event.entity)
  end)

  local ok_bp, id_bp = pcall(function() return defines.events.on_blueprint_settings_pasted end)
  if ok_bp and id_bp then
    hook_event(id_bp, on_blueprint_settings_pasted)
  end
  local ok_tp, id_tp = pcall(function() return defines.events.script_raised_teleported end)
  if ok_tp and id_tp then
    hook_event(id_tp, on_script_raised_teleported)
  end

  local function on_tiles(event)
    local surface = game.get_surface(event.surface_index)
    if not surface then
      return
    end
    local positions = {}
    for _, t in pairs(event.tiles) do
      -- (script_raised_set_tiles names the new tile only)
      positions[#positions + 1] = { x = t.position.x, y = t.position.y, old = t.old_tile and t.old_tile.name }
    end
    world.tiles_changed(surface, positions)
  end
  script.on_event({
    defines.events.on_player_built_tile,
    defines.events.on_robot_built_tile,
    defines.events.on_space_platform_built_tile,
    defines.events.on_player_mined_tile,
    defines.events.on_robot_mined_tile,
    defines.events.on_space_platform_mined_tile,
    defines.events.script_raised_set_tiles,
  }, on_tiles)

  script.on_event(defines.events.on_chunk_generated, function(event)
    world.on_chunk_generated(event.surface, event.position)
  end)

  -- Row 1.7 (`/f3d-perf rev_extra_events`): additional Factorio 2.1 world-mutating events that
  -- bump chunk revisions without duplicating existing `script.on_event` registrations.
  local function hook_extra_rev(ev_name, fn)
    local ok_ev, ev_id = pcall(function() return defines.events[ev_name] end)
    if ok_ev and ev_id then
      hook_event(ev_id, fn)
    end
  end
  local function on_extra_entity(event)
    if not perf.on("rev_extra_events") or not event then
      return
    end
    local ok_e, e = pcall(read_ev_field, event, "entity")
    if ok_e and e and e.valid then
      world.touched(e, nil, true)
    end
  end
  local function on_extra_ghost(event)
    if not perf.on("rev_extra_events") or not event then
      return
    end
    local ok_g, g = pcall(read_ev_field, event, "ghost")
    if ok_g and g and g.valid then
      world.touched(g, nil, true)
    end
  end
  -- (nests_seen's handler above sends a settled nest and counts it, once: this one only without it.)
  hook_extra_rev("on_biter_base_built", function(event)
    if not perf.on("nests_seen") then
      on_extra_entity(event)
    end
  end)
  hook_extra_rev("on_trigger_created_entity", on_extra_entity)
  hook_extra_rev("on_pre_ghost_deconstructed", on_extra_ghost)
  hook_extra_rev("on_pre_ghost_upgraded", on_extra_ghost)
  hook_extra_rev("on_area_cloned", function(event)
    if not perf.on("rev_extra_events") or not event then
      return
    end
    local ok_s, surf = pcall(read_ev_field, event, "destination_surface")
    local ok_a, area = pcall(read_ev_field, event, "destination_area")
    if ok_s and surf and surf.valid and ok_a and area then
      world.bump_area(surf.index, area)
    end
  end)
  hook_extra_rev("on_brush_cloned", function(event)
    if not perf.on("rev_extra_events") or not event then
      return
    end
    local ok_s, surf = pcall(read_ev_field, event, "destination_surface")
    local ok_p, positions = pcall(read_ev_field, event, "source_positions")
    if ok_s and surf and surf.valid and ok_p and positions then
      local ok_so, src_off = pcall(read_ev_field, event, "source_offset")
      local ok_do, dst_off = pcall(read_ev_field, event, "destination_offset")
      world.bump_brush(surf.index, positions, ok_so and src_off or nil, ok_do and dst_off or nil)
    end
  end)
  hook_extra_rev("on_surface_imported", function(event)
    if not perf.on("rev_extra_events") or not event then
      return
    end
    local ok_si, si = pcall(read_ev_field, event, "surface_index")
    if ok_si and si then
      world.invalidate_surface_revs(si)
    end
  end)
end

return M
