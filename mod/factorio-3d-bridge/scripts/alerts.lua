-- Factorio's alerts for the bridge's force. LuaPlayer.get_alerts needs a player, which the
-- bridge's character hasn't, so the same alerts are worked out here: from events (entity
-- destroyed, under attack, turret firing) and from scans of the force's entities on every
-- surface (turret out of ammo, machines without power or fuel or with their output full, drills with
-- nothing left to mine, ghosts missing material or robots, damaged buildings without repair packs,
-- trains out of fuel or without a path, platform, asteroid collector and rocket silo problems).
--
-- Event alerts live in `storage` (written only from events and on_tick). Scan results only feed
-- the `al` message, so they stay module-local. One kind of scan runs per SCAN_STEP ticks, so a
-- busy base's cost is spread out.
--
-- Machines not connected to any pole (the unplugged icon) round the client's focus don't wait for
-- the pass (J5: the owner saw the icon come and go late, 10-40 s with the pass's interval and its
-- length on a big base): fluids_power.lua's read of every electric machine there, once a second,
-- says which are unplugged, and building or removing a pole or an electric machine has the machines
-- round it read again the next tick. Either sends `al` at once when the list changed. The pass still
-- finds them everywhere else.
--
-- The same goes for the other warnings Factorio draws over a machine (J22, J27, J28: the owner saw the
-- no-ammo and no-fuel icons come and go late too): turrets out of ammo, machines out of fuel and drills
-- with nothing left to mine round the focus come from that once-a-second read (fluids_power.lua reads
-- every electric type's status for `pw` anyway, and the turrets and burners it leaves out besides), a
-- turret or burner built or removed has itself read again the next tick, and items put into or taken out
-- of a building by the character (session.lua: take, put, move, xfer, fast, drop) have the buildings in
-- its reach read again 2 and 20 ticks after (a burner takes its fuel on its next update). `status_near`
-- (perf.lua) off: those kinds from the pass alone, as before.
--
-- Pipelines over Factorio's extent limit (L11, `pipeline`, pipelines.lua): one entity a fluid segment whose
-- status is pipeline_overextended. The pass reads pipes, pipes to ground and storage tanks too (a quarter of
-- a machine's cost each); a pipe-type entity or pump built, removed or turned on the focus surface has the
-- pipelines round it read the tick after (storage.f3d.al_pspots), what they find kept in storage.f3d.al_pipe,
-- and `al` goes at once when that changes. Every listed entity is read again as `al` is made, so a pipeline a
-- pump has split goes then. `pipe_alerts` (perf.lua) off: none.
--
-- Programmable speakers with "Show alert" (`custom`): speakers.lua reads them; an entry says besides the entity its
-- message, its icon ([type, name, quality?], "" none) and whether it shows on the map. `al` goes at once for a new one.
-- Mods' custom alerts (mod_alerts.lua) stand in the same kind, for a real player and a client that says `calerts`.

local transport = require("scripts.transport")
local world = require("scripts.world")
local puppet = require("scripts.puppet")
local tracker = require("scripts.tracker")
local perf = require("scripts.perf")
local obs_cache = require("scripts.obs_cache")
local rate = require("scripts.rate")
local registry = require("scripts.registry")
local fluids_power = require("scripts.fluids_power")
local pipelines = require("scripts.pipelines")
local profile = require("scripts.profile")
local budget = require("scripts.budget")
local speakers = require("scripts.speakers")
local barrier = require("scripts.barrier")
local map = require("scripts.map")
local mod_alerts = require("scripts.mod_alerts")

local M = {}

-- Module-local counters for tests/probes (never in storage).
M.counts = { chunk_scans = 0, spot_scans = 0, inv_gets = 0, empty_skips = 0, budget_yields = 0,
  pick_cache_hits = 0, pick_cache_misses = 0 }

local SEND_INTERVAL = 60
local SCAN_STEP = 40         -- the small scans (repair packs, trains, platforms), one each this often
local PER_KIND = 40          -- entities listed per kind (the count is the full number)
local GHOSTS_MAX = 3000      -- ghosts looked at per pass
local CHUNKS_PER_TICK = 32   -- the entity pass's budget per tick: chunks looked in,
local ENTITIES_PER_TICK = 40 -- and entities checked (a ghost counts 4)
-- A pass starts at most this often (the owner's save: ~0.35 ms a tick for ~7 s; at its belts, Zenith Test,
-- the pass fills the interval, 0.6 ms a tick); under `rate` level 2 and 3 it waits 2 and 4 times as
-- long between passes (rate.lua's `al`: machines without power, output full, turrets out of ammo show
-- 20-40 s late instead of 10), one of the jobs that pay for the belt updates keeping their 6 ticks.
local PASS_INTERVAL = 600
-- How long an event alert stays after its last event (ticks); Factorio's own timings aren't in
-- the API, these are close to what the game shows.
local LIFETIME = { destroyed = 30 * 60, attack = 5 * 60, fire = 5 * 60, expansion = 30 * 60 }

-- Machines whose status says no power, no fuel, output full or nothing to mine.
local PASS_TYPES = { "ammo-turret", "entity-ghost", "assembling-machine", "furnace", "mining-drill", "lab", "inserter",
  "boiler", "beacon", "radar", "rocket-silo", "asteroid-collector", "agricultural-tower", "burner-generator", "reactor",
  "pump", "roboport" }
local NOT_DESTROYED_ALERT = { ["entity-ghost"] = true, ["tile-ghost"] = true, ["character-corpse"] = true, corpse = true,
  ["item-entity"] = true, projectile = true, ["combat-robot"] = true }

local scans = {}       -- kind -> {entries}, refreshed by the scans
-- entry -> the entity it is about, for the scans' entries: a pass is seconds old by the time it is
-- sent, and an entity mined or destroyed since is left out (owner's G19: icons over empty ground).
-- Weak keys: entries go with the scan results that hold them.
local subjects = setmetatable({}, { __mode = "k" })
local status_names
local present_types    -- filters out types this game hasn't got (find_entities_filtered rejects unknown types)
local repair_items
-- (gc_lean) Cached LuaInventory handles (inv_id -> unit -> {e, inv}) and module-local pcall/sort helpers.
local inv_cache = {}
local inv_cache_n = 0
local INV_CACHE_CAP = 4096

local function find_nets(surface, pos, f) return surface.find_logistic_networks_by_construction_area(pos, f) end
local function proto_get_supply_area(proto) return proto.get_supply_area_distance() end
local function proto_supply_area(proto) return proto.supply_area_distance end
local function force_platforms(f) return f.platforms end
local function force_lnets(f) return f.logistic_networks end
local function net_active_providers(net) return net.active_providers end
local function net_storages(net) return net.storages end
local function net_cells(net) return net.cells end
local function net_all_log(net) return net.all_logistic_robots end
local function net_all_con(net) return net.all_construction_robots end
local function cell_owner(cell) return cell.owner end
local function cell_mobile(cell) return cell.mobile end
local function get_entity_inv(e, inv_id) return e.get_inventory(inv_id) end
local function inv_is_empty(inv) return inv.is_empty() end
local function inv_is_full(inv) return inv.is_full() end
local function inv_empty_stacks(inv) return inv.count_empty_stacks(true, false) end
local function inv_len(inv) return #inv end
local function inv_contents(inv) return inv.get_contents() end
local function define_inv(name) return defines.inventory[name] end
local function item_stack_size(name) return prototypes.item[name].stack_size end

local function prune_inv_cache()
  if perf.on("obs_share") then
    obs_cache.prune_invs()
  end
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

local function cached_inv(e, inv_id, unit)
  if not perf.on("gc_lean") then
    inv_cache = {}
    inv_cache_n = 0
    M.counts.inv_gets = M.counts.inv_gets + 1
    local ok, inv = pcall(get_entity_inv, e, inv_id)
    return ok and inv or nil
  end
  if perf.on("obs_share") then
    local inv, missed = obs_cache.inv(e, inv_id, unit)
    if missed then
      M.counts.inv_gets = M.counts.inv_gets + 1
    end
    return inv
  end
  unit = unit or e.unit_number
  if unit then
    local bucket = inv_cache[inv_id]
    if not bucket then
      bucket = {}
      inv_cache[inv_id] = bucket
    end
    local c = bucket[unit]
    if c and c.e == e and e.valid and c.inv and c.inv.valid then
      return c.inv
    end
    M.counts.inv_gets = M.counts.inv_gets + 1
    local ok, inv = pcall(get_entity_inv, e, inv_id)
    if ok and inv and inv.valid then
      if c == nil then
        if inv_cache_n >= INV_CACHE_CAP then
          prune_inv_cache()
          if inv_cache_n >= INV_CACHE_CAP then
            inv_cache = {}
            inv_cache_n = 0
            bucket = {}
            inv_cache[inv_id] = bucket
          end
        end
        inv_cache_n = inv_cache_n + 1
      end
      bucket[unit] = { e = e, inv = inv }
      return inv
    end
    if c ~= nil then
      inv_cache_n = inv_cache_n - 1
    end
    bucket[unit] = nil
    return ok and inv or nil
  end
  M.counts.inv_gets = M.counts.inv_gets + 1
  local ok, inv = pcall(get_entity_inv, e, inv_id)
  return ok and inv or nil
end

local function force()
  local c = puppet.get()
  return c and c.force or game.forces.player
end

local function state()
  local s = storage.f3d
  s.al = s.al or { destroyed = {}, attack = {}, fire = {}, hurt = {} }
  s.al.hurt = s.al.hurt or {}
  s.al.expansion = s.al.expansion or {}  -- (a save from before it)
  return s.al
end

-- What a machine without fuel lacks, by prototype name: "no_fuel", or its burner's usage when that isn't fuel
-- ("nutrients" a biochamber's, "food" a captive spawner's: Factorio draws the usage's own icon).
local fuel_words = {}
local function burner_usage_name(e)
  return e.prototype.burner_prototype.burner_usage.name
end
local function fuel_word(name, e)
  local word = fuel_words[name]
  if not word then
    local ok, usage = pcall(burner_usage_name, e)
    word = ok and usage ~= "fuel" and usage or "no_fuel"
    fuel_words[name] = word
  end
  return word
end

-- [x, y, surface index, name (a ghost's: what it will build), unit, subject?]
local function entry(e, extra, unit)
  local etype = e.type
  local u = unit or e.unit_number
  local px, py = obs_cache.pos_xy(e, u)
  local name = etype == "entity-ghost" and e.ghost_name or e.name
  local rec = { world.fixed(px), world.fixed(py), e.surface_index, name, u or 0 }
  if extra then
    rec[6] = extra == "no_fuel" and fuel_word(name, e) or extra
  end
  subjects[rec] = e
  return rec
end

-- A scan's entries whose entity is still there.
local function still_there(list)
  local out = {}
  for _, rec in ipairs(list) do
    local e = subjects[rec]
    if e == nil or obs_cache.valid(e) then
      out[#out + 1] = rec
    end
  end
  return out
end

local function key_of(e)
  if e.unit_number then
    return e.unit_number
  end
  local p = e.position
  return e.surface.index .. ":" .. e.name .. ":" .. p.x .. "," .. p.y
end

local function types(list)
  if not present_types then
    present_types = {}
    for _, proto in pairs(prototypes.entity) do
      present_types[proto.type] = true
    end
  end
  local out = {}
  for _, t in ipairs(list) do
    if present_types[t] then
      out[#out + 1] = t
    end
  end
  return out
end

local function status_name(status)
  if not status_names then
    status_names = {}
    for name, value in pairs(defines.entity_status) do
      status_names[value] = name
    end
  end
  return status and status_names[status] or nil
end

---------------------------------------------------------------------------------------------
-- Events (called from combat.lua, which owns on_entity_damaged and on_entity_died)

-- A big attack on a big base remembers at most this many of each (the cloud session's cap, so
-- storage can't grow without bound between expiries).
local MAX_REMEMBERED = 500

local function remember(list, key, value)
  if list[key] ~= nil or table_size(list) < MAX_REMEMBERED then
    list[key] = value
  end
end

-- By index: a damage or death event asks this several times over, and each `.force` is one more object for the
-- collector (in a fight some 90 a tick).
local function own_index()
  local c = puppet.get()
  return c and c.force_index or game.forces.player.index
end

local function ours(e)
  return e.valid and e.force_index == own_index()
end

function M.on_damaged(event)
  local e = event.entity
  if not (storage.f3d.client and e and e.valid) then
    return
  end
  local al = state()
  -- One record per entity and tick: the next `al` is built from on_tick, after every hit of this one.
  local key = key_of(e)
  local rec = al.attack[key]
  if not (rec and rec.t == game.tick) then
    local by = event.force
    if ours(e) and by and by.index ~= e.force_index then
      rec = rec or {}
      rec.t = game.tick
      rec.e = entry(e)
      remember(al.attack, key, rec)
      if e.unit_number then
        remember(al.hurt, e.unit_number, e)
      end
    end
  end
  local cause = event.cause
  if cause and cause.valid and cause.type:find("turret") then
    local shot = key_of(cause)
    local fired = al.fire[shot]
    if not (fired and fired.t == game.tick) and ours(cause) then
      remember(al.fire, shot, { t = game.tick, e = entry(cause) })
    end
  end
end

function M.on_died(event)
  local e = event.entity
  if not (storage.f3d.client and e and e.valid and ours(e)) or NOT_DESTROYED_ALERT[e.type] then
    return
  end
  local al = state()
  local key = key_of(e)
  remember(al.destroyed, key, { t = game.tick, e = entry(e) })
  al.attack[key] = nil
  if e.unit_number then
    al.hurt[e.unit_number] = nil
  end
end

-- Factorio's "Enemy expansion base detected" (expansion_base_built): LuaPlayer.get_alerts needs a player, so the
-- game's own event stands in, for a base on a chunk the force has charted. One entry a chunk: a base is many
-- buildings. `expansion_alerts` (perf.lua) off: none.
function M.on_base_built(event)
  local e = event.entity
  if not (storage.f3d.client and e and e.valid and perf.on("expansion_alerts")) then
    return
  end
  local own = force()
  if e.force_index == own.index then
    return
  end
  local p = e.position
  local cx, cy = math.floor(p.x / 32), math.floor(p.y / 32)
  if not map.chunk_charted(e.surface, own, cx, cy) then
    return
  end
  local al = state()
  remember(al.expansion, e.surface.index .. ":" .. cx .. "," .. cy, { t = game.tick, e = entry(e) })
  storage.f3d.al_dirty = true
end

---------------------------------------------------------------------------------------------
-- Scans

-- Factorio's warnings over machines: unplugged (no pole reaches it), no fuel, output full. No power
-- and low power aren't listed: Factorio has no alert for them, and the client draws the no-power
-- icon from `pw` (fluids_power.lua); 2.1 says no_power for a machine no pole reaches, hence the read.
-- A drill with nothing left to mine is Factorio's resources-depleted icon (J27): no alert in its bar, an icon
-- over the drill.
local STATUS_KINDS = { no_power = "no_power", not_plugged_in_electric_network = "unplugged", no_fuel = "no_fuel",
  full_output = "output_full", full_burnt_result_output = "output_full", no_minable_resources = "depleted",
  out_of_logistic_network = "no_network" }
local PASS_KINDS = { "no_ammo", "unplugged", "no_fuel", "output_full", "launch", "collector",
  "no_material", "no_robots", "depleted", "pipeline", "no_network" }
-- Factorio's "no network" icon (its prototypes' render_not_in_network_icon, too-far-from-roboport-icon.png, on by
-- default): over a logistic chest, infinity chest or rocket silo whose status is out_of_logistic_network, as the
-- player's Interface setting "Show missing logistic network icon" asks (the client's to show). `net_icons`
-- (perf.lua) off: those chests aren't read and none is listed, as before.
local NET_ICON_TYPES = { "logistic-container", "infinity-container" }
-- A pipe-type entity's share of the pass's per-tick budget (a base has many, and most need one status read).
local PIPE_COST = 0.25

local function is_stationary_network(net, pos)
  local ok_cells, cells = pcall(function() return net.cells end)
  if ok_cells and type(cells) == "table" and next(cells) ~= nil then
    for _, cell in pairs(cells) do
      if cell and cell.valid then
        local ok_m, mob = pcall(function() return cell.mobile end)
        if not (ok_m and mob) then
          local ok_r, inside = pcall(function() return cell.is_in_construction_range(pos) end)
          if ok_r and inside then
            return true
          end
        end
      end
    end
    return false
  end
  local ok_c, cell = pcall(function() return net.valid and net.find_cell_closest_to(pos) end)
  if ok_c and cell and cell.valid then
    local ok_m, mob = pcall(function() return cell.mobile end)
    return not (ok_m and mob)
  end
  return true
end

local function networks_at(e)
  local ok, nets = pcall(find_nets, e.surface, e.position, e.force)
  if not ok or not nets then
    return {}
  end
  local pos = e.position
  local out = {}
  for _, net in pairs(nets) do
    if is_stationary_network(net, pos) then
      out[#out + 1] = net
    end
  end
  return out
end

-- A ghost inside a construction area: missing the item to build it, or no robot free to.
-- Whether a network holds the item in any quality (a bare name counts normal quality alone).
local function any_quality(net, item)
  if net.get_item_count(item) > 0 then
    return true
  end
  for quality in pairs(prototypes.quality) do
    if quality ~= "normal" and net.get_item_count({ name = item, quality = quality }) > 0 then
      return true
    end
  end
  return false
end

local function check_ghost(g, found)
  local nets = networks_at(g)
  if #nets == 0 then
    return
  end
  local items = g.ghost_prototype.items_to_place_this or {}
  local item = items[1] and (items[1].name or items[1])
  local have, free = false, false
  for _, net in pairs(nets) do
    if item and net.get_item_count({ name = item, quality = g.quality.name }) > 0 then
      have = true
    end
    if net.available_construction_robots > 0 then
      free = true
    end
  end
  if item and not have then
    table.insert(found.no_material, entry(g, item))
  elseif not free then
    table.insert(found.no_robots, entry(g, item))
  end
end

-- What one entity of the pass adds; returns its cost in the per-tick budget.
local function check_entity(e, found, unit)
  local etype = e.type
  if etype == "ammo-turret" then
    local inv = cached_inv(e, defines.inventory.turret_ammo, unit)
    if inv then
      local ok, empty = pcall(inv_is_empty, inv)
      if ok and empty then
        M.counts.empty_skips = M.counts.empty_skips + 1
        table.insert(found.no_ammo, entry(e, nil, unit))
      elseif not ok and inv.is_empty() then
        table.insert(found.no_ammo, entry(e, nil, unit))
      end
    end
    return 1
  elseif etype == "entity-ghost" then
    check_ghost(e, found)
    return 4
  end
  local name = status_name(obs_cache.status(e, unit))
  local kind = name and STATUS_KINDS[name]
  if kind == "no_power" then
    kind = not obs_cache.electric_network_id(e, unit) and "unplugged" or nil
  elseif kind == "no_network" and not perf.on("net_icons") then
    kind = nil
  end
  if etype == "rocket-silo" and (name == "waiting_for_space_in_destination" or name == "not_connected_to_hub_or_pad") then
    kind = "launch"
  elseif etype == "asteroid-collector" and (name == "full_output" or name == "waiting_for_space_in_destination") then
    kind = "collector"
  end
  if kind then
    table.insert(found[kind], entry(e, name, unit))
  end
  return 1
end

-- The entity scans go through every surface chunk by chunk, a few each tick (a busy base has
-- tens of thousands of entities: one scan of them all took 145 ms in the owner's save, 10456
-- chunks), and replace the last results when a pass is complete.
local pass

local next_pass = 0

-- alerts_quiet (perf.lua): most chunks of a surface hold none of the force's machines (0.36 ms on 97% of
-- the owner's ticks went on them). A chunk the pass found none in is looked in again only every
-- EMPTY_EVERY'th pass, or once something is built, mined or changed there (tracker.listeners); a pass
-- passing over one counts it as EMPTY_COST of a chunk. And the pass steps once a tick for a force, not once per
-- client (its results only feed `al`, so module-local is fine), waiting PASS_INTERVAL after a pass
-- finishes so a big base doesn't run passes back-to-back. empty: si -> { cx * 65536 + cy -> true }.
local EMPTY_EVERY = 10
local EMPTY_COST = 0.25
local empty = {}
local passes = 0
local stepped_at = -1

-- All of these, `scans` and the train scan are of one force: that of the client whose turn it is (take_desk). Another
-- force's wait here, by its name. They were one for all clients, so on a server with two teams the second was shown
-- the first one's warnings.
local desks = {}
local desk_name

local function chunk_key(cx, cy)
  return cx * 65536 + cy
end

---------------------------------------------------------------------------------------------
-- Warnings over machines round the focus (J5, J22, J27, J28), kept in the client's state from on_tick
-- reads: storage.f3d.al_near = {si, x0, y0, x1, y1 (the square fluids_power read, 1/256 tiles), and per
-- kind its field (NEAR) = {unit -> entity}}; al_spots, [{x, y, t, r}]: where something was built or
-- removed, or the character moved items, since (from events and commands), looked at again once the
-- tick is past t, r tiles round (nil: the widest pole's reach).

-- The kinds read round the focus, by their field in al_near (u: J5's, as saves have it).
local NEAR = { unplugged = "u", no_fuel = "f", no_ammo = "a", depleted = "d" }
-- What their entries say after the entity (as the pass's: its status, or nothing for a turret).
local NEAR_EXTRA = { no_fuel = "no_fuel", depleted = "no_minable_resources" }

-- Spots looked at again a tick, at most (a drag of poles or inserters makes one each).
local SPOTS_PER_TICK = 8
local SPOTS_MAX = 64
-- Burners and turrets built or removed: themselves read again (tiles round them).
local STATUS_SPOT = 2
-- Items moved by the character: the buildings in its reach read again these ticks after, and this much
-- further than its reach (the reach is measured to a building's edge, the read finds it by its box).
local HAND_LOOKS = { 2, 20 }
local HAND_SLACK = 3
-- An `al` sent for a change waits at least this long after the last one.
local CHANGE_GAP = 6
local spot_reach
local spot_types

-- How far round a pole built or removed its supply can have reached a machine: the widest supply
-- area of any pole (a substation's 9 tiles), with room for quality's wider ones and the machine's
-- own half width. From prototypes alone, once.
local function reach()
  if not spot_reach then
    local widest = 9
    for _, proto in pairs(prototypes.entity) do
      if proto.type == "electric-pole" then
        local ok, d = pcall(proto_get_supply_area, proto)
        if not (ok and type(d) == "number") then
          ok, d = pcall(proto_supply_area, proto)
        end
        if ok and type(d) == "number" and d > widest then
          widest = d
        end
      end
    end
    spot_reach = widest + 10
  end
  return spot_reach
end

-- "power" for a pole or an electric machine (the machines round it read again), "status" for a turret
-- or burner no electric type covers (itself read again), nil for anything else.
local function is_spot_type(t)
  if not spot_types then
    spot_types = { ["electric-pole"] = "power" }
    for _, et in pairs(registry.electric_types()) do
      spot_types[et] = "power"
    end
    for _, et in ipairs(fluids_power.status_types()) do
      spot_types[et] = spot_types[et] or "status"
    end
  end
  return spot_types[t]
end

-- Every type a spot reads: the electric ones and the turrets and burners besides (from prototypes).
local look_types
local function spot_look_types()
  if not look_types then
    look_types = {}
    for _, et in pairs(registry.electric_types()) do
      look_types[#look_types + 1] = et
    end
    for _, et in ipairs(fluids_power.status_types()) do
      look_types[#look_types + 1] = et
    end
  end
  return look_types
end

local function inside_near(near, si, x, y)
  return si == near.si and x >= near.x0 and x <= near.x1 and y >= near.y0 and y <= near.y1
end

local function near_on(kind)
  return kind == "unplugged" or perf.on("status_near")
end

local function same_units(a, b)
  for unit in pairs(a) do
    if not b[unit] then
      return false
    end
  end
  for unit in pairs(b) do
    if not a[unit] then
      return false
    end
  end
  return true
end

-- fluids_power's read: the force's warned machines in the focus square, replacing the last.
fluids_power.listeners[#fluids_power.listeners + 1] = function(si, f, r, unplugged, warn)
  local s = storage.f3d
  local findex = own_index()
  local old = s.al_near
  local new = { si = si, x0 = world.fixed(f.x - r), y0 = world.fixed(f.y - r), x1 = world.fixed(f.x + r),
    y1 = world.fixed(f.y + r) }
  local changed = not (old ~= nil and old.si == si)
  for kind, field in pairs(NEAR) do
    local set = {}
    local list = kind == "unplugged" and unplugged or (near_on(kind) and warn and warn[kind]) or {}
    for _, e in ipairs(list) do
      if obs_cache.valid(e) and e.unit_number and e.force_index == findex then
        set[e.unit_number] = e
      end
    end
    new[field] = set
    if not changed and not same_units(old[field] or {}, set) then
      changed = true
    end
  end
  s.al_near = new
  if changed then
    s.al_dirty = true
  end
end

local function add_spot(x, y, t, r)
  local s = storage.f3d
  s.al_spots = s.al_spots or {}
  if #s.al_spots < SPOTS_MAX then
    s.al_spots[#s.al_spots + 1] = { x = x, y = y, t = t, r = r }
  end
end

tracker.listeners[#tracker.listeners + 1] = function(entity)
  if not (entity and entity.valid) then
    return
  end
  local p = entity.position
  local si, k = entity.surface.index, chunk_key(math.floor(p.x / 32), math.floor(p.y / 32))
  if empty[si] then
    empty[si][k] = nil
  end
  for _, d in pairs(desks) do
    if d.empty[si] then
      d.empty[si][k] = nil
    end
  end
  local near = storage.f3d.al_near
  if near and near.si == entity.surface.index and perf.on("pipe_alerts")
      and (pipelines.SET[entity.type] or entity.type == "pump" or entity.type == "offshore-pump") then
    local s = storage.f3d
    s.al_pspots = s.al_pspots or {}
    if #s.al_pspots < SPOTS_MAX then
      s.al_pspots[#s.al_pspots + 1] = { x = p.x, y = p.y, t = game.tick }
    end
  end
  local kind = near and near.si == entity.surface.index and is_spot_type(entity.type)
  if kind == "status" then
    if perf.on("status_near") then
      add_spot(p.x, p.y, game.tick, STATUS_SPOT)
    end
  elseif kind then
    add_spot(p.x, p.y, game.tick)
  end
end

-- The character put items into or took them out of a building (session.lua, after take, put, move, xfer,
-- fast and drop): the turrets' ammo and the burners' fuel in its reach are looked at again soon.
function M.items_moved()
  local s = storage.f3d
  local near = s and s.al_near
  local c = puppet.get()
  if not (near and c and c.valid and c.surface.index == near.si and perf.on("status_near")) then
    return
  end
  local p = c.position
  local r = (c.reach_distance or 10) + HAND_SLACK
  for _, after in ipairs(HAND_LOOKS) do
    add_spot(p.x, p.y, game.tick + after - 1, r)
  end
end

-- Which near kind an entity is now (nil: none). A turret by its ammo inventory, as the pass reads it.
local function near_kind(e, unit)
  if e.type == "ammo-turret" then
    local inv = cached_inv(e, defines.inventory.turret_ammo, unit)
    if not inv then
      return nil
    end
    local ok, empty = pcall(inv_is_empty, inv)
    if ok then
      if empty then
        M.counts.empty_skips = M.counts.empty_skips + 1
        return "no_ammo"
      end
      return nil
    end
    return inv.is_empty() and "no_ammo" or nil
  end
  local status = obs_cache.status(e, unit)
  local name = status_name(status)
  if name == "no_fuel" then
    return "no_fuel"
  elseif name == "no_minable_resources" then
    return "depleted"
  elseif fluids_power.power_state(e, status, unit) == 2 then
    return "unplugged"
  end
  return nil
end

-- Reads the machines round the spots again once their tick is past (a machine built out of every
-- pole's reach says so then, one a new pole reaches has its network at once, a burner given fuel
-- loses its icon). Spots not due yet wait; at most SPOTS_PER_TICK are read a tick.
local function look_at_spots()
  local s = storage.f3d
  local spots, near = s.al_spots, s.al_near
  if not spots then
    return
  end
  if not near then
    s.al_spots = nil
    return
  end
  local surface = game.get_surface(near.si)
  local types = spot_look_types()
  if #types == 0 then
    s.al_spots = nil
    return
  end
  for _, field in pairs(NEAR) do
    near[field] = near[field] or {}  -- (a save from J5 has only u)
  end
  local spot_cap = SPOTS_PER_TICK
  if perf.on("gc_lean") then
    local left = budget.left()
    if left <= 0 then
      M.counts.budget_yields = M.counts.budget_yields + 1
      return
    end
    spot_cap = math.min(SPOTS_PER_TICK, math.max(1, math.floor(left / 4)))
  end
  local f = force()
  local done, changed = 0, false
  local rest = {}
  for _, spot in ipairs(spots) do
    if done < spot_cap and spot.t < game.tick then
      done = done + 1
      if surface and surface.valid then
        local d = spot.r or reach()
        M.counts.spot_scans = M.counts.spot_scans + 1
        local found = surface.find_entities_filtered({ area = { { spot.x - d, spot.y - d }, { spot.x + d, spot.y + d } },
          type = types, force = f })
        for _, e in pairs(found) do
          local unit = e.unit_number
          local px, py = obs_cache.pos_xy(e, unit)
          if unit and inside_near(near, near.si, world.fixed(px), world.fixed(py)) then
            local now = near_kind(e, unit)
            for kind, field in pairs(NEAR) do
              if near_on(kind) then
                local want = now == kind and e or nil
                if (near[field][unit] ~= nil) ~= (want ~= nil) then
                  near[field][unit] = want
                  changed = true
                end
              end
            end
          end
        end
      end
    else
      rest[#rest + 1] = spot
    end
  end
  if done == 0 then
    return
  end
  for _, field in pairs(NEAR) do
    for unit, e in pairs(near[field]) do
      if not obs_cache.valid(e) then -- mined or destroyed: its icon goes now
        near[field][unit] = nil
        changed = true
      end
    end
  end
  s.al_spots = #rest > 0 and rest or nil
  if changed then
    s.al_dirty = true
  end
end

-- Pipe spots (L11): the pipelines round a pipe-type entity or pump built, removed or turned are read the tick
-- after (2.1 joins or splits the segments then), at most SPOTS_PER_TICK spots a tick; an overextended
-- segment's entity (pipelines.spot) goes into storage.f3d.al_pipe, unit -> entity, and those listed that a
-- change has mended come out.
local PIPE_SPOT_REACH = 1.5

local function look_at_pipe_spots()
  local s = storage.f3d
  local spots, near = s.al_pspots, s.al_near
  if not spots then
    return
  end
  local surface = near and game.get_surface(near.si)
  if not (surface and surface.valid and perf.on("pipe_alerts")) then
    s.al_pspots = nil
    return
  end
  local spot_cap = SPOTS_PER_TICK
  if perf.on("gc_lean") then
    local left = budget.left()
    if left <= 0 then
      M.counts.budget_yields = M.counts.budget_yields + 1
      return
    end
    spot_cap = math.min(SPOTS_PER_TICK, math.max(1, math.floor(left / 4)))
  end
  local types = pipelines.types()
  local f = force()
  local done, changed = 0, false
  local rest = {}
  s.al_pipe = s.al_pipe or {}
  local segs = {}
  for _, spot in ipairs(spots) do
    if done < spot_cap and spot.t < game.tick then
      done = done + 1
      local d = PIPE_SPOT_REACH
      if #types > 0 then
        M.counts.spot_scans = M.counts.spot_scans + 1
      end
      local found = #types > 0 and surface.find_entities_filtered({ area = { { spot.x - d, spot.y - d }, { spot.x + d, spot.y + d } },
        type = types, force = f }) or {}
      for _, e in pairs(found) do
        if pipelines.overextended(e) then
          local seg = pipelines.segment(e)
          if seg and not segs[seg] then
            segs[seg] = true
            local w = pipelines.spot(e)
            if w.unit_number and s.al_pipe[w.unit_number] == nil then
              s.al_pipe[w.unit_number] = w
              changed = true
            end
          end
        end
      end
    else
      rest[#rest + 1] = spot
    end
  end
  if done == 0 then
    return
  end
  for unit, e in pairs(s.al_pipe) do
    if not (e.valid and pipelines.overextended(e)) then
      s.al_pipe[unit] = nil
      changed = true
    end
  end
  s.al_pspots = #rest > 0 and rest or nil
  if changed then
    s.al_dirty = true
  end
end

local function add_pipeline_entry(out, segs, e, rec, make)
  if e and e.valid and pipelines.overextended(e) then
    local seg = pipelines.segment(e)
    if seg and not segs[seg] then
      segs[seg] = true
      out[#out + 1] = rec or (make or entry)(e, "pipeline_overextended")
    end
  end
end

-- The overextended pipelines: the pass's and the spots' entities still overextended, one a segment.
local function pipeline_list(make)
  if not perf.on("pipe_alerts") then
    return {}
  end
  local out, segs = {}, {}
  local s = storage.f3d
  for _, e in pairs(s.al_pipe or {}) do
    add_pipeline_entry(out, segs, e, nil, make)
  end
  for _, rec in ipairs(scans.pipeline or {}) do
    add_pipeline_entry(out, segs, subjects[rec], rec)
  end
  return out
end

local function start_pass()
  passes = passes + 1
  next_pass = game.tick + PASS_INTERVAL * rate.factor("al")
  if perf.on("gc_lean") then
    prune_inv_cache()
  end
  local list = {}
  for _, surface in pairs(game.surfaces) do
    list[#list + 1] = surface.index
  end
  local found = {}
  for _, k in ipairs(PASS_KINDS) do
    found[k] = {}
  end
  local pass_types = types(PASS_TYPES)
  if perf.on("net_icons") then
    for _, t in ipairs(types(NET_ICON_TYPES)) do
      pass_types[#pass_types + 1] = t
    end
  end
  if perf.on("pipe_alerts") then
    for _, t in ipairs(pipelines.types()) do
      pass_types[#pass_types + 1] = t
    end
  end
  pass = { surfaces = list, i = 1, iter = nil, found = found, seen = {}, types = pass_types, ghosts = 0, segs = {} }
end

-- One entity of the pass (not seen yet this pass): what it costs.
local function pass_entity(e, f)
  local u = e.unit_number
  local key = u or key_of(e)
  if pass.seen[key] then
    return 0
  end
  pass.seen[key] = true
  if pipelines.SET[e.type] then
    if pipelines.overextended(e) then
      local seg = pipelines.segment(e)
      if seg and not pass.segs[seg] then
        pass.segs[seg] = true
        table.insert(pass.found.pipeline, entry(pipelines.spot(e), "pipeline_overextended"))
      end
    end
    return PIPE_COST
  elseif e.type == "entity-ghost" then
    pass.ghosts = pass.ghosts + 1
    if pass.ghosts <= GHOSTS_MAX then
      return check_entity(e, pass.found, u)
    end
    return 0
  end
  return check_entity(e, pass.found, u)
end

local function step_pass(now)
  if not pass then
    if not now and game.tick < next_pass then
      return
    end
    start_pass()
  end
  local chunk_cap, entity_cap = CHUNKS_PER_TICK, ENTITIES_PER_TICK
  if not now and perf.on("gc_lean") then
    local left = budget.left()
    if left <= 0 then
      M.counts.budget_yields = M.counts.budget_yields + 1
      return
    end
    chunk_cap = math.min(CHUNKS_PER_TICK, math.max(1, math.floor(left)))
    entity_cap = math.min(ENTITIES_PER_TICK, math.max(1, math.floor(left)))
  end
  local f = force()
  local chunks, cost = 0, 0
  local quiet = perf.on("alerts_quiet")
  local recheck = passes % EMPTY_EVERY == 0
  local inside = perf.on("alerts_topk")
  while chunks < chunk_cap and cost < entity_cap do
    -- (alerts_topk) A chunk's entities left from the last tick first: a chunk dense with machines or pipes was
    -- read whole in one tick (35-50 ms on the megabase).
    local left = pass.left
    if left then
      local surface = game.get_surface(left.si)
      if not (surface and surface.valid) then
        pass.left = nil
      else
        local f_at = left.at
        while f_at <= #left.found and cost < entity_cap do
          local e = left.found[f_at]
          f_at = f_at + 1
          if obs_cache.valid(e) then
            cost = cost + pass_entity(e, f)
          end
        end
        left.at = f_at
        if f_at > #left.found then
          pass.left = nil
        end
      end
      goto continue
    end
    do
    local si = pass.surfaces[pass.i]
    if not si then
      for k, v in pairs(pass.found) do
        scans[k] = v
      end
      pass = nil
      if quiet then
        next_pass = game.tick + PASS_INTERVAL * rate.factor("al")
      end
      return
    end
    local surface = game.get_surface(si)
    local chunk = nil
    if surface and surface.valid then
      pass.iter = pass.iter or surface.get_chunks()
      chunk = pass.iter()
    end
    local es = quiet and empty[si]
    local ckey = quiet and chunk and chunk_key(chunk.x, chunk.y)
    if not chunk then
      pass.i, pass.iter = pass.i + 1, nil
    elseif ckey and es and es[ckey] and not recheck then
      chunks = chunks + EMPTY_COST
    else
      chunks = chunks + 1
      M.counts.chunk_scans = M.counts.chunk_scans + 1
      local found = surface.find_entities_filtered({ area = chunk.area, force = f, type = pass.types })
      if ckey then
        if #found == 0 then
          if not es then
            es = {}
            empty[si] = es
          end
          es[ckey] = true
        elseif es then
          es[ckey] = nil
        end
      end
      if inside then
        pass.left = { si = si, found = found, at = 1 }
      else
        for _, e in pairs(found) do
          cost = cost + pass_entity(e, f)
        end
      end
    end
    end
    ::continue::
  end
end

local function repair_item_names()
  if not repair_items then
    repair_items = {}
    for name, item in pairs(prototypes.item) do
      if item.type == "repair-tool" then
        repair_items[#repair_items + 1] = name
      end
    end
  end
  return repair_items
end

-- Whether a network is roboports' and not a personal roboport's, from one of its cells: a network's cells are all one or
-- the other. `net.cells` makes an object for every roboport (a base's network: hundreds, 0.4 ms a building asked).
local function roboports_network(net, pos)
  local cell = net.find_cell_closest_to(pos)
  return not (cell and cell.valid and cell.mobile)
end

-- Whether any network of the force could leave a damaged building without a repair pack: one that holds none and
-- isn't only personal roboports. With none, the scan has nothing to list, and it
-- needn't ask for each building's networks (60 ms in one tick at a wall under attack, 500 walls hurt).
local function lacking_network(packs)
  for _, nets in pairs(force().logistic_networks or {}) do
    for _, net in pairs(nets) do
      local lacks = true
      for _, p in ipairs(packs) do
        if any_quality(net, p) then
          lacks = false
          break
        end
      end
      if lacks and roboports_network(net, { x = 0, y = 0 }) then
        return true
      end
    end
  end
  return false
end

-- Damaged buildings in a construction area with no repair packs anywhere in its networks. One building's networks
-- cost some 0.1 ms to ask, and a wall under attack has hundreds hurt: a pass over them is spread over ticks, at most
-- REPAIR_ASKS asked a tick (500 walls within a second), and its list shown when it ends. A pass that asks for none
-- (every network has a pack) or for no more than a tick's worth ends the tick it starts. It is kept in storage: it
-- forgets repaired entities there, on the same ticks for every peer.
local REPAIR_ASKS = 10
local ASK_COST = 10  -- in looks at an entity's health, what a tick's budget counts

local function start_repair()
  local al = state()
  al.repair = al.repair or {}
  if al.repair[desk_name] then
    return
  end
  local list = {}
  for unit in pairs(al.hurt) do
    list[#list + 1] = unit
  end
  al.repair[desk_name] = { list = list, i = 1, out = {},
    lacking = #list > 0 and lacking_network(repair_item_names()) }
end

local function step_repair(budget)
  local al = state()
  local job = al.repair and al.repair[desk_name]
  if not job or job.t == game.tick then
    return
  end
  job.t = game.tick
  local packs = repair_item_names()
  local own = own_index()
  local list, i = job.list, job.i
  while i <= #list and budget > 0 do
    local unit = list[i]
    i = i + 1
    budget = budget - 1
    local e = al.hurt[unit]  -- (nil: died since the pass began)
    if e then
      local ratio = e.valid and e.get_health_ratio()
      if not ratio or ratio >= 1 then
        al.hurt[unit] = nil
      elseif job.lacking or e.force_index ~= own then
        budget = budget - (ASK_COST - 1)
        -- (The search gives the networks whose construction area holds it; a personal roboport's don't count.)
        local pos = e.position
        local any, have = false, false
        for _, net in pairs(find_nets(e.surface, pos, e.force)) do
          if roboports_network(net, pos) then
            any = true
            for _, p in ipairs(packs) do
              if any_quality(net, p) then
                have = true
                break
              end
            end
          end
          if have then
            break
          end
        end
        if any and not have then
          job.out[#job.out + 1] = entry(e)
        end
      end
    end
  end
  job.i = i
  if i > #list then
    scans.no_repair = job.out
    al.repair[desk_name] = nil
  end
end

-- The whole pass at once (M.current: /c and live_check).
local function scan_repair_now()
  local al = state()
  if al.repair then
    al.repair[desk_name] = nil
  end
  start_repair()
  step_repair(math.huge)
end

local function loco_out_of_fuel(loco)
  if not (loco and loco.valid) then
    return false
  end
  local burner = loco.burner
  if not burner then
    return false
  end
  if burner.remaining_burning_fuel > 0 then
    return false
  end
  local inv = burner.inventory
  if inv then
    local ok, empty = pcall(inv_is_empty, inv)
    if (ok and not empty) or (not ok and not inv.is_empty()) then
      return false
    end
  end
  return true
end

local function check_train(train, fuel, path, dest_full)
  for _, list in pairs({ train.locomotives.front_movers or {}, train.locomotives.back_movers or {} }) do
    for _, loco in pairs(list) do
      if loco_out_of_fuel(loco) then
        fuel[#fuel + 1] = entry(loco, train.id)
      end
    end
  end
  local front = train.front_stock
  if front and front.valid then
    if train.state == defines.train_state.no_path then
      path[#path + 1] = entry(front, train.id)
    elseif train.state == defines.train_state.destination_full then
      dest_full[#dest_full + 1] = entry(front, train.id)
    end
  end
end

local function scan_trains_all()
  local fuel, path, dest_full = {}, {}, {}
  local trains = game.train_manager.get_trains({ force = force() })
  for _, train in pairs(trains) do
    check_train(train, fuel, path, dest_full)
  end
  scans.train_fuel = fuel
  scans.train_path = path
  scans.train_dest_full = dest_full
end

-- map_trains_slice (perf.lua): the trains' scan takes the list at its turn and reads TRAINS_PER_TICK of them a
-- tick (once a tick for every client, as the pass), the last scan's lists kept until it ends. Module-local, as
-- the other scans: it only feeds `al`.
local TRAINS_PER_TICK = 40
local train_scan = nil
local train_scan_at = -1

local function scan_trains()
  if not perf.on("map_trains_slice") then
    train_scan = nil
    return scan_trains_all()
  end
  if not train_scan then
    train_scan = { list = game.train_manager.get_trains({ force = force() }), i = 1, fuel = {}, path = {}, dest_full = {} }
  end
end

local function step_train_scan(t)
  local job = train_scan
  if not job or train_scan_at == t then
    return
  end
  local cap = TRAINS_PER_TICK
  local acct = perf.on("budget_account")
  if acct then
    local left = budget.left()
    if left <= 0 then
      M.counts.budget_yields = M.counts.budget_yields + 1
      return
    end
    cap = math.min(TRAINS_PER_TICK, math.max(1, math.floor(left)))
  end
  train_scan_at = t
  local list, i = job.list, job.i
  local last = math.min(#list, i + cap - 1)
  while i <= last do
    local train = list[i]
    if train.valid then
      check_train(train, job.fuel, job.path, job.dest_full)
    end
    i = i + 1
  end
  job.i = i
  if i > #list then
    scans.train_fuel = job.fuel
    scans.train_path = job.path
    scans.train_dest_full = job.dest_full
    train_scan = nil
  end
end

-- Three of Factorio's alerts nothing else tells a mod of (no status, no event): unclaimed cargo, a platform that
-- can't place a tile, fluids mixed. LuaPlayer.get_alerts has them for a player, so only where the character is a
-- player's (puppet.owner). `owner_alerts` (perf.lua) off: none.
local OWNER_KINDS = { unclaimed = "unclaimed_cargo", platform_tiles = "platform_tile_building_blocked",
  fluid_mixing = "fluid_mixing" }

local function scan_owner()
  local owner = perf.on("owner_alerts") and puppet.owner()
  for kind, alert_name in pairs(OWNER_KINDS) do
    local out = {}
    local id = owner and defines.alert_type[alert_name]
    for si, by_type in pairs(id and owner.get_alerts({ type = id }) or {}) do
      for _, list in pairs(by_type) do
        for _, alert in pairs(list) do
          local target = alert.target
          if target and target.valid then
            out[#out + 1] = entry(target)
          elseif alert.position then
            out[#out + 1] = { world.fixed(alert.position.x), world.fixed(alert.position.y), si,
              alert.prototype and alert.prototype.name or "", 0 }
          end
        end
      end
    end
    scans[kind] = out
  end
end

local function scan_platforms()
  scan_owner()
  local path, storage_full = {}, {}
  local ok, platforms = pcall(force_platforms, force())
  for _, p in pairs(ok and platforms or {}) do
    local hub = p.valid and p.hub
    if hub and hub.valid then
      if p.state == defines.space_platform_state.no_path then
        path[#path + 1] = entry(hub, p.name)
      end
      local inv = cached_inv(hub, defines.inventory.hub_main)
      if inv then
        local okf, full = pcall(inv_is_full, inv)
        if (okf and full) or (not okf and inv.is_full()) then
          storage_full[#storage_full + 1] = entry(hub, p.name)
        end
      end
    end
  end
  scans.platform_path = path
  scans.platform_storage = storage_full
end

local robot_stack
local function robot_stack_size()
  if not robot_stack then
    local best = 50
    for _, name in ipairs({ "logistic-robot", "construction-robot" }) do
      local ok, s = pcall(item_stack_size, name)
      if ok and type(s) == "number" and s > 0 then
        best = math.max(best, s)
      end
    end
    robot_stack = best
  end
  return robot_stack
end

local function scan_logistics(now)
  if not now and perf.on("gc_lean") and budget.left() <= 0 then
    M.counts.budget_yields = M.counts.budget_yields + 1
    return
  end
  local no_storage, no_roboport = {}, {}
  local ok_nets, by_surface = pcall(force_lnets, force())
  if not ok_nets or type(by_surface) ~= "table" then
    scans.no_storage = no_storage
    scans.no_roboport_storage = no_roboport
    return
  end
  local ok_c, chest_inv_id = pcall(define_inv, "chest")
  if not ok_c then
    chest_inv_id = nil
  end
  local ok_r, robot_inv_id = pcall(define_inv, "roboport_robot")
  if not ok_r then
    robot_inv_id = nil
  end
  local stack_size = robot_stack_size()
  for _, nets in pairs(by_surface) do
    if type(nets) == "table" then
      for _, net in pairs(nets) do
        if net and net.valid then
          -- Active providers waiting for storage when every storage chest is full (or none exist).
          local ok_ap, active = pcall(net_active_providers, net)
          if ok_ap and type(active) == "table" and #active > 0 and chest_inv_id then
            local waiting = nil
            for _, ap in pairs(active) do
              if ap and ap.valid then
                local inv = cached_inv(ap, chest_inv_id)
                if inv then
                  local oke, empty_inv = pcall(inv_is_empty, inv)
                  if (oke and not empty_inv) or (not oke and not inv.is_empty()) then
                    waiting = ap
                    break
                  end
                end
              end
            end
            if waiting then
              local ok_st, storages = pcall(net_storages, net)
              if ok_st and type(storages) == "table" then
                local room = false
                for _, st in pairs(storages) do
                  if st and st.valid then
                    local inv = cached_inv(st, chest_inv_id)
                    if inv then
                      local okf, full = pcall(inv_is_full, inv)
                      if not (okf and full) then
                        room = true
                        break
                      end
                    end
                  end
                end
                if not room then
                  no_storage[#no_storage + 1] = entry(waiting)
                end
              end
            end
          end

          -- Robots exist and every stationary roboport has zero free robot slots while robots exceed capacity or docked count.
          local ok_lr, all_log = pcall(net_all_log, net)
          local ok_cr, all_con = pcall(net_all_con, net)
          local all_robots = (ok_lr and type(all_log) == "number" and all_log or 0)
            + (ok_cr and type(all_con) == "number" and all_con or 0)
          if all_robots > 0 and robot_inv_id then
            local ok_cells, cells = pcall(net_cells, net)
            if ok_cells and type(cells) == "table" then
              local first_owner = nil
              local any_free = false
              local total_capacity = 0
              local docked = 0
              for _, cell in pairs(cells) do
                if cell and cell.valid then
                  local ok_m, mob = pcall(cell_mobile, cell)
                  if not (ok_m and mob) then
                    local ok_o, owner = pcall(cell_owner, cell)
                    if ok_o and owner and owner.valid then
                      first_owner = first_owner or owner
                      local inv = cached_inv(owner, robot_inv_id)
                      if inv then
                        local ok_len, slots = pcall(inv_len, inv)
                        if ok_len and type(slots) == "number" and slots > 0 then
                          total_capacity = total_capacity + slots * stack_size
                        end
                        local ok_es, empty_stacks = pcall(inv_empty_stacks, inv)
                        if ok_es and type(empty_stacks) == "number" then
                          if empty_stacks > 0 then
                            any_free = true
                            break
                          end
                        else
                          local ok_f, full = pcall(inv_is_full, inv)
                          if ok_f and not full then
                            any_free = true
                            break
                          end
                        end
                        local ok_gc, contents = pcall(inv_contents, inv)
                        if ok_gc and type(contents) == "table" then
                          for _, it in pairs(contents) do
                            docked = docked + (it.count or 0)
                          end
                        end
                      end
                    end
                  end
                end
              end
              if first_owner and not any_free and (all_robots > total_capacity or all_robots > docked) then
                no_roboport[#no_roboport + 1] = entry(first_owner)
              end
            end
          end
        end
      end
    end
  end
  scans.no_storage = no_storage
  scans.no_roboport_storage = no_roboport
end

local function scan_logistics_tick()
  scan_logistics(false)
end

local function scan_logistics_now()
  scan_logistics(true)
end

local SCANS = { start_repair, scan_trains, scan_platforms, scan_logistics_tick }
local SCANS_NOW = { scan_repair_now, scan_trains_all, scan_platforms, scan_logistics_now }

---------------------------------------------------------------------------------------------

-- The order of Factorio's alert bar, then the machine warnings.
local ORDER = { "destroyed", "attack", "fire", "no_ammo", "custom", "no_material", "no_robots", "no_repair", "no_storage",
  "train_fuel", "train_path", "train_dest_full", "platform_path", "platform_storage", "collector", "no_roboport_storage", "launch",
  "pipeline", "expansion", "unclaimed", "platform_tiles", "fluid_mixing", "unplugged", "no_fuel", "output_full", "depleted", "no_network" }

local function from_events(al, kind)
  local list = {}
  for key, rec in pairs(al[kind]) do
    if game.tick - rec.t > LIFETIME[kind] then
      al[kind][key] = nil
    else
      list[#list + 1] = rec.e
    end
  end
  return list
end

-- The programmable speakers' alerts: [x, y, surface index, name, unit, message, icon, on the map 0/1].
local function custom_list()
  local out = {}
  for _, unit in ipairs(speakers.units()) do
    out[#out + 1] = speakers.alert_entry(unit)
  end
  for _, rec in ipairs(mod_alerts.list()) do
    out[#out + 1] = rec
  end
  return out
end

-- Of a speaker alerts' list as picked, what fits beside the other kinds in one datagram: messages are long (200 bytes,
-- and up to six for a character that isn't ASCII).
local CUSTOM_BYTES = 9000

local function custom_shown(shown)
  local out, bytes = {}, 0
  for i, rec in ipairs(shown) do
    bytes = bytes + 120 + 3 * #mod_alerts.text(rec[6])
    if i > 1 and bytes > CUSTOM_BYTES then
      break
    end
    out[i] = rec
  end
  return out
end

-- A near kind's machines: the pass's outside the focus square, the last read's inside it.
local function near_list(kind)
  local list = scans[kind] and still_there(scans[kind]) or {}
  local near = storage.f3d.al_near
  if not (near and near_on(kind)) then
    return list
  end
  local out = {}
  for _, rec in ipairs(list) do
    if not inside_near(near, rec[3], rec[1], rec[2]) then
      out[#out + 1] = rec
    end
  end
  for unit, e in pairs(near[NEAR[kind]] or {}) do
    if obs_cache.valid(e) then
      if kind == "unplugged" then
        out[#out + 1] = entry(e, status_name(obs_cache.status(e, unit)), unit)
      else
        out[#out + 1] = entry(e, NEAR_EXTRA[kind], unit)
      end
    end
  end
  return out
end

local sort_si, sort_fx, sort_fy = 0, 0, 0
local function cmp_alert_entry(a, b)
  if (a[3] == sort_si) ~= (b[3] == sort_si) then
    return a[3] == sort_si
  end
  local da = (a[1] - sort_fx) ^ 2 + (a[2] - sort_fy) ^ 2
  local db = (b[1] - sort_fx) ^ 2 + (b[2] - sort_fy) ^ 2
  if da ~= db then
    return da < db
  end
  return a[5] < b[5]
end

local function message_sorted()
  local al = state()
  local here = puppet.get()
  local si = here and here.surface.index or 0
  local l = {}
  for _, kind in ipairs(ORDER) do
    local list
    if LIFETIME[kind] then
      list = from_events(al, kind)
    elseif kind == "custom" then
      list = custom_list()
    elseif kind == "pipeline" then
      list = pipeline_list()
    elseif NEAR[kind] then
      list = near_list(kind)
    else
      list = scans[kind] and still_there(scans[kind])
    end
    if list and #list > 0 then
      -- The character's surface first, nearest the camera first (only PER_KIND are listed, and
      -- the client draws icons over those).
      local f = storage.f3d.focus
      sort_si, sort_fx, sort_fy = si, world.fixed(f.x), world.fixed(f.y)
      table.sort(list, cmp_alert_entry)
      local shown = {}
      for i = 1, math.min(#list, PER_KIND) do
        shown[i] = list[i]
      end
      if kind == "custom" then
        shown = custom_shown(shown)
      end
      l[#l + 1] = { kind, #list, shown }
    end
  end
  return { t = "al", l = l }
end


-- alerts_topk (perf.lua): a kind's PER_KIND nearest in one pass over its list, with the entries gone left out
-- and counted out, in message_sorted's order (the character's surface first, then nearest the focus, then by unit
-- number). On the megabase the sort of every list, a closure a call, took 51-103 ms once a second.
local function before(on, d, u, on2, d2, u2)
  if on ~= on2 then
    return on < on2
  end
  if d ~= d2 then
    return d < d2
  end
  return u < u2
end

-- {count, shown}: `list`'s entries (still there when `check`; outside `near`'s square when given) counted, the
-- nearest `k` (PER_KIND) of them in order, kept in a sorted array. A scan's list comes chunk by chunk, so on the
-- megabase nearly every entry beat the last kept one in list order (57 ms for 16,301 entries, a k-shift each):
-- the list is visited in a fixed stride order instead (a step coprime with its length), which leaves about
-- k * ln(n / k) entries to insert, and the rest are turned away by an inline comparison. (A heap of closures took
-- 49 ms, table.sort of the distances 34-38 ms, a quickselect 22-45 ms in Factorio's Lua: function calls cost.)
local STRIDES = { 7919, 7907, 7901, 7883, 7877 }

local function stride_for(n)
  for _, p in ipairs(STRIDES) do
    if n % p ~= 0 then
      return p % n
    end
  end
  return 1
end

local function pick(list, si, fx, fy, check, near, k)
  k = k or PER_KIND
  local shown, ons, ds, us = {}, {}, {}, {}
  local n, count = 0, 0
  local len = #list
  local step = len > 0 and stride_for(len) or 1
  if step == 0 then
    step = 1
  end
  local at = 0
  for _ = 1, len do
    local rec = list[at + 1]
    at = (at + step) % len
    local keep = true
    if check then
      local e = subjects[rec]
      keep = e == nil or e.valid
    end
    if keep and near and inside_near(near, rec[3], rec[1], rec[2]) then
      keep = false
    end
    if keep then
      count = count + 1
      local on = rec[3] == si and 0 or 1
      local dx, dy = rec[1] - fx, rec[2] - fy
      local d = dx * dx + dy * dy
      -- (Full: turned away unless it beats the last kept one, compared inline.)
      local last_on = ons[n]
      if n < k or on < last_on or (on == last_on and (d < ds[n] or (d == ds[n] and rec[5] < us[n]))) then
        local u = rec[5]
        local j = n < k and n + 1 or n
        if n < k then
          n = n + 1
        end
        while j > 1 and before(on, d, u, ons[j - 1], ds[j - 1], us[j - 1]) do
          shown[j], ons[j], ds[j], us[j] = shown[j - 1], ons[j - 1], ds[j - 1], us[j - 1]
          j = j - 1
        end
        shown[j], ons[j], ds[j], us[j] = rec, on, d, u
      end
    end
  end
  return count, shown
end

-- pick with `check` for a long list, checking only the nearest: on the megabase `valid` on 16,301 machines was
-- 43 ms of 46. The nearest PER_KIND + SPARE are picked unchecked, then checked; when fewer than PER_KIND of them are
-- there and the list has more, the whole list is checked (pick). The count leaves out the gone it found; others gone
-- since the scan are counted until the next scan replaces the list.
local SPARE = 16

local function pick_lazy(list, si, fx, fy, near)
  local count, cands = pick(list, si, fx, fy, false, near, PER_KIND + SPARE)
  local shown, gone = {}, 0
  for _, rec in ipairs(cands) do
    local e = subjects[rec]
    if e ~= nil and not e.valid then
      gone = gone + 1
    elseif #shown < PER_KIND then
      shown[#shown + 1] = rec
    end
  end
  if #shown < PER_KIND and count - gone > #shown then
    return pick(list, si, fx, fy, true, near)
  end
  return count - gone, shown
end

-- A client's picks of the scans' long lists (client state -> kind -> {list, si, fx, fy, near box, count, shown}),
-- kept while the list (a new one each scan), the focus, the surface and the near square are the same and every
-- shown entity is still there. Weak keys: a client's state that went takes its picks along. Only what is sent.
-- With obs_share on, picks tolerate < 16-tile focus movement (`PICK_MOVE_THRESH`) and share across clients on the same tick.
local PICK_MOVE_THRESH = 16 * 256
local picks = setmetatable({}, { __mode = "k" })
local shared_picks = {}

local function same_near(a, b)
  if a == nil or b == nil then
    return a == b
  end
  return a.si == b.si and a.x0 == b.x0 and a.y0 == b.y0 and a.x1 == b.x1 and a.y1 == b.y1
end

local function shown_there(shown)
  for _, rec in ipairs(shown) do
    local e = subjects[rec]
    if e ~= nil and not e.valid then
      return false
    end
  end
  return true
end

local function pick_matches(c, list, si, fx, fy, near, share_on)
  if not (c and c.list == list and c.si == si and same_near(c.near, near)) then
    return false
  end
  if share_on then
    if math.abs(fx - c.fx) >= PICK_MOVE_THRESH or math.abs(fy - c.fy) >= PICK_MOVE_THRESH then
      return false
    end
  elseif c.fx ~= fx or c.fy ~= fy then
    return false
  end
  return shown_there(c.shown)
end

-- A scan list's {count, shown}, from the cache when it still holds (near: the square to leave out, or nil).
local function pick_cached(kind, list, si, fx, fy, near)
  local share_on = perf.on("obs_share")
  local s = storage.f3d
  local mine = picks[s]
  if not mine then
    mine = {}
    picks[s] = mine
  end
  local c = mine[kind]
  if pick_matches(c, list, si, fx, fy, near, share_on) then
    M.counts.pick_cache_hits = M.counts.pick_cache_hits + 1
    return c.count, c.shown
  end
  if share_on then
    local sc = shared_picks[kind]
    if sc and sc.tick == game.tick and pick_matches(sc, list, si, fx, fy, near, true) then
      mine[kind] = sc
      M.counts.pick_cache_hits = M.counts.pick_cache_hits + 1
      return sc.count, sc.shown
    end
  end
  M.counts.pick_cache_misses = M.counts.pick_cache_misses + 1
  local tp = profile.start()
  local count, shown = pick_lazy(list, si, fx, fy, near)
  profile.stop("alerts.pick", tp)
  local box = near and { si = near.si, x0 = near.x0, y0 = near.y0, x1 = near.x1, y1 = near.y1 } or nil
  local entry_c = { list = list, si = si, fx = fx, fy = fy, near = box, count = count, shown = shown, tick = game.tick }
  mine[kind] = entry_c
  if share_on then
    shared_picks[kind] = entry_c
  end
  return count, shown
end

local function message_topk()
  local al = state()
  local here = puppet.get()
  local si = here and here.surface.index or 0
  local f = storage.f3d.focus
  local fx, fy = world.fixed(f.x), world.fixed(f.y)
  local l = {}
  for _, kind in ipairs(ORDER) do
    local count, shown
    if LIFETIME[kind] then
      count, shown = pick(from_events(al, kind), si, fx, fy, false, nil)
    elseif kind == "custom" then
      count, shown = pick(custom_list(), si, fx, fy, false, nil)
      shown = custom_shown(shown)
    elseif kind == "pipeline" then
      local tp = profile.start()
      count, shown = pick(pipeline_list(), si, fx, fy, false, nil)
      profile.stop("alerts.pipe", tp)
    elseif NEAR[kind] then
      local near = storage.f3d.al_near
      if not (near and near_on(kind)) then
        near = nil
      end
      count, shown = 0, {}
      if scans[kind] then
        count, shown = pick_cached(kind, scans[kind], si, fx, fy, near)
      end
      -- The last read's machines inside the square (a few): with the cached ones, picked again.
      local inside = {}
      for unit, e in pairs(near and near[NEAR[kind]] or {}) do
        if obs_cache.valid(e) then
          if kind == "unplugged" then
            inside[#inside + 1] = entry(e, status_name(obs_cache.status(e, unit)), unit)
          else
            inside[#inside + 1] = entry(e, NEAR_EXTRA[kind], unit)
          end
        end
      end
      if #inside > 0 then
        local both = {}
        for i, rec in ipairs(shown) do
          both[i] = rec
        end
        for _, rec in ipairs(inside) do
          both[#both + 1] = rec
        end
        local _
        _, shown = pick(both, si, fx, fy, false, nil)
        count = count + #inside
      end
    elseif scans[kind] then
      count, shown = pick_cached(kind, scans[kind], si, fx, fy, nil)
    end
    if count and count > 0 then
      l[#l + 1] = { kind, count, shown }
    end
  end
  return { t = "al", l = l }
end

local function message()
  if perf.on("alerts_topk") then
    return message_topk()
  end
  return message_sorted()
end

-- Takes out what the client's force has (desks), once a tick for each client: with one force a name compared.
local function take_desk()
  local name = force().name
  if name == desk_name then
    return
  end
  if desk_name then
    desks[desk_name] = { scans = scans, pass = pass, next_pass = next_pass, empty = empty, passes = passes,
      stepped_at = stepped_at, train_scan = train_scan, train_scan_at = train_scan_at }
  end
  local d = desks[name] or { scans = {}, next_pass = 0, empty = {}, passes = 0, stepped_at = -1, train_scan_at = -1 }
  scans, pass, next_pass, empty, passes = d.scans, d.pass, d.next_pass, d.empty, d.passes
  stepped_at, train_scan, train_scan_at = d.stepped_at, d.train_scan, d.train_scan_at
  desk_name = name
end

---------------------------------------------------------------------------------------------
-- The Alert overview (`alov`): what Factorio's window of that name shows (FFF-400), every kind on every surface, the
-- alerts of a kind that stand near one another as one line. `al` lists only the 40 of a kind nearest the player, so the
-- client asks (`alov`, once a second) while its window is open; nothing is gathered while it is closed.
-- Near one another is Zenith's choice, Factorio's isn't published: in the same chunk or in chunks that touch.
-- The job is module-local, as the scans, so a peer that has just joined has none: it may look at storage, never write
-- to it, not even to drop what has expired (`al` does that, on the same ticks for all). OVERVIEW_A_TICK entries a tick.

local OVERVIEW_A_TICK = 300
local OVERVIEW_LINES = 12   -- lines of a kind on a surface, the biggest; what the others hold is counted in `m`
local OVERVIEW_ALL = 160    -- and lines in all, and bytes by a high estimate: the message is one datagram
local OVERVIEW_BYTES = 45000
local OVERVIEW_NAMES = 6    -- prototypes listed for a line's tooltip
-- Never in Factorio's bar (the client's STATUS_ONLY and HIDDEN_BY_DEFAULT): icons over the entities.
local OVERVIEW_NOT = { unplugged = true, no_fuel = true, output_full = true, depleted = true, no_network = true, train_dest_full = true }
local overviews = setmetatable({}, { __mode = "k" })  -- client state -> its job

local function root(g)
  while g.into do
    g = g.into
  end
  return g
end

local function overview_add(job, kind, rec)
  local cx, cy = math.floor(rec[1] / 8192), math.floor(rec[2] / 8192)
  local where = rec[3]
  if kind == "custom" then
    local icon = rec[7]
    where = where .. "|" .. (type(icon) == "table" and table.concat(icon, "|") or "") .. "|" .. mod_alerts.text(rec[6])
  end
  local cells = job.cells[where]
  if not cells then
    cells = {}
    job.cells[where] = cells
  end
  local key = chunk_key(cx, cy)
  local g = cells[key]
  if not g then
    g = { si = rec[3], n = 0, rec = rec, names = {}, order = {} }
    for dx = -1, 1 do
      for dy = -1, 1 do
        local o = cells[chunk_key(cx + dx, cy + dy)]
        if o then
          local a, b = root(o), root(g)
          if a ~= b then
            if a.n < b.n then
              a, b = b, a
            end
            b.into, a.n = a, a.n + b.n
            for _, name in ipairs(b.order) do
              if not a.names[name] then
                a.names[name] = 0
                a.order[#a.order + 1] = name
              end
              a.names[name] = a.names[name] + b.names[name]
            end
          end
        end
      end
    end
    cells[key] = g
    job.groups[#job.groups + 1] = g
  end
  g = root(g)
  g.n = g.n + 1
  local name = rec[4]
  if not g.names[name] then
    g.names[name] = 0
    g.order[#g.order + 1] = name
  end
  g.names[name] = g.names[name] + 1
end

-- An entry as `entry` makes it, without the tick's shared answers (obs_cache.lua): filled on some peers only, those
-- could answer another module otherwise there than here.
local function plain_entry(e, extra)
  local p = e.position
  return { world.fixed(p.x), world.fixed(p.y), e.surface.index, e.name, e.unit_number or 0, extra }
end

-- The events' alerts still shown, looked at only (from_events takes the expired ones out of storage).
local function events_now(kind)
  local out, al = {}, storage.f3d.al
  for _, rec in pairs(al and al[kind] or {}) do
    if game.tick - rec.t <= LIFETIME[kind] then
      out[#out + 1] = rec.e
    end
  end
  return out
end

-- A kind's lists: the scan's as it is (its entries inside the square read once a second left out), and the rest. The
-- speakers' is their units, their entries made as each is come to (`make`).
local function overview_lists(kind)
  if LIFETIME[kind] then
    return nil, nil, events_now(kind)
  elseif kind == "custom" then
    return speakers.units(), nil, mod_alerts.list(), speakers.alert_entry
  elseif kind == "pipeline" then
    return nil, nil, pipeline_list(plain_entry)
  elseif NEAR[kind] and storage.f3d.al_near and near_on(kind) then
    local more = {}
    for _, e in pairs(storage.f3d.al_near[NEAR[kind]] or {}) do
      if e.valid then
        more[#more + 1] = plain_entry(e, NEAR_EXTRA[kind])
      end
    end
    return scans[kind], storage.f3d.al_near, more
  end
  return scans[kind], nil, nil
end

-- The kind's lines: the biggest groups of each surface.
local function overview_finish(job, kind)
  local by = {}
  for _, g in ipairs(job.groups) do
    if not g.into then
      by[#by + 1] = g
    end
  end
  table.sort(by, function(a, b)
    if a.n ~= b.n then
      return a.n > b.n
    end
    local x, y = a.rec, b.rec
    if x[1] ~= y[1] then
      return x[1] < y[1]
    end
    return x[2] < y[2]
  end)
  local lines = {}
  for _, g in ipairs(by) do
    lines[g.si] = (lines[g.si] or 0) + 1
    local size = 90 + 50 * math.min(#g.order, OVERVIEW_NAMES) + (kind == "custom" and 3 * #mod_alerts.text(g.rec[6]) or 0)
    if lines[g.si] > OVERVIEW_LINES or #job.l >= OVERVIEW_ALL or job.bytes + size > OVERVIEW_BYTES then
      job.more = job.more + g.n
    else
      job.bytes = job.bytes + size
      table.sort(g.order, function(a, b)
        if g.names[a] ~= g.names[b] then
          return g.names[a] > g.names[b]
        end
        return a < b
      end)
      local names = {}
      for i = 1, math.min(#g.order, OVERVIEW_NAMES) do
        names[i] = { g.order[i], g.names[g.order[i]] }
      end
      local rec = g.rec
      local line = { kind, g.si, g.n, rec[1], rec[2], g.n == 1 and rec[5] or 0, names }
      if kind == "custom" then
        line[8], line[9] = rec[6], rec[7]
      end
      job.l[#job.l + 1] = line
    end
  end
end

function M.step_overview()
  local job = overviews[storage.f3d]
  if not job then
    return
  end
  local left = OVERVIEW_A_TICK
  while left > 0 do
    local kind = ORDER[job.i]
    if not kind then
      overviews[storage.f3d] = nil
      transport.send_now({ t = "alov", l = job.l, m = job.more })
      return
    end
    if OVERVIEW_NOT[kind] then
      job.i = job.i + 1
    else
      if not job.started then
        job.started, job.at, job.cells, job.groups = true, 1, {}, {}
        job.list, job.near, job.extra, job.make = overview_lists(kind)
      end
      local list = job.list
      if not list or job.at > #list then
        if list == nil and job.extra == nil then
          job.started, job.i = nil, job.i + 1
          overview_finish(job, kind)
          left = left - math.ceil(#job.groups / 4)
        else
          job.list, job.near, job.extra, job.make, job.at = job.extra, nil, nil, nil, 1
        end
      else
        while left > 0 and job.at <= #list do
          local rec = list[job.at]
          job.at, left = job.at + 1, left - 1
          if job.make then
            rec = job.make(rec)
          end
          if rec and not (job.near and inside_near(job.near, rec[3], rec[1], rec[2])) then
            overview_add(job, kind, rec)
          end
        end
      end
    end
  end
end

-- The client's window is open: gathered from the next tick on, unless it still is.
function M.overview()
  if not overviews[storage.f3d] then
    overviews[storage.f3d] = { i = 1, l = {}, more = 0, bytes = 0 }
  end
end

local SPEAKERS_WAIT = 600   -- ticks the speakers are left alone after a fault

-- (Through the barrier, so a fault is told to the client and stays in /f3d-status; these say whether they came through.)
local function speakers_step()
  speakers.tick(force())
  return true
end

local function overview_step()
  M.step_overview()
  return true
end

function M.tick()
  local t = game.tick
  take_desk()
  -- (alerts_quiet: one step a tick for every client of the force: its results are the same for all of them.)
  if not (perf.on("alerts_quiet") and stepped_at == t) then
    stepped_at = t
    local tp = profile.start()
    local ok, err = pcall(step_pass)
    profile.stop("alerts.pass", tp)
    if not ok then
      pass = nil
      log("[factorio-3d-bridge] alert pass: " .. tostring(err))
    end
  end
  local ok, err = pcall(step_train_scan, t)
  if not ok then
    train_scan = nil
    log("[factorio-3d-bridge] alert train scan: " .. tostring(err))
  end
  if t % SCAN_STEP == 0 then
    local i = (t / SCAN_STEP) % #SCANS + 1
    ok, err = pcall(SCANS[i])
    if not ok then
      log("[factorio-3d-bridge] alert scan " .. i .. ": " .. tostring(err))
    end
  end
  local s = storage.f3d
  if not s.spks_wait or t >= s.spks_wait then
    s.spks_wait = nil
    local ts = profile.start()
    local good = barrier.call("speakers", speakers_step)
    profile.stop("alerts.speakers", ts)
    if not good then
      speakers.stop()
      s.spks_wait = t + SPEAKERS_WAIT
    end
  end
  if not barrier.call("alert_overview", overview_step) then
    overviews[s] = nil
  end
  ok, err = pcall(step_repair, REPAIR_ASKS * ASK_COST)
  if not ok then
    state().repair = nil
    log("[factorio-3d-bridge] alert repair scan: " .. tostring(err))
  end
  ok, err = pcall(look_at_spots)
  if not ok then
    storage.f3d.al_spots = nil
    log("[factorio-3d-bridge] alert spots: " .. tostring(err))
  end
  ok, err = pcall(look_at_pipe_spots)
  if not ok then
    storage.f3d.al_pspots = nil
    log("[factorio-3d-bridge] alert pipe spots: " .. tostring(err))
  end
  -- Its own phase: the bridge's periodic jobs all fell on the same tick once a second (budget.lua);
  -- sooner when the warned machines round the focus changed.
  local send_every = (perf.on("budget_account") and rate.level() >= 2) and (SEND_INTERVAL * rate.factor("al")) or SEND_INTERVAL
  if (t + 29) % send_every == 0 or (s.al_dirty and t - (s.al_sent_at or -CHANGE_GAP) >= CHANGE_GAP) then
    s.al_dirty = nil
    s.al_sent_at = t
    local tp = profile.start()
    local msg = message()
    profile.stop("alerts.msg", tp)
    transport.send_now(msg)
  end
end

-- The client lost messages for good: what speakers play is said again.
M.again = speakers.again

-- What `al` says from the scans as they are now (tests: alerts_topk's picks and their cache).
function M.message_now()
  take_desk()
  return message()
end

-- What the next `al` would say (live_check, /c).
function M.current()
  take_desk()
  train_scan = nil
  for _, scan in ipairs(SCANS_NOW) do
    scan()
  end
  pass = nil
  repeat
    step_pass(true)
  until not pass
  return message()
end

function M.reset()
  speakers.reset()
  overviews[storage.f3d or 0] = nil
  desks, desk_name = {}, nil
  scans = {}
  inv_cache = {}
  inv_cache_n = 0
  picks = setmetatable({}, { __mode = "k" })
  shared_picks = {}
  obs_cache.reset()
  train_scan = nil
  train_scan_at = -1
  pass = nil
  stepped_at = -1
  next_pass = 0
  empty = {}
  local s = storage.f3d
  if s then
    s.al_near, s.al_spots, s.al_dirty, s.al_sent_at = nil, nil, nil, nil
    s.al_pipe, s.al_pspots = nil, nil
    s.spks_wait = nil
  end
end

-- Passes started since loading (tests: every EMPTY_EVERY'th looks in the empty chunks too).
function M.pass_count()
  return passes
end

-- How many chunks the pass takes as empty (tests).
function M.empty_chunks()
  local n = 0
  for _, es in pairs(empty) do
    for _ in pairs(es) do
      n = n + 1
    end
  end
  return n
end

-- For measuring a pass's cost (/c): one step, and whether the pass just finished.
function M.tick_pass()
  take_desk()
  step_pass(true)
end

function M.pass_done()
  return pass == nil
end

return M
