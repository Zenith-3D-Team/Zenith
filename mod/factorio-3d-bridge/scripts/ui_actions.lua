-- Factorio's world controls that a player gets from the game's own GUI and cursor, rebuilt for
-- the bridge's player-less character: dropping an item (Z), fast transfer (Ctrl+click), copying
-- and pasting entity settings (Shift+right/left click), flipping (H/V), the clipboard (Ctrl+C /
-- Ctrl+X / Ctrl+V, Alt+B), Alt-mode's icons, and the statistics windows. A player keeps the
-- cursor stack, clipboard and statistics GUI state per player; here the client holds what it can
-- and the mod keeps the clipboard in a script inventory in `storage`.
--
-- Everything here runs from client commands and on_tick, so `storage` stays deterministic.

local as_player = require("scripts.as_player")
local registry = require("scripts.registry")
local transport = require("scripts.transport")
local world = require("scripts.world")
local puppet = require("scripts.puppet")
local tracker = require("scripts.tracker")
local circuits = require("scripts.circuits")
local screens = require("scripts.screens")
local map = require("scripts.map")
local teams = require("scripts.map_teams")
local history = require("scripts.history")
local area_jobs = require("scripts.area_jobs")

local alt_mode = require("scripts.alt_mode")
local inventory = require("scripts.inventory")
local ground_items = require("scripts.ground_items")
local mining_sounds = require("scripts.mining_sounds")
local flight = require("scripts.flight")
local belt_sim = require("scripts.belt_sim")
local inserters = require("scripts.inserters")
local perf = require("scripts.perf")
local stacks = require("scripts.stacks")

local M = {}

M.counts = {
  drop_into_calls = 0,
  drop_into_belts = 0,
  drop_into_nonbelts = 0,
  drop_into_deduped = 0,
}

local drop_into_seen = setmetatable({}, { __mode = "k" }) -- client state -> { tick = <int>, units = { [unit] = true } }

local ALT_INTERVAL = 60 -- Alt-mode icons once a second while it is on
local ALT_MAX = 400
local STATS_MAX = 60 -- items per statistics reply, most produced or consumed first

local function stack_size(name)
  local proto = prototypes.item[name]
  return proto and proto.stack_size or 1
end

local function position_of(cmd)
  local fx, fy = tonumber(cmd.x), tonumber(cmd.y)
  if not fx or not fy then
    return nil
  end
  return { x = fx / 256, y = fy / 256 }
end

-- The entity a command names, if it is the character's force's.
local function target(c, cmd)
  local e = puppet.find_target(puppet.surface(c), cmd)
  if not (e and e.valid) then
    return nil
  end
  if e.force ~= c.force then
    puppet.refuse_any("That belongs to another force")
    return nil
  end
  return e
end

---------------------------------------------------------------------------------------------
-- Items the character put on a belt or took off it (J21). No event says so, and a lane nothing else
-- touches is only checked against the client's simulation every pc_every updates (several seconds), so the
-- item showed that late; the lanes are read in the next belt update instead, as the client's `bre` asks.

local LANE_KEYS = 8 -- belt_sim.lua's: unit number * 8 + line index

local function read_max_lines(e)
  return e.get_max_transport_line_index()
end

local function belt_lanes_queued(e, now)
  local bs = storage and storage.f3d and storage.f3d.bs
  local bre = bs and bs.bre
  if not (bre and e and e.valid and e.unit_number) then
    return false
  end
  local ok, lines = pcall(read_max_lines, e)
  if not (ok and lines and lines > 0) then
    return false
  end
  local need_hi = now and perf.on("drop_read_now")
  local base = e.unit_number * LANE_KEYS
  for i = 1, lines do
    local v = bre[base + i]
    if need_hi then
      if v ~= "hi" then
        return false
      end
    elseif v == nil then
      return false
    end
  end
  return true
end

local function mark_drop_into_seen(unit, tick)
  local s = storage and storage.f3d
  if not (s and unit) then
    return
  end
  local entry = drop_into_seen[s]
  if not entry or entry.tick ~= tick then
    entry = { tick = tick, units = {} }
    drop_into_seen[s] = entry
  end
  entry.units[unit] = true
end

-- True when M.on_dropped_into already handled belt `unit` at `tick` (so also_bs avoids double wake).
function M.was_dropped_into(unit, tick)
  local s = storage and storage.f3d
  local entry = s and unit and drop_into_seen[s]
  if not entry then
    return false
  end
  local now = tick or (game and game.tick or 0)
  return entry.tick == now and entry.units[unit] == true
end

local function belt_lanes_changed(belts, now)
  if not perf.on("put_lanes") then
    return
  end
  local keys = {}
  for _, e in ipairs(belts) do
    if e.valid and e.unit_number then
      local ok, lines = pcall(read_max_lines, e)
      for i = 1, ok and lines or 0 do
        keys[#keys + 1] = e.unit_number * LANE_KEYS + i
      end
    end
  end
  if #keys > 0 then
    if now and perf.on("drop_read_now") then
      -- (drop_read_now) A Z drop's belt: read in the next update, ahead of the lanes already asked for.
      belt_sim.resend_now(keys)
    else
      belt_sim.resend({ l = keys })
    end
  end
end

-- And the belts F took items off (puppet.lua, issue #18).
puppet.belt_listeners[#puppet.belt_listeners + 1] = belt_lanes_changed

---------------------------------------------------------------------------------------------
-- Drop (Z)

-- (`/f3d-perf drop_put`; off: the lanes' read alone, J21) An item Zenith's Z put on `belt` at `at`: the belt's drift
-- checks every turn again (quiet_pc's wake), and the item told at once as an inserter's put is (`ie` kind 6, unit
-- 0: its lane, place and id), so the client has it before the lanes' read, which can wait behind other asked lanes.
local function dropped_on_belt(belt, at)
  if not perf.on("drop_put") then
    return
  end
  belt_sim.wake_unit(belt.unit_number)
  inserters.put_by_hand(belt, at.x, at.y)
end

local HAND_ROLES = { main = true, guns = true, ammo = true, armor = true, trash = true }

local function hand_inventory(c, main, cmd, item, quality)
  local hr = type(cmd.hr) == "string" and cmd.hr or "main"
  if hr ~= "main" and HAND_ROLES[hr] then
    local inv = inventory.character_inventory(c, hr)
    local query = quality and quality ~= "normal" and { name = item, quality = quality } or item
    if inv and inv.get_item_count(query) > 0 then
      return inv
    end
  end
  return main
end

-- {item, x, y, hs?, hr?}: one of the item from the held character inventory (default main) into the
-- entity at that spot if it takes it (Factorio's Z over a machine or chest), else onto a belt or the
-- ground there. `hs`: the slot the client's hand holds it from, the stack it comes off (and whose
-- quality goes), L7.
-- The smokes a trigger (an array of TriggerItem) makes at its source: what the game shows where an item burns up.
local function trigger_smokes(trigger, out)
  for _, item in pairs(trigger or {}) do
    for _, delivery in pairs(item.action_delivery or {}) do
      for _, effect in pairs(delivery.source_effects or {}) do
        if effect.type == "create-trivial-smoke" and effect.smoke_name then
          out[#out + 1] = effect.smoke_name
        end
      end
    end
  end
end

-- Whether the ground at `at` destroys what is dropped on it (lava, by its prototype); then its puff, for whoever
-- looks on in Factorio and, as `esnd` "bd", for the client. A script's spill looks for land beside it instead.
local function burns_up(surface, at, item)
  local ok, proto = pcall(function() return surface.get_tile(math.floor(at.x), math.floor(at.y)).prototype end)
  local okd, destroys = pcall(function() return proto.destroys_dropped_items end)
  if not (ok and okd and destroys) then
    return false
  end
  local smokes = {}
  pcall(function() trigger_smokes(prototypes.item[item].destroyed_by_dropping_trigger, smokes) end)
  if #smokes == 0 then
    pcall(function() trigger_smokes(proto.default_destroyed_dropped_item_trigger, smokes) end)
  end
  for _, name in ipairs(smokes) do
    pcall(surface.create_trivial_smoke, { name = name, position = at })
  end
  transport.send_now({ t = "esnd", p = 0, c = "bd", x = world.fixed(at.x), y = world.fixed(at.y) })
  return true
end

function M.drop(cmd)
  local c = puppet.get()
  local at = c and position_of(cmd)
  local item = tostring(cmd.item or "")
  if not (at and prototypes.item[item]) then
    return
  end
  local main = c.get_main_inventory()
  -- The held stack's quality first: the game counts a bare name as the normal quality alone.
  local hs = math.floor(tonumber(cmd.hs) or 0)
  local held = type(cmd.hr) == "string" and cmd.hr ~= "main" and HAND_ROLES[cmd.hr]
    and inventory.character_inventory(c, cmd.hr) or main
  local quality = puppet.held_quality(held, hs, item) or "normal"
  local src_inv = hand_inventory(c, main, cmd, item, quality)
  if not src_inv or src_inv.get_item_count({ name = item, quality = quality }) == 0 then
    return puppet.refuse_any("You have no " .. item)
  end
  if puppet.reach_to(c, at.x, at.y, at.x, at.y) > c.drop_item_distance then
    return puppet.refuse("Out of reach")
  end
  local stack = { name = item, count = 1 }
  if quality ~= "normal" then
    stack.quality = quality
  end
  for _, e in pairs(c.surface.find_entities_filtered({ position = at })) do
    if e.valid and e.unit_number and e.force == c.force and e ~= c then
      local ok, can = pcall(function() return e.can_insert(stack) end)
      if ok and can and stacks.move_item(src_inv, item, quality, 1, stacks.into(e), hs) > 0 then
        inventory.mark_dirty()
        alt_mode.touch(e) -- (alt_now) a chest's Alt-mode icons on the next tick
        puppet.send_inventory_now()
        if registry.BELT_SET[e.type] then
          dropped_on_belt(e, at)
          belt_lanes_changed({ e }, true)
        end
        return
      end
    end
  end
  local burnt = false
  local put = stacks.move_item(src_inv, item, quality, 1, function(one)
    burnt = burns_up(c.surface, at, item)
    if burnt then
      return 1
    end
    c.surface.spill_item_stack({ position = at, stack = one, allow_belts = true, max_radius = 0, use_start_position_on_failure = true })
    return 1
  end, hs)
  if put == 0 then
    return puppet.refuse_any("You have no " .. item)
  end
  inventory.mark_dirty()
  if burnt then
    return puppet.send_inventory_now()
  end
  ground_items.mark_dirty()
  puppet.send_inventory_now()
  local types = registry.belt_types()
  if #types > 0 then
    local belts = c.surface.find_entities_filtered({ position = at, type = types })
    if belts[1] then
      dropped_on_belt(belts[1], at)
    end
    belt_lanes_changed(belts, true)
  end
end

-- (`/f3d-perf drop_put`, Factorio's own Z in the game window, hybrid) A player's drop into an entity: on a belt,
-- its drift checks every turn again and its lanes read in the next update, as Zenith's Z (no id to tell: the game
-- doesn't say where on the belt it went). Deduplicates same-(tick, unit) repeats per client session.
function M.on_dropped_into(event)
  M.counts.drop_into_calls = M.counts.drop_into_calls + 1
  local e = event and event.entity
  if not (e and e.valid) then
    return
  end
  if not registry.BELT_SET[e.type] then
    M.counts.drop_into_nonbelts = M.counts.drop_into_nonbelts + 1
    return
  end
  if not perf.on("drop_put") then
    return
  end
  local unit = e.unit_number
  local now = game and game.tick or 0
  local dedup_on = perf.on("opt_034_master") ~= false
  if dedup_on and unit and M.was_dropped_into(unit, now) then
    M.counts.drop_into_deduped = M.counts.drop_into_deduped + 1
    return
  end
  if unit then
    mark_drop_into_seen(unit, now)
  end
  M.counts.drop_into_belts = M.counts.drop_into_belts + 1
  belt_sim.wake_unit(unit)
  if not (dedup_on and unit and belt_lanes_queued(e, true)) then
    belt_lanes_changed({ e }, true)
  end
end

---------------------------------------------------------------------------------------------
-- Fast transfer (Ctrl+click)

-- The inventories a fast transfer takes from, "whatever an inserter would take": a machine's
-- output and burnt fuel, else what it holds (a chest, a car's trunk, a wagon's cargo, a lab's
-- science packs).
local HOLDERS = { "chest", "car_trunk", "cargo_wagon", "spider_trunk", "lab_input" }

-- (`/f3d-perf fast_take`) What an empty hand's Ctrl+click takes, by what the entity is: never its
-- fuel. In 2.1 defines.inventory.fuel, chest and cargo_wagon are all 1, and a locomotive's and a
-- burner drill's get_output_inventory is their fuel slot (read in 2.1.24), so neither the index
-- nor get_output_inventory alone says what an inventory is: each is checked against the entity's
-- own fuel inventory, and the fallback is the holding inventory of its type.
local HOLDER_OF_TYPE = { container = "chest", ["logistic-container"] = "chest", ["infinity-container"] = "chest",
  ["linked-container"] = "chest", ["temporary-container"] = "chest", car = "car_trunk",
  ["spider-vehicle"] = "spider_trunk", ["cargo-wagon"] = "cargo_wagon",
  -- What the old index loop reached and Factorio's own rule doesn't settle (its wiki: "takes anything the entity
  -- has"): a lab's packs, a turret's ammo, the hub's and the landing pad's main inventory, as before.
  lab = "lab_input", ["ammo-turret"] = "turret_ammo", ["artillery-turret"] = "artillery_turret_ammo",
  ["artillery-wagon"] = "artillery_wagon_ammo", ["space-platform-hub"] = "hub_main",
  ["cargo-landing-pad"] = "cargo_landing_pad_main" }

local function take_inventories_by_kind(e)
  local okf, fuel = pcall(function() return e.get_fuel_inventory() end)
  local fuel_index = okf and fuel and fuel.index or nil
  local function holds(inv)
    return inv and #inv > 0 and inv.index ~= fuel_index
  end
  local out = {}
  for _, getter in ipairs({ "get_output_inventory", "get_burnt_result_inventory" }) do
    local ok, inv = pcall(function() return e[getter]() end)
    if ok and holds(inv) then
      out[#out + 1] = inv
    end
  end
  local name = #out == 0 and HOLDER_OF_TYPE[e.type]
  if name then
    local ok, inv = pcall(function() return e.get_inventory(defines.inventory[name]) end)
    if ok and holds(inv) then
      out[#out + 1] = inv
    end
  end
  return out
end

local function take_inventories(e)
  if perf.on("fast_take") then
    return take_inventories_by_kind(e)
  end
  local out = {}
  for _, getter in ipairs({ "get_output_inventory", "get_burnt_result_inventory" }) do
    local ok, inv = pcall(function() return e[getter]() end)
    if ok and inv and #inv > 0 then
      out[#out + 1] = inv
    end
  end
  if #out == 0 then
    for _, name in ipairs(HOLDERS) do
      local ok, inv = pcall(function() return e.get_inventory(defines.inventory[name]) end)
      if ok and inv then
        out[#out + 1] = inv
        break
      end
    end
  end
  return out
end

local function take_from_inventory(c, inv, half)
  local moved = 0
  for _, entry in pairs(inv.get_contents()) do
    local n = half and math.ceil(entry.count / 2) or entry.count
    moved = moved + stacks.move_item(inv, entry.name, entry.quality, n, stacks.into(c))
  end
  return moved
end

local BELTS = { ["transport-belt"] = true, ["underground-belt"] = true, splitter = true }

-- Ctrl+click on a belt: its items into the character (half of each with `half`), or the held
-- stack onto it, as many as its lanes take.
local function belt_transfer(c, e, main, item, n, quality, hs)
  local lines = e.get_max_transport_line_index()
  if item ~= "" then
    local moved = 0
    for i = 1, lines do
      local line = e.get_transport_line(i)
      while moved < n and line.can_insert_at_back() do
        local put = stacks.move_item(main, item, quality, 1, function(one)
          return line.insert_at_back(one) and 1 or 0
        end, hs)
        if put == 0 then
          break
        end
        moved = moved + put
      end
    end
    if moved == 0 then
      return puppet.refuse_any("No room on the belt")
    end
    inventory.mark_dirty()
    return
  end
  local moved = 0
  for i = 1, lines do
    local line = e.get_transport_line(i)
    for _, entry in pairs(line.get_contents()) do
      moved = moved + stacks.move_line_item(line, entry.name, entry.quality,
        n > 0 and math.ceil(entry.count / 2) or entry.count, stacks.into(c))
    end
  end
  if moved == 0 then
    puppet.refuse_any("Nothing to take")
  end
end

-- {u, p, x, y, item?, n?, q?, hs?, half}: with `item`, the held stack (`n` of it, else a full stack;
-- half of that with half = 1, in quality `q`; `hs` the main inventory slot it is in, emptied first)
-- from the main inventory into the entity wherever an inserter would put it; without, everything
-- (half of each) out of its output or chest. On a belt the items go on or come off its lanes. The
-- slots are sent at once, as the client's hand and sound follow them.
function M.fast(cmd)
  local c = puppet.get()
  local e = c and target(c, cmd)
  if not e then
    return
  end
  if not puppet.can_reach(c, e) then
    return puppet.refuse("Out of reach")
  end
  local half = cmd.half == 1
  local main = c.get_main_inventory()
  if not main then
    return
  end
  local item = cmd.item and tostring(cmd.item) or ""
  local quality = type(cmd.q) == "string" and prototypes.quality[cmd.q] and cmd.q or "normal"
  local hs = math.floor(tonumber(cmd.hs) or 0)
  if item ~= "" and not prototypes.item[item] then
    return
  end
  local src_inv = item ~= "" and hand_inventory(c, main, cmd, item, quality) or main
  if BELTS[e.type] then
    local n = 0
    if item ~= "" then
      n = math.min(src_inv.get_item_count({ name = item, quality = quality }), tonumber(cmd.n) or stack_size(item))
      n = half and math.ceil(n / 2) or n
      if n <= 0 then
        return puppet.refuse_any("You have no " .. item)
      end
    else
      n = half and 1 or 0
    end
    local ok, err = pcall(belt_transfer, c, e, src_inv, item, n, quality, hs)
    if not ok then
      log("[factorio-3d-bridge] belt fast transfer: " .. tostring(err))
    end
    belt_lanes_changed({ e })
    puppet.send_inventory_now()
    inventory.send_slots_now()
    return
  end
  if item ~= "" then
    local have = src_inv.get_item_count({ name = item, quality = quality })
    local n = math.min(have, math.max(1, math.floor(tonumber(cmd.n) or stack_size(item))))
    if half then
      n = math.ceil(n / 2)
    end
    if n <= 0 then
      return puppet.refuse_any("You have no " .. item)
    end
    if stacks.move_item(src_inv, item, quality, n, stacks.into(e), hs) == 0 then
      return puppet.refuse_any("Can't put " .. item .. " in there")
    end
    inventory.mark_dirty()
  else
    local moved = 0
    if e.type == "inserter" then
      local okh, held = pcall(function() return e.held_stack end)
      if okh and held and held.valid_for_read then
        local n = half and math.ceil(held.count / 2) or held.count
        moved = stacks.move(held, n, stacks.into(c))
      end
    end
    for _, inv in ipairs(take_inventories(e)) do
      moved = moved + take_from_inventory(c, inv, half)
    end
    if moved == 0 and e.type == "inserter" and perf.on("fast_take_fuel") then
      local okf, fuel = pcall(function() return e.get_fuel_inventory() end)
      if okf and fuel and #fuel > 0 then
        moved = moved + take_from_inventory(c, fuel, half)
      end
    end
    if moved == 0 then
      return puppet.refuse_any("Nothing to take")
    end
  end
  alt_mode.touch(e) -- (alt_now) a chest's Alt-mode icons on the next tick
  puppet.send_inventory_now()
  inventory.send_slots_now()
  screens.refresh()
end

---------------------------------------------------------------------------------------------
-- Entity settings (Shift+right click copies, Shift+left click pastes) and flipping (H / V)

local function inner_type(e)
  return e.type == "entity-ghost" and e.ghost_type or e.type
end

local function inner_proto(e)
  return e.type == "entity-ghost" and e.ghost_prototype or e.prototype
end

local NON_PASTE_TYPES = {
  tree = true, ["simple-entity"] = true, resource = true, cliff = true, plant = true,
  corpse = true, ["character-corpse"] = true, ["rail-remnants"] = true, character = true,
}

-- The pairs Zenith let through before the special pastes (QOL-GAPS E1): the same type, an assembler
-- onto a logistic chest, chest onto chest. With `paste_any_type` on (the default) every other pair
-- goes to LuaEntity.copy_settings too and the engine decides, as Factorio's own Shift+click does
-- (assembler -> inserter or constant combinator, furnace -> requester...); the API has no check of its
-- own, so a pair the engine can't paste shows as nothing changed (paste_sig). Off: refused here.
local function paste_compatible_strict(st, dt)
  if st == dt then
    return true
  end
  if st == "assembling-machine" and dt == "logistic-container" then
    return true
  end
  if (st == "container" or st == "logistic-container") and (dt == "container" or dt == "logistic-container") then
    return true
  end
  return false
end

-- Pasting is tried at all (true), and whether the pair is one the old strict list had (second value).
local function paste_compatible(source, dest)
  local st, dt = inner_type(source), inner_type(dest)
  if NON_PASTE_TYPES[st] or NON_PASTE_TYPES[dt] then
    return false, false
  end
  local strict = paste_compatible_strict(st, dt)
  return strict or perf.on("paste_any_type") == true, strict
end

local function try_read(fn)
  local ok, v = pcall(fn)
  if ok then
    return v
  end
  return nil
end

-- A prototype's name, from the prototype or the name; "" for nil.
local function name_of(v)
  if type(v) == "string" or v == nil then
    return v or ""
  end
  return tostring(try_read(function() return v.name end) or "")
end

-- A filter slot's content: name, quality ("" any) and comparator. (A name alone means normal quality.)
local function filter_sig(f)
  if type(f) == "string" then
    return f .. "/normal/="
  elseif f == nil then
    return ""
  end
  return name_of(f) .. "/" .. name_of(try_read(function() return f.quality end)) .. "/"
    .. tostring(try_read(function() return f.comparator end) or "=")
end

-- The settings of a loader's, an infinity chest's, an infinity pipe's, a linked chest's or an energy interface's window
-- (its loader's filters are with the other filters in paste_sig).
local function editor_sig(e, parts)
  local lm = try_read(function() return e.loader_filter_mode end)
  if lm ~= nil then
    parts[#parts + 1] = "lm:" .. tostring(lm)
  end
  local filters = try_read(function() return e.infinity_container_filters end)
  if filters then
    local list = { try_read(function() return e.remove_unfiltered_items end) and "1" or "0" }
    for i, f in ipairs(filters) do
      list[#list + 1] = table.concat({ f.index or i, name_of(f), name_of(f.quality), f.count or 0, f.mode or "" }, "/")
    end
    parts[#parts + 1] = "inf:" .. table.concat(list, ",")
  end
  local pipe = try_read(function() return e.get_infinity_pipe_filter() end)
  if pipe then
    parts[#parts + 1] = "ipf:" .. table.concat({ name_of(pipe), pipe.percentage or "", pipe.mode or "", pipe.temperature or "" }, "/")
  end
  local link = try_read(function() return e.link_id end)
  if link ~= nil then
    parts[#parts + 1] = "li:" .. tostring(link)
  end
  local power = inner_type(e) == "electric-energy-interface" and try_read(function()
    return table.concat({ e.power_production, e.power_usage, e.electric_buffer_size }, "/")
  end)
  if power then
    parts[#parts + 1] = "eei:" .. power
  end
end

local function paste_sig(e)
  local parts = { tostring(e.direction or 0) }
  parts[#parts + 1] = try_read(function() return e.mirroring end) and "1" or "0"
  local rec, rq = try_read(function() return e.get_recipe() end)
  if rec then
    parts[#parts + 1] = "r:" .. tostring(rec.name) .. ":" .. tostring(rq and rq.name or "")
  end
  local col = try_read(function() return e.color end)
  if type(col) == "table" then
    parts[#parts + 1] = "c:" .. tostring(col.r) .. "," .. tostring(col.g) .. "," .. tostring(col.b) .. "," .. tostring(col.a)
  end
  local bn = try_read(function() return e.backer_name end)
  if bn ~= nil then
    parts[#parts + 1] = "bn:" .. tostring(bn)
  end
  local tl = try_read(function() return e.trains_limit end)
  if tl ~= nil then
    parts[#parts + 1] = "tl:" .. tostring(tl)
  end
  local tp = try_read(function() return e.train_stop_priority end)
  if tp ~= nil then
    parts[#parts + 1] = "tp:" .. tostring(tp)
  end
  local desc = try_read(function() return e.combinator_description end)
  if desc ~= nil then
    parts[#parts + 1] = "d:" .. tostring(desc)
  end
  local ao = try_read(function() return e.always_on end)
  if ao ~= nil then
    parts[#parts + 1] = "ao:" .. (ao and "1" or "0")
  end
  local sf = try_read(function() return e.splitter_filter end)
  parts[#parts + 1] = "sf:" .. filter_sig(sf) .. ":"
    .. tostring(try_read(function() return e.splitter_input_priority end) or "") .. ":"
    .. tostring(try_read(function() return e.splitter_output_priority end) or "")
  local uf = try_read(function() return e.use_filters end)
  if uf ~= nil then
    local fl = {
      uf and "1" or "0",
      tostring(try_read(function() return e.inserter_filter_mode end) or ""),
      tostring(try_read(function() return e.inserter_stack_size_override end) or ""),
    }
    for i = 1, 5 do
      local f = try_read(function() return e.get_filter(i) end)
      fl[#fl + 1] = filter_sig(f)
    end
    parts[#parts + 1] = "in:" .. table.concat(fl, ",")
  end
  local stf = try_read(function() return e.storage_filter end)
  if stf ~= nil then
    parts[#parts + 1] = "stf:" .. filter_sig(stf)
  end
  local fsc = try_read(function() return e.filter_slot_count end)
  if uf == nil and type(fsc) == "number" and fsc > 0 then
    local ef = {}
    for i = 1, math.min(fsc, 40) do
      local f = try_read(function() return e.get_filter(i) end)
      ef[#ef + 1] = filter_sig(f)
    end
    parts[#parts + 1] = "ef:" .. table.concat(ef, ",")
  end
  editor_sig(e, parts)
  local bar = try_read(function()
    local inv = e.get_inventory(1)
    return inv and inv.supports_bar() and inv.get_bar() or nil
  end)
  if bar ~= nil then
    parts[#parts + 1] = "b:" .. tostring(bar)
  end
  local rf = try_read(function() return e.request_from_buffers end)
  if rf ~= nil then
    parts[#parts + 1] = "rb:" .. (rf and "1" or "0")
  end
  local secs = try_read(function() return e.get_logistic_sections() end)
  if secs and secs.sections_count then
    local sp = {}
    for i = 1, secs.sections_count do
      local sec = secs.get_section(i)
      if sec then
        sp[#sp + 1] = tostring(sec.group or "") .. "/" .. (sec.active and "1" or "0") .. "/" .. tostring(sec.multiplier or 1)
        for _, f in pairs(sec.filters or {}) do
          sp[#sp + 1] = filter_sig(f.value) .. "=" .. tostring(f.min or "") .. ":" .. tostring(f.max or "")
        end
      end
    end
    parts[#parts + 1] = "ls:" .. table.concat(sp, ";")
  end
  local cb = try_read(function() return e.get_control_behavior() end)
  if cb then
    local ok_j, j = pcall(helpers.table_to_json, {
      en = try_read(function() return cb.enabled end),
      p = try_read(function() return cb.parameters end),
      cc = try_read(function() return cb.circuit_condition end),
      lc = try_read(function() return cb.logistic_condition end),
      con = try_read(function() return cb.connect_to_logistic_network end),
      m = try_read(function() return cb.circuit_mode_of_operation end),
      r = try_read(function() return cb.circuit_read_contents end),
      rh = try_read(function() return cb.circuit_read_hand_contents end),
    })
    if ok_j and j then
      parts[#parts + 1] = "cb:" .. j
    end
    local cb_sc = try_read(function() return cb.sections_count end)
    if cb_sc then
      local sp = {}
      for i = 1, cb_sc do
        local sec = try_read(function() return cb.get_section(i) end)
        if sec then
          local ok_s, sj = pcall(helpers.table_to_json, { g = sec.group, a = sec.active, m = sec.multiplier, f = sec.filters })
          sp[#sp + 1] = ok_s and sj or tostring(i)
        end
      end
      parts[#parts + 1] = "cbs:" .. table.concat(sp, ";")
    end
  end
  local plan = try_read(function() return e.insert_plan end)
  if type(plan) == "table" then
    local ok_j, j = pcall(helpers.table_to_json, plan)
    if ok_j and j then
      parts[#parts + 1] = "ip:" .. j
    end
  end
  return table.concat(parts, "|")
end

local function paste_compatible_rotation(source, dest)
  local sp, dp = inner_proto(source), inner_proto(dest)
  if sp and dp and sp.name == dp.name then
    return true
  end
  return sp and dp and sp.tile_width == sp.tile_height and dp.tile_width == dp.tile_height and sp.tile_width == dp.tile_width
end

local CRAFTERS = { ["assembling-machine"] = true, furnace = true, ["rocket-silo"] = true }

local NON_COLLIDING_ROTATE = { resource = true, ["entity-ghost"] = true, ["tile-ghost"] = true, character = true,
  ["item-entity"] = true, corpse = true, ["rail-remnants"] = true, ["construction-robot"] = true,
  ["logistic-robot"] = true, ["combat-robot"] = true, ["smoke-with-trigger"] = true, particle = true, decorative = true }

local function rotation_collides(dest, prev_dir)
  local dp = inner_proto(dest)
  if not dp or dp.tile_width == dp.tile_height or (prev_dir % 8) == (dest.direction % 8) then
    return false
  end
  local surf = dest.surface
  if not (surf and surf.find_entities_filtered) then
    return false
  end
  local w, h = dp.tile_width, dp.tile_height
  if dest.direction == defines.direction.east or dest.direction == defines.direction.west then
    w, h = h, w
  end
  local p = dest.position
  local hx, hy = math.max(w / 2 - 0.05, 0.05), math.max(h / 2 - 0.05, 0.05)
  local area = { { p.x - hx, p.y - hy }, { p.x + hx, p.y + hy } }
  for _, other in pairs(surf.find_entities_filtered({ area = area })) do
    if other ~= dest and other.valid and not NON_COLLIDING_ROTATE[other.type]
        and string.sub(other.type or "", 1, 9) ~= "elevated-" then
      return true
    end
  end
  return false
end

-- {f = [u, p, x, y] (the source), u, p, x, y (the target)}: LuaEntity.copy_settings, which copies
-- recipes, filters, requests, combinator settings and the rest the game knows how to.
function M.paste_settings(cmd)
  local c = puppet.get()
  local f = cmd.f
  if not (c and type(f) == "table") then
    return
  end
  local source = target(c, { u = f[1], p = f[2], x = f[3], y = f[4] })
  local dest = target(c, cmd)
  if not (source and dest) then
    if cmd.drag ~= 1 then
      transport.send_now({ t = "ui_sfx", s = "cannot-build" })
      puppet.message("Nothing to paste to")
    end
    return
  end
  -- Unlimited reach by default (like Factorio 2.0/2.1); restore old reach check with paste_reach_limit.
  if perf.on("paste_reach_limit") == true then
    for _, e in ipairs({ source, dest }) do
      if e.type ~= "entity-ghost" and not puppet.remote_view(c) and not puppet.can_reach(c, e) then
        return puppet.refuse("Out of reach")
      end
    end
  end
  local compatible, strict = paste_compatible(source, dest)
  if not compatible then
    if cmd.drag ~= 1 then
      transport.send_now({ t = "ui_sfx", s = "cannot-build" })
      puppet.message("Can't paste those settings here")
    end
    return
  end
  local before_sig, operation = paste_sig(dest), circuits.operation(dest)
  -- As the player when there is one, so mods get on_entity_settings_pasted (as_player.lua).
  local by = as_player.by(c)
  -- (What a machine's old recipe gives back is named only; what it was, its age, is read before.)
  local was = stacks.copies(CRAFTERS[dest.type] and stacks.machine_stacks(dest) or {})
  local ok, removed = pcall(function()
    if by then
      return dest.copy_settings(source, by)
    end
    return dest.copy_settings(source)
  end)
  local rotated = false
  -- Turning stays with the pairs of the old list: an inserter's settings never turn a combinator.
  if strict and (ok or inner_type(source) == inner_type(dest)) and dest.rotatable and source.direction ~= dest.direction
      and paste_compatible_rotation(source, dest) then
    local prev_dir = dest.direction
    local ok_rot = pcall(function()
      dest.direction = source.direction
      if dest.direction ~= source.direction or rotation_collides(dest, prev_dir) then
        dest.direction = prev_dir
      end
    end)
    if ok_rot and dest.direction == source.direction then
      rotated = true
    else
      pcall(function() dest.direction = prev_dir end)
    end
  end
  if not ok and not rotated then
    was.destroy()
    if cmd.drag ~= 1 then
      transport.send_now({ t = "ui_sfx", s = "cannot-build" })
      puppet.message("Can't paste those settings here")
    end
    return
  end
  local has_removed = type(removed) == "table" and next(removed) ~= nil
  if not rotated and not has_removed and paste_sig(dest) == before_sig then
    was.destroy()
    -- A pair only the engine was asked about, and it took nothing: Factorio can't paste these.
    if not strict and cmd.drag ~= 1 then
      transport.send_now({ t = "ui_sfx", s = "cannot-build" })
      puppet.message("Can't paste those settings here")
    end
    return
  end
  -- Items the old settings held (an assembler's ingredients) come back to the character if it reaches the machine.
  for _, stack in pairs(ok and removed or {}) do
    stacks.give_back(c, was, stack.name, stack.count, stack.quality, dest)
  end
  was.destroy()
  tracker.settings_changed(dest, operation, by ~= nil and not rotated)
  screens.refresh()
  transport.send_now({ t = "ui_sfx", s = "entity-settings-pasted" })
end

-- 2.1.7's LuaEntity.flip, Factorio's own H / V: over the map's vertical or horizontal axis, so an
-- east-facing inserter's H turns it west and keeps its V facing east (2.1.24, a headless check; the
-- mirroring toggle alone flipped it over its own axis, which is V for one facing east or west), an
-- underground belt swaps its ends, ghosts flip too. True when it flipped, false when the entity can't
-- be, nil without the call. QOL-GAPS B6.
local function engine_flip(e, horizontal)
  local ok, done = pcall(function() return e.flip({ horizontal = horizontal }) end)
  if ok then
    return done == true
  end
  return nil
end

-- {u, p, x, y, v}: flips an entity, H or (v = 1) V, as Factorio does (engine_flip). Without
-- LuaEntity.flip, or with /f3d-perf engine_flip off: its `mirroring` toggled, and V also turns it
-- half way, as before.
function M.flip(cmd)
  local c = puppet.get()
  local e = c and target(c, cmd)
  if not e then
    return
  end
  if e.type ~= "entity-ghost" and not puppet.remote_view(c) and not puppet.can_reach(c, e) then
    return puppet.refuse("Out of reach")
  end
  local ok
  if perf.on("engine_flip") then
    ok = engine_flip(e, cmd.v ~= 1)
  end
  if ok == nil then
    ok = pcall(function()
      local before = e.mirroring
      e.mirroring = not before
      -- Entities that can't be flipped (2.x flips fluid-box machines) keep their state.
      assert(e.mirroring ~= before, "not flippable")
      if cmd.v == 1 and e.rotatable then
        e.direction = (e.direction + 8) % 16
      end
    end)
  end
  if not ok then
    return puppet.refuse_any("This can't be flipped")
  end
  tracker.everyone(tracker.changed, e)
  -- An underground's other end turns with it.
  local okn, other = pcall(function() return e.type == "underground-belt" and e.neighbours or nil end)
  if okn and other and other.valid then
    tracker.everyone(tracker.changed, other)
  end
end

-- A power switch whose enable/disable condition the circuit network (wired to it) or the logistic
-- network (connected, with one there) decides: its window's switch is greyed (Factorio 2.1's words).
local function switch_controlled(e)
  local b = e.get_control_behavior()
  if not b then
    return false
  end
  if b.circuit_enable_disable then
    for _, id in pairs({ defines.wire_connector_id.circuit_red, defines.wire_connector_id.circuit_green }) do
      local ok, net = pcall(function() return e.get_circuit_network(id) end)
      if ok and net then
        return true
      end
    end
  end
  if b.connect_to_logistic_network then
    local ok, net = pcall(function() return e.force.find_logistic_network_by_position(e.position, e.surface) end)
    return ok and net ~= nil
  end
  return false
end

-- {u, p, x, y}: Factorio's "Toggle entity" (`toggle-entity`, unbound by default) on the entity under
-- the mouse. It works the switch the entity's own window has, not LuaEntity::disabled_by_script: a
-- constant combinator's on/off (its control behaviour's `enabled`), a power switch's
-- (`power_switch_state`) and a locomotive's train between automatic and manual (`manual_mode`), the
-- three players report 2.0's control taking (not checked in a game). Anything else is left as it is,
-- without a word. A power switch the circuit or logistic network controls, or a frozen entity, keeps
-- its state, as 2.1's window greys its switch then (2.1 changelog).
function M.toggle_entity(cmd)
  local c = puppet.get()
  local e = c and target(c, cmd)
  if not e then
    return
  end
  local t = e.type
  if t ~= "constant-combinator" and t ~= "power-switch" and t ~= "locomotive" then
    return
  end
  if not puppet.remote_view(c) and not puppet.can_reach(c, e) then
    return puppet.message("Out of reach")
  end
  local okf, frozen = pcall(function() return e.frozen end)
  if okf and frozen then
    return puppet.message("Frozen")
  end
  if t == "constant-combinator" then
    local b = e.get_control_behavior() or e.get_or_create_control_behavior()
    b.enabled = not b.enabled
  elseif t == "power-switch" then
    if switch_controlled(e) then
      return puppet.message("Controlled by circuit network")
    end
    e.power_switch_state = not e.power_switch_state
  else
    local train = e.train
    if not train then
      return
    end
    train.manual_mode = not train.manual_mode
  end
  tracker.everyone(tracker.changed, e)
  screens.refresh()
end

---------------------------------------------------------------------------------------------
-- The clipboard (Ctrl+C, Ctrl+X, Ctrl+V) and blueprints from an area (Alt+B; `to`: into that
-- blueprint, the blueprint window's "Select new contents")

local function clipboard()
  local s = storage.f3d
  if not (s.clipboard and s.clipboard.valid) then
    s.clipboard = game.create_inventory(1)
  end
  return s.clipboard[1]
end

-- The command's area, or nil with why (no side over world.MAX_AREA tiles).
local function area_of(cmd)
  return world.area_in(cmd)
end

local fluid_connections

local function clip_signal_name(f)
  if type(f) ~= "table" then
    return type(f) == "string" and f ~= "" and f or nil
  end
  local v = f.value or f
  if type(v) == "table" then
    local name = v.name
    if type(name) == "string" and name ~= "" then
      return name
    end
  end
  local name = f.name
  return type(name) == "string" and name ~= "" and name or nil
end

local function clip_extra(b, proto)
  local x = {}
  local t = proto.type
  if t == "underground-belt" or t == "linked-belt" then
    x.u = b.type == "output" and "o" or "i"
  end
  if b.mirror then
    x.f = 1
  end
  local rname = type(b.recipe) == "table" and b.recipe.name or b.recipe
  if type(rname) == "string" and rname ~= "" then
    x.ai = { "recipe", rname }
    if t == "assembling-machine" or t == "furnace" then
      local ok_r, rec_proto = pcall(function() return prototypes.recipe[rname] end)
      if ok_r and rec_proto then
        local mask = 0
        local in_fluids, out_fluids = {}, {}
        for _, ing in pairs(rec_proto.ingredients or {}) do
          if ing.type == "fluid" then
            mask = bit32.bor(mask, 1)
            in_fluids[#in_fluids + 1] = ing.name
          end
        end
        for _, prod in pairs(rec_proto.products or {}) do
          if prod.type == "fluid" then
            mask = bit32.bor(mask, 2)
            out_fluids[#out_fluids + 1] = prod.name
          end
        end
        if mask > 0 then
          x.fa = mask
          local conns = fluid_connections and fluid_connections(proto) or nil
          if conns then
            local fc = {}
            local ii, oi = 1, 1
            for _, c in ipairs(conns) do
              if not ((c[4] == "i" and bit32.band(mask, 1) == 0) or (c[4] == "o" and bit32.band(mask, 2) == 0)) then
                local fl = ""
                if c[4] == "i" and in_fluids[ii] then
                  fl = in_fluids[ii]
                  ii = ii + 1
                elseif c[4] == "o" and out_fluids[oi] then
                  fl = out_fluids[oi]
                  oi = oi + 1
                elseif c[4] == "b" then
                  fl = in_fluids[1] or out_fluids[1] or ""
                end
                fc[#fc + 1] = { c[1], c[2], c[3], c[4], fl }
              end
            end
            if #fc > 0 then
              x.fc = fc
            end
          end
        end
      end
    end
  elseif type(b.filters) == "table" then
    local names = {}
    for _, f in pairs(b.filters) do
      local name = clip_signal_name(f)
      if name then
        names[#names + 1] = name
      end
    end
    if #names > 0 then
      local first = table.remove(names, 1)
      x.ai = { "item", first, #names > 0 and names or nil }
    end
  elseif b.filter ~= nil then
    local fname = clip_signal_name(b.filter)
    if fname then
      x.ai = { "item", fname }
    end
  elseif type(b.request_filters) == "table" then
    local names, seen = {}, {}
    local rf = b.request_filters
    local sections = rf.sections or { { filters = rf } }
    for _, sec in pairs(sections) do
      if type(sec) == "table" and sec.active ~= false then
        for _, f in pairs(sec.filters or {}) do
          local name = clip_signal_name(f)
          if name and not seen[name] then
            seen[name] = true
            names[#names + 1] = name
            if #names >= 4 then
              break
            end
          end
        end
      end
      if #names >= 4 then
        break
      end
    end
    if #names > 0 then
      local first = table.remove(names, 1)
      x.ai = { "item", first, #names > 0 and names or nil }
    end
  end
  if not x.ai and type(b.items) == "table" then
    local names, seen = {}, {}
    for k, v in pairs(b.items) do
      local name = type(k) == "string" and k or (type(v) == "table" and ((v.id and v.id.name) or v.name))
      if type(name) == "string" and name ~= "" and not seen[name] then
        seen[name] = true
        names[#names + 1] = name
        if #names >= 4 then
          break
        end
      end
    end
    if #names > 0 then
      local first = table.remove(names, 1)
      x.ai = { "item", first, #names > 0 and names or nil }
    end
  end
  return next(x) and x or nil
end

-- Bytes of entities a part of `clip` holds at most. Whole, a copy of about 3,000 buildings is over UDP's 65,507
-- bytes and never arrived, while a cut took them down all the same. A client that doesn't say `clp` in its hello
-- (before 0.3.4) can't join parts: it gets the copy whole, up to CLIP_WHOLE_BYTES.
M.CLIP_PART_BYTES = 20000
M.CLIP_WHOLE_BYTES = 65000
local TOO_BIG = "That copy is too big for this version of Zenith: copy smaller areas, or update Zenith"

-- The number the client gave the copy that the clipboard now holds (`copy`, `clip_cycle`: `q`), on every `clip`:
-- by it the client knows this copy from an older one still on its way.
local function clip_number(q)
  q = tonumber(q)
  return q and q >= 1 and q <= 0x7fffffff and math.floor(q) or nil
end

-- Queues `clip` with these entities (each its JSON text), in parts when it is too big for one. `g`: the number of
-- the `clip_get` it answers. Nil when the client got none of it: an older client and a copy too big for it, which
-- gets an empty clipboard instead (it would show the copy before, and build this one).
local function send_clip_texts(texts, g)
  local s = storage.f3d
  local client = s.client
  if not client then
    return nil
  end
  local tail = (s.clip_q and string.format(',"q":%d', s.clip_q) or "") .. (g and string.format(',"g":%d', g) or "")
  local function send(first, last, head)
    transport.send_reliable_priority({ t = "clip", __text = head .. tail .. ',"l":[' .. table.concat(texts, ",", first, last) .. "]" })
  end
  local cuts, size, all = { 0 }, 0, 0  -- the last entity of each part, after a 0
  for i, text in ipairs(texts) do
    local b = #text + 1
    if size > 0 and size + b > M.CLIP_PART_BYTES then
      cuts[#cuts + 1] = i - 1
      size = 0
    end
    size, all = size + b, all + b
  end
  cuts[#cuts + 1] = #texts
  local parts = #cuts - 1
  if parts == 1 or not client.clp then
    if all > M.CLIP_WHOLE_BYTES then
      send(1, 0, "")
      return nil
    end
    send(1, #texts, "")
    return true
  end
  for i = 1, parts do
    send(cuts[i] + 1, cuts[i + 1], string.format(',"part":%d,"parts":%d', i, parts))
  end
  return true
end

-- The clipboard's entities for the client to draw while pasting: [[proto id, x, y, d, extra?], ...],
-- positions relative to the blueprint's centre in 1/256 tiles.
-- The blueprint keeps the copied entities at their map positions (2.1.23), so they are moved to
-- be around the middle of their footprints, where Factorio holds a blueprint at the cursor.
-- Adds the entities' rows to clip.l, their footprints to its bounds; keep(position): which of them.
local function clip_rows(clip, entities, keep)
  local l = clip.l
  local x1, y1, x2, y2 = clip.x1, clip.y1, clip.x2, clip.y2
  for _, b in pairs(entities) do
    local id = registry.entity_id(b.name)
    if id > 0 and (not keep or keep(b.position)) then
      local proto = prototypes.entity[b.name]
      local w, h = proto.tile_width, proto.tile_height
      if (b.direction or 0) % 8 == 4 then
        w, h = h, w
      end
      x1, x2 = math.min(x1, b.position.x - w / 2), math.max(x2, b.position.x + w / 2)
      y1, y2 = math.min(y1, b.position.y - h / 2), math.max(y2, b.position.y + h / 2)
      local entry = { id, b.position.x, b.position.y, b.direction or 0 }
      local extra = clip_extra(b, proto)
      if extra then
        entry[5] = extra
      end
      l[#l + 1] = entry
    end
  end
  clip.x1, clip.y1, clip.x2, clip.y2 = x1, y1, x2, y2
end

local function new_clip()
  return { l = {}, x1 = math.huge, y1 = math.huge, x2 = -math.huge, y2 = -math.huge }
end

-- Rows `from` to `to` of a clip as JSON text, each in its row's place, their positions from the middle of it all.
local function clip_texts(clip, from, to)
  local l = clip.l
  local cx, cy = (clip.x1 + clip.x2) / 2, (clip.y1 + clip.y2) / 2
  for i = from, to do
    local e = l[i]
    l[i] = string.format("[%d,%d,%d,%d", e[1], world.fixed(e[2] - cx), world.fixed(e[3] - cy), e[4])
      .. (e[5] and "," .. helpers.table_to_json(e[5]) or "") .. "]"
  end
end

-- Returns true when the client can paste it, false when nothing in it is an entity it knows (a floor alone), nil
-- when it is too big for an older client.
local function send_clip(bp, g)
  local clip = new_clip()
  local ok, entities = pcall(function() return bp.get_blueprint_entities() end)
  clip_rows(clip, ok and entities or {})
  clip_texts(clip, 1, #clip.l)
  return send_clip_texts(clip.l, g) and #clip.l > 0
end

-- B3, the clipboard history: Factorio keeps a player's last 20 copies (Ctrl+C / Ctrl+X) with the map
-- (wiki, Copy and paste), and while pasting cycle-clipboard-forwards / backwards (Shift+mouse wheel)
-- step through them. LuaPlayer's clipboard (add_to_clipboard, activate_paste) is a player's, and the
-- bridge's character has no player, so the mod keeps them: a script inventory of CLIP_HISTORY
-- blueprints used as a ring, the newest at `clip_head`, `clip_count` of them filled, and `clip_at`
-- how many copies back from the newest the one in `clipboard` (what Ctrl+V pastes) is.
-- /f3d-perf clip_history off: one clipboard, as before.
local CLIP_HISTORY = 20
M.CLIP_HISTORY = CLIP_HISTORY

local function clip_history()
  local s = storage.f3d
  if not (s.clip_history and s.clip_history.valid) then
    s.clip_history = game.create_inventory(CLIP_HISTORY)
    s.clip_head, s.clip_count, s.clip_at = 0, 0, 0
    -- A save from before the history: its one copy starts it.
    local now = s.clipboard and s.clipboard.valid and s.clipboard[1]
    if now and now.valid_for_read and now.is_blueprint_setup() then
      s.clip_history[1].set_stack(now)
      s.clip_head, s.clip_count = 1, 1
    end
  end
  return s.clip_history
end

-- The history's slot `back` copies before the newest.
local function clip_slot(back)
  local s = storage.f3d
  return (s.clip_head - 1 - back) % CLIP_HISTORY + 1
end

-- A new copy (in the clipboard) becomes the newest, and the one Ctrl+V pastes.
local function remember_clip(stack)
  if not perf.on("clip_history") then
    return
  end
  local s = storage.f3d
  local hist = clip_history()
  local head = (s.clip_head or 0) % CLIP_HISTORY + 1
  hist[head].set_stack(stack)
  s.clip_head = head
  s.clip_count = math.min((s.clip_count or 0) + 1, CLIP_HISTORY)
  s.clip_at = 0
end

-- The copy the history has chosen back in the clipboard (a copy of nothing leaves it as it was, as
-- Factorio keeps its clipboard): true when there is one.
local function restore_clip(stack)
  local s = storage.f3d
  if not perf.on("clip_history") or not (s.clip_history and s.clip_history.valid) or (s.clip_count or 0) == 0 then
    return false
  end
  stack.set_stack(s.clip_history[clip_slot(s.clip_at or 0)])
  return stack.valid_for_read
end

local BP_OPTIONS = { include_modules = true, include_station_names = true, include_trains = true, include_fuel = true }

-- Sets the stack up as a blueprint of the area.
local function make_blueprint(stack, surface, force, area)
  stack.set_stack({ name = "blueprint", count = 1 })
  local spec = { surface = surface, force = force, area = area }
  for k, v in pairs(BP_OPTIONS) do
    spec[k] = v
  end
  stack.create_blueprint(spec)
end

-- Takes out of a fresh blueprint of an area what the force doesn't see (create_blueprint has no skip_fog_of_war). Its
-- entities are still at their places on the map (2.1.23). The wires and couplings between those that stay are kept.
local function drop_hidden(stack, surface)
  local function seen(p)
    return map.in_view(surface, math.floor((p.x or p[1]) / 32), math.floor((p.y or p[2]) / 32))
  end
  local entities, tiles = {}, {}
  local number = {}
  for _, b in pairs(stack.get_blueprint_entities() or {}) do
    if seen(b.position) then
      entities[#entities + 1] = b
      number[b.entity_number] = #entities
    end
  end
  for i, b in ipairs(entities) do
    b.entity_number = i
    if b.wires then
      local wires = {}
      for _, w in pairs(b.wires) do
        if number[w[1]] and number[w[3]] then
          wires[#wires + 1] = { number[w[1]], w[2], number[w[3]], w[4] }
        end
      end
      b.wires = #wires > 0 and wires or nil
    end
    local coupled = b.stock_connections
    if coupled then
      local front, back = number[coupled.front or 0], number[coupled.back or 0]
      b.stock_connections = (front or back) and { stock = i, front = front, back = back } or nil
    end
  end
  for _, tile in pairs(stack.get_blueprint_tiles() or {}) do
    if seen(tile.position) then
      tiles[#tiles + 1] = tile
    end
  end
  stack.set_stack({ name = "blueprint", count = 1 })
  if #entities > 0 then
    stack.set_blueprint_entities(entities, false) -- (their places as they are: the tiles beside them keep theirs)
  end
  if #tiles > 0 then
    stack.set_blueprint_tiles(tiles)
  end
end

-- What a copy may hold: the game makes the blueprint in one go (its own C++), and one partly under the fog of war is
-- gone through in Lua at once.
local MAX_COPY = 50000
local MAX_HIDDEN = 2000
-- More of the force's things than this, or a bigger area than area_jobs.AT_ONCE, and the copy is made in slices.
local COPY_AT_ONCE = 500

-- The copy is in `stack`: into the clipboard's history or the inventory, and a cut's marks. `job`: the big copy that made
-- it, whose place among the jobs was `at`; its rows go to the client a slice at a time (`send`), but not to an older one,
-- which has to have them in one message.
local function copied(c, cmd, surface, area, stack, job, at)
  if cmd.bp == 1 then
    M.copy_to_blueprint(c, cmd, stack)
    return
  end
  remember_clip(stack)
  local client = storage.f3d.client
  local pastes
  if job and client and client.clp then
    job.send = 1
    pastes = #job.clip.l > 0
  else
    pastes = send_clip(stack)
  end
  if pastes == nil then
    puppet.refuse_any(TOO_BIG)
  end
  if cmd.cut ~= 1 then
    return
  elseif not pastes then
    return puppet.refuse_any(pastes == nil and "Nothing was cut: Zenith couldn't paste it again"
      or "Nothing was cut: Zenith can't paste a floor alone. Use the deconstruction planner")
  end
  -- (A big one's undo entry was told as it began: it is the marks' from here.)
  local told = job and { entry = job.entry, h = job.h, at = at } or {}
  if job then
    job.entry, job.h = nil, nil
  end
  area_jobs.start(surface, c.force, "decon", area, told)
end

-- No copy came of it: the clipboard keeps the one it had.
local function no_copy(cmd, stack, why)
  stack.clear()
  if cmd.bp ~= 1 then
    if restore_clip(stack) then
      send_clip(stack)
    else
      send_clip_texts({})
    end
  end
  if why then
    puppet.refuse_any(why)
  end
end

-- Nothing was copied (it has been said why): the client gets the clipboard as it is, also when a big copy it was waiting for
-- has just been dropped.
local function kept(cmd)
  if cmd.bp == 1 then
    return
  end
  local now = clipboard()
  if now.valid_for_read and now.is_blueprint_setup() then
    send_clip(now)
  else
    no_copy(cmd, now)
  end
end

local CLIP_ROWS = 300 -- rows of a big copy written in one go

-- (area_jobs.lua's big copies: a slice's rows, the end, and the rows' messages.)
area_jobs.copy = {
  slice = function(job, surface, force, area, keep)
    make_blueprint(job.stack[1], surface, force, area)
    if job.cmd.bp ~= 1 and job.stack[1].is_blueprint_setup() then
      clip_rows(job.clip, job.stack[1].get_blueprint_entities() or {}, keep)
    end
  end,
  finish = function(job, surface, force, at)
    local cmd = job.cmd
    local c = puppet.get()
    local stack = cmd.bp == 1 and history.scratch() or clipboard()
    if not (job.seen and c) then
      return no_copy(cmd, stack)
    end
    local area = { { job.x1, job.y1 }, { job.x2, job.y2 } }
    make_blueprint(stack, surface, force, area)
    if job.hidden and stack.is_blueprint_setup() then
      if stack.get_blueprint_entity_count() > MAX_HIDDEN then
        return no_copy(cmd, stack, "That is too much to copy at once with a part of it in the fog of war")
      end
      drop_hidden(stack, surface)
    end
    if not stack.is_blueprint_setup() then
      return no_copy(cmd, stack, "Nothing to copy there")
    end
    copied(c, cmd, surface, area, stack, job, at)
    if cmd.bp == 1 then
      stack.clear()
    end
  end,
  -- The end above failed: the client gets the clipboard it had.
  failed = function(job)
    no_copy(job.cmd, job.cmd.bp == 1 and history.scratch() or clipboard(), "The copy failed")
  end,
  -- Writes the next of the rows, and once all are written they go out together; its price in units.
  send = function(job)
    local l = job.clip.l
    local to = math.min(#l, job.send + CLIP_ROWS - 1)
    clip_texts(job.clip, job.send, to)
    if to < #l then
      job.send = to + 1
    else
      send_clip_texts(l)
      job.send = nil
    end
    return math.ceil(CLIP_ROWS / 4)
  end,
}

-- {x1, y1, x2, y2, cut, bp}: copies the area into the clipboard (cut = 1 also marks it for
-- deconstruction, as Factorio's cut does), or with bp = 1 makes a new blueprint of it in the main
-- inventory.
function M.copy(cmd)
  local c = puppet.get()
  if not c then
    return
  end
  local waiting = area_jobs.copying()
  area_jobs.drop_copy()
  if cmd.bp ~= 1 then
    storage.f3d.clip_q = clip_number(cmd.q)  -- (a copy of nothing too: the answer is to this one)
  elseif waiting then
    storage.f3d.clip_q = nil
    no_copy({}, clipboard())  -- (Alt+B's selection ended a big copy that wasn't made yet)
  end
  local area, why = area_of(cmd)
  if not area then
    kept(cmd)
    return puppet.refuse_any(why)
  end
  local surface, force = puppet.surface(c), c.force
  local count = surface.count_entities_filtered({ area = area, force = force, limit = MAX_COPY + 1 })
  if count > MAX_COPY then
    kept(cmd)
    return puppet.refuse_any("That is too much to copy at once (at most " .. MAX_COPY .. " things)")
  end
  if cmd.bp ~= 1 and perf.on("clip_history") then
    clip_history()  -- (made before the clipboard is written: an older save's copy starts it)
  end
  local big = perf.on("area_slices") and (count > COPY_AT_ONCE or not area_jobs.small(area))
  local seen
  if not big then
    seen = area_jobs.look(surface, force, area)
  end
  if big or seen == "wait" then
    if cmd.bp ~= 1 then
      -- Nothing to paste until it is made. (A client that numbers its copies has emptied its own already, and waits.)
      clipboard().clear()
      if not storage.f3d.clip_q then
        send_clip_texts({})
      end
    end
    return area_jobs.start_copy(surface, force, area, { clip = new_clip(),
      cmd = { bp = cmd.bp == 1 and 1 or nil, cut = cmd.cut == 1 and cmd.bp ~= 1 and 1 or nil, to = tonumber(cmd.to),
        no = tonumber(cmd.no) } })
  end
  if seen == "none" or seen == "dark" then
    return kept(cmd)
  end
  -- Alt+B (bp = 1) makes its blueprint in the scratch stack (history.lua's): Factorio's clipboard
  -- isn't touched by it.
  local scratch = cmd.bp == 1 and perf.on("clip_history")
  local stack = scratch and history.scratch() or clipboard()
  make_blueprint(stack, surface, force, area)
  if seen == "some" and stack.is_blueprint_setup() then
    drop_hidden(stack, surface)
  end
  if not stack.is_blueprint_setup() then
    stack.clear()
    if not scratch then -- (Alt+B's: the clipboard wasn't touched, so the client's isn't either)
      if restore_clip(stack) then
        send_clip(stack)
      else
        send_clip_texts({})
      end
    end
    return puppet.refuse_any("Nothing to copy there")
  end
  copied(c, cmd, surface, area, stack)
  if scratch then
    stack.clear()
  end
end

-- Q11: sends the saved clipboard entry on join / handshake so Ctrl+V and Shift+wheel cycling work
-- immediately after reconnecting to a save that already has a clipboard. `g`: as send_clip_texts'. True when
-- there was one to send.
function M.send_initial_clip(g)
  local s = storage.f3d
  if s and area_jobs.copying() then
    return true -- (a big one still being made comes by itself; the history's newest is not it)
  end
  local stack = s and s.clipboard and s.clipboard.valid and s.clipboard[1]
  if stack and stack.valid_for_read and stack.is_blueprint_setup() then
    send_clip(stack, g)
    return true
  end
  if perf.on("clip_history") and s and s.clip_history and s.clip_history.valid and (s.clip_count or 0) > 0 then
    local hist_stack = s.clip_history[clip_slot(s.clip_at or 0)]
    if hist_stack and hist_stack.valid_for_read and hist_stack.is_blueprint_setup() then
      local dst = clipboard()
      dst.set_stack(hist_stack)
      if dst.valid_for_read and dst.is_blueprint_setup() then
        send_clip(dst, g)
        return true
      end
    end
  end
  return false
end

-- {q?}: the clipboard once more, for a client whose copy hasn't arrived (`q`: that copy's number). An answer with
-- another copy's `q` tells it that the game never made that one. A big one still being made: `w` 1, wait.
function M.clip_get(cmd)
  local g = clip_number(cmd.q)
  if area_jobs.copying() then
    transport.send_reliable_priority({ t = "clip", l = {}, w = 1, q = storage.f3d.clip_q, g = g })
    return
  end
  if not M.send_initial_clip(g) then
    send_clip_texts({}, g)
  end
end

-- {s}: while pasting, the next (s = 1, cycle-clipboard-forwards: the copy made after it, round to the
-- oldest) or previous (s = -1, backwards: the one made before) copy in the history goes into the
-- clipboard, and its entities to the client (`clip`).
-- A step that changes nothing is answered too when the client numbered it: its clicks wait for the answer.
function M.clip_cycle(cmd)
  local s = storage.f3d
  local n = 0
  if perf.on("clip_history") then
    clip_history()
    n = s.clip_count or 0
    if n == 0 then
      puppet.message("The clipboard is empty")
    end
  end
  if n == 0 then
    if clip_number(cmd.q) then
      M.clip_get(cmd)
    end
    return
  end
  area_jobs.drop_copy()
  s.clip_q = clip_number(cmd.q)
  local step = tonumber(cmd.s) == -1 and 1 or -1
  s.clip_at = ((s.clip_at or 0) + step) % n
  local stack = clipboard()
  stack.set_stack(s.clip_history[clip_slot(s.clip_at)])
  if send_clip(stack) == nil then
    puppet.refuse_any(TOO_BIG)
  end
end

-- Alt+B's selection (`copy` with bp = 1) from the blueprint made in `stack`: into the main inventory,
-- or with `to` into that blueprint. When `no` names one that has left the inventory, a new one keeps the selection.
function M.copy_to_blueprint(c, cmd, stack)
  local main = c.get_main_inventory()
  local slot, index
  local to = math.floor(tonumber(cmd.to) or 0)
  local gone = false
  if to ~= 0 then
    if M.blueprint_stack then
      slot, index = M.blueprint_stack(c, to, cmd.no)
    end
    gone = not slot and (tonumber(cmd.no) or 0) > 0
  end
  if to ~= 0 and not gone then
    -- Select new contents: into that blueprint (a main slot, or -1 the library one), keeping its
    -- name and description. With `no` (its item number) wherever it is in the inventory now.
    if not (slot and slot.valid_for_read and slot.is_blueprint) then
      return puppet.refuse_any("That isn't a blueprint")
    end
    local label = slot.label
    local _, description = pcall(function() return slot.blueprint_description end)
    slot.set_stack(stack)
    slot.label = label
    pcall(function() slot.blueprint_description = description end)
    puppet.send_inventory_now()
    transport.send_reliable_priority({ t = "bp_ok", q = 0, i = index, item = "blueprint", new = 1 })
    return puppet.message("Blueprint contents replaced")
  end
  if main then
    slot, index = main.find_empty_stack()
  end
  if not slot then
    return puppet.refuse_any("Inventory full")
  end
  slot.set_stack(stack)
  puppet.send_inventory_now()
  -- Its slot, so the client can open the blueprint's window as Factorio does after a selection.
  transport.send_reliable_priority({ t = "bp_ok", q = 0, i = index or 0, item = "blueprint", new = 1 })
  return puppet.message(gone and "That blueprint isn't in the inventory any more: a new one was added"
    or "Blueprint added to the inventory")
end

-- True when the client draws another copy than the clipboard holds (`q` on `paste`: the number of the copy it
-- draws, 0 for one that came without). A step through the history lost or overtaken on the way does that: nothing is
-- built then, and the clipboard goes to the client again. An older client says no `q`.
local function other_copy(cmd)
  if cmd.q == nil or clip_number(cmd.q) == storage.f3d.clip_q then
    return false
  end
  M.clip_get(cmd)
  puppet.refuse_any("The clipboard has changed: click again to paste it")
  return true
end

-- {x, y, d, q?, bm? (0 normal, 1 forced, 2 super-forced; without it forced), m? (1: flipped east-west), st? (the
-- client's number for a drag: one undo entry for all of its pastes)}: the clipboard's ghosts, centred there, placed as a
-- held blueprint's (planners.lua place_blueprint).
-- /f3d-perf paste_modes off: always forced, never flipped, each paste its own undo entry, as before.
function M.paste(cmd)
  local c = puppet.get()
  local at = c and position_of(cmd)
  local s = storage.f3d
  if not at then
    return
  end
  if other_copy(cmd) then
    return
  end
  local stack = s.clipboard and s.clipboard.valid and s.clipboard[1]
  if not (stack and stack.valid_for_read and stack.is_blueprint_setup()) then
    return puppet.refuse_any("The clipboard is empty")
  end
  if not map.check_charted(c, at) then
    return
  end
  local how = perf.on("paste_modes") and cmd or { d = cmd.d }
  local ghosts = M.place_blueprint(c, stack, { at.x, at.y }, how)
  if ghosts and #ghosts == 0 then
    puppet.refuse_any("Nothing to place there")
  end
end

---------------------------------------------------------------------------------------------
-- Alt-mode (Alt), the old way: what each machine near the focus shows over itself, listed once a
-- second up to ALT_MAX. Only for clients from before issue #9 (0.1.1), which send `alt`; newer ones
-- read the icons from the entity records (alt_mode.lua) and never ask.

local ALT_TYPES = {
  "assembling-machine", "furnace", "rocket-silo", "inserter", "loader", "loader-1x1", "splitter",
  "lane-splitter", "logistic-container", "mining-drill",
}
local alt_types

-- {on}: Alt-mode on or off. While on, `ai` lists the icons near the focus once a second.
function M.alt(cmd)
  local s = storage.f3d
  s.alt = cmd.on == 1 or nil
  s.alt_due = game.tick
end

function M.tick()
  local s = storage.f3d
  if not s.alt or game.tick < (s.alt_due or 0) then
    return
  end
  s.alt_due = game.tick + ALT_INTERVAL
  if not alt_types then
    alt_types = {}
    for _, t in ipairs(ALT_TYPES) do
      for _, proto in pairs(prototypes.entity) do
        if proto.type == t then
          alt_types[#alt_types + 1] = t
          break
        end
      end
    end
  end
  local f = s.focus
  local l = {}
  local found = world.surface().find_entities_filtered({
    area = { { f.x - f.r, f.y - f.r }, { f.x + f.r, f.y + f.r } }, type = alt_types,
  })
  for _, e in pairs(teams.only(found, true)) do
    if #l >= ALT_MAX then
      break
    end
    local icon = e.unit_number and alt_mode.icon(e)
    if icon then
      l[#l + 1] = { e.unit_number, icon[1], icon[2], icon[3] }
    end
  end
  transport.send_now({ t = "ai", l = l })
end

---------------------------------------------------------------------------------------------
-- Statistics (P, K, and an electric pole's network)

local PRECISIONS = { "five_seconds", "one_minute", "ten_minutes", "one_hour", "ten_hours", "fifty_hours",
  "two_hundred_fifty_hours", "one_thousand_hours" }
local GRAPH_POINTS = 60 -- of the 300 samples each time scale keeps
local GRAPH_MAX = 8 -- lines
local QUALITY_STATS = { item = true, build = true, kill = true, electric = true }

local function sum_over(flows, f)
  local total = 0
  for _, flow in ipairs(flows) do
    total = total + f(flow)
  end
  return total
end

-- Quality prototype names in Factorio's level order (fallback: {"normal"}).
local function stats_qualities()
  local ok, quals = pcall(function() return prototypes.quality end)
  if not ok or type(quals) ~= "table" then
    return { "normal" }
  end
  local list = {}
  for name, proto in pairs(quals) do
    local ok_h, hidden = pcall(function() return proto.hidden end)
    if not (ok_h and hidden) then
      local ok_l, lvl = pcall(function() return proto.level end)
      list[#list + 1] = { name, ok_l and tonumber(lvl) or 0 }
    end
  end
  if #list == 0 then
    return { "normal" }
  end
  table.sort(list, function(a, b)
    if a[2] ~= b[2] then
      return a[2] < b[2]
    end
    return a[1] < b[1]
  end)
  local out = {}
  for i, q in ipairs(list) do
    out[i] = q[1]
  end
  return out
end

-- Wire key for a (name, quality) pair: plain name for normal quality, "name@quality" otherwise.
local function stat_key(name, qual)
  if qual and qual ~= "" and qual ~= "normal" then
    return name .. "@" .. qual
  end
  return name
end

local function parse_stat_key(key)
  local at = string.find(key, "@", 1, true)
  if at then
    return string.sub(key, 1, at - 1), string.sub(key, at + 1)
  end
  return key, "normal"
end

local function flow_id(name, qual, supports_q)
  if supports_q and qual and qual ~= "" and qual ~= "normal" then
    return { name = name, quality = qual }
  end
  return name
end

-- Safely reads LuaFlowStatistics.{input,output,storage}_quality_counts when 2.1 exposes them.
local function quality_counts_map(flow, field)
  local ok, m = pcall(function() return flow[field] end)
  return (ok and type(m) == "table") and m or nil
end

local function safe_count(flow, method, id)
  local ok, v = pcall(function() return flow[method](id) end)
  return (ok and type(v) == "number") and v or 0
end

local function safe_flow(flow, id, category, precision, sample)
  local params = { name = id, category = category, precision_index = precision }
  if sample then
    params.sample_index = sample
  end
  local ok, v = pcall(function() return flow.get_flow_count(params) end)
  return (ok and type(v) == "number") and v or 0
end

-- [[key, in per minute, out per minute, in total, out total], ...] from flow statistics (summed
-- over several surfaces' when there are several), most first (by all-time totals when `by_total`:
-- Factorio's "All"). `q_mode`: "separate" (default, each (name, quality) its own row with
-- "name@quality" for non-normal), "merged" (all qualities summed per prototype), or a quality name.
local function flow_rows(flows, precision, by_total, supports_q, q_mode)
  q_mode = (type(q_mode) == "string" and q_mode ~= "") and q_mode or "separate"
  local rows = {}
  if not supports_q then
    local names = {}
    for _, flow in ipairs(flows) do
      for name in pairs(flow.input_counts) do
        names[name] = true
      end
      for name in pairs(flow.output_counts) do
        names[name] = true
      end
    end
    for name in pairs(names) do
      local rate_in = sum_over(flows, function(f) return f.get_flow_count({ name = name, category = "input", precision_index = precision }) end)
      local rate_out = sum_over(flows, function(f) return f.get_flow_count({ name = name, category = "output", precision_index = precision }) end)
      rows[#rows + 1] = { name, rate_in, rate_out, sum_over(flows, function(f) return f.get_input_count(name) end),
        sum_over(flows, function(f) return f.get_output_count(name) end) }
    end
  elseif q_mode == "merged" then
    local names, quals = {}, stats_qualities()
    for _, flow in ipairs(flows) do
      for name in pairs(flow.input_counts) do
        names[name] = true
      end
      for name in pairs(flow.output_counts) do
        names[name] = true
      end
      for _, field in ipairs({ "input_quality_counts", "output_quality_counts" }) do
        local qm = quality_counts_map(flow, field)
        if qm then
          for _, by_name in pairs(qm) do
            if type(by_name) == "table" then
              for name in pairs(by_name) do
                names[name] = true
              end
            end
          end
        end
      end
    end
    for name in pairs(names) do
      local rate_in, rate_out, tot_in, tot_out = 0, 0, 0, 0
      for _, qual in ipairs(quals) do
        local id = flow_id(name, qual, true)
        rate_in = rate_in + sum_over(flows, function(f) return safe_flow(f, id, "input", precision) end)
        rate_out = rate_out + sum_over(flows, function(f) return safe_flow(f, id, "output", precision) end)
        tot_in = tot_in + sum_over(flows, function(f) return safe_count(f, "get_input_count", id) end)
        tot_out = tot_out + sum_over(flows, function(f) return safe_count(f, "get_output_count", id) end)
      end
      rows[#rows + 1] = { name, rate_in, rate_out, tot_in, tot_out }
    end
  else
    -- "separate" or a single quality name.
    local want_quals = q_mode == "separate" and stats_qualities() or { q_mode }
    local pairs_seen = {} -- key -> {name, qual}
    local base_names = {}
    local saw_qmap = false
    for _, flow in ipairs(flows) do
      for _, field in ipairs({ "input_quality_counts", "output_quality_counts" }) do
        local qm = quality_counts_map(flow, field)
        if qm then
          saw_qmap = true
          for _, qual in ipairs(want_quals) do
            local by_name = qm[qual]
            if type(by_name) == "table" then
              for name in pairs(by_name) do
                pairs_seen[stat_key(name, qual)] = { name, qual }
              end
            end
          end
        end
      end
      for name in pairs(flow.input_counts) do
        base_names[name] = true
      end
      for name in pairs(flow.output_counts) do
        base_names[name] = true
      end
    end
    for name in pairs(base_names) do
      for _, qual in ipairs(want_quals) do
        if qual == "normal" or not saw_qmap then
          local k = stat_key(name, qual)
          if not pairs_seen[k] then
            pairs_seen[k] = { name, qual }
          end
        end
      end
    end
    for key, pair in pairs(pairs_seen) do
      local name, qual = pair[1], pair[2]
      local id = flow_id(name, qual, true)
      local rate_in = sum_over(flows, function(f) return safe_flow(f, id, "input", precision) end)
      local rate_out = sum_over(flows, function(f) return safe_flow(f, id, "output", precision) end)
      local tot_in = sum_over(flows, function(f) return safe_count(f, "get_input_count", id) end)
      local tot_out = sum_over(flows, function(f) return safe_count(f, "get_output_count", id) end)
      if rate_in > 0 or rate_out > 0 or tot_in > 0 or tot_out > 0 then
        rows[#rows + 1] = { key, rate_in, rate_out, tot_in, tot_out }
      end
    end
  end
  table.sort(rows, function(a, b)
    local wa, wb = math.max(a[2], a[3]), math.max(b[2], b[3])
    if by_total then
      wa, wb = math.max(a[4], a[5]), math.max(b[4], b[5])
    end
    if wa ~= wb then
      return wa > wb
    end
    return a[1] < b[1]
  end)
  local out = {}
  for i = 1, math.min(#rows, STATS_MAX) do
    local r = rows[i]
    out[i] = { r[1], math.floor(r[2] * 100 + 0.5) / 100, math.floor(r[3] * 100 + 0.5) / 100, math.floor(r[4]), math.floor(r[5]) }
  end
  return out
end

-- [[key, [in...], [out...]], ...]: Factorio's graph lines, GRAPH_POINTS samples each, oldest first.
local function graph(flows, precision, names, supports_q, q_mode)
  q_mode = (type(q_mode) == "string" and q_mode ~= "") and q_mode or "separate"
  local out = {}
  local step = math.floor(300 / GRAPH_POINTS)
  local quals = (supports_q and q_mode == "merged") and stats_qualities() or nil
  for i = 1, math.min(#names, GRAPH_MAX) do
    local key = names[i]
    local pname, qual = parse_stat_key(key)
    if supports_q and q_mode ~= "separate" and q_mode ~= "merged" and not string.find(key, "@", 1, true) then
      qual = q_mode
    end
    local series = { {}, {} }
    -- A name the statistics don't know (or that isn't a prototype) gets no line.
    local ok = pcall(function()
      if key == "-" then
        error("none")
      end
      for c, category in ipairs({ "input", "output" }) do
        -- Each point averages the samples it stands for, oldest first.
        for p = GRAPH_POINTS, 1, -1 do
          local v = 0
          for k = 1, step do
            local sample = (p - 1) * step + k
            if quals then
              for _, q in ipairs(quals) do
                local id = flow_id(pname, q, true)
                v = v + sum_over(flows, function(f) return safe_flow(f, id, category, precision, sample) end)
              end
            else
              local id = flow_id(pname, qual, supports_q)
              v = v + sum_over(flows, function(f)
                return f.get_flow_count({ name = id, category = category, precision_index = precision, sample_index = sample })
              end)
            end
          end
          series[c][#series[c] + 1] = math.floor(v / step * 100 + 0.5) / 100
        end
      end
    end)
    if ok then
      out[#out + 1] = { key, series[1], series[2] }
    end
  end
  return out
end

-- An electric network's accumulators, Factorio's third panel: [[key, stored joules (averaged over
-- the time scale), stored joules now]], at most STATS_MAX. Statistics without storage give [].
local function storage_rows(flow, precision, q_mode)
  q_mode = (type(q_mode) == "string" and q_mode ~= "") and q_mode or "separate"
  local out = {}
  local ok, counts = pcall(function() return flow.storage_counts end)
  local qm = quality_counts_map(flow, "storage_quality_counts")
  if (not ok or type(counts) ~= "table") and not qm then
    return out
  end
  counts = (ok and type(counts) == "table") and counts or {}
  if q_mode == "merged" then
    local names, quals = {}, stats_qualities()
    for name in pairs(counts) do
      names[name] = true
    end
    if qm then
      for _, by_name in pairs(qm) do
        if type(by_name) == "table" then
          for name in pairs(by_name) do
            names[name] = true
          end
        end
      end
    end
    for name in pairs(names) do
      local avg, now = 0, 0
      for _, q in ipairs(quals) do
        local id = flow_id(name, q, true)
        avg = avg + safe_flow(flow, id, "storage", precision)
        now = now + safe_count(flow, "get_storage_count", id)
      end
      out[#out + 1] = { name, math.floor(avg + 0.5), math.floor(now + 0.5) }
      if #out >= STATS_MAX then
        break
      end
    end
    return out
  end
  local want_quals = q_mode == "separate" and stats_qualities() or { q_mode }
  local seen = {}
  if qm then
    for _, qual in ipairs(want_quals) do
      local by_name = qm[qual]
      if type(by_name) == "table" then
        for name in pairs(by_name) do
          seen[stat_key(name, qual)] = { name, qual }
        end
      end
    end
  end
  for name in pairs(counts) do
    for _, qual in ipairs(want_quals) do
      if qual == "normal" or not qm then
        local k = stat_key(name, qual)
        if not seen[k] then
          seen[k] = { name, qual }
        end
      end
    end
  end
  for key, pair in pairs(seen) do
    local id = flow_id(pair[1], pair[2], true)
    local avg = safe_flow(flow, id, "storage", precision)
    local now = safe_count(flow, "get_storage_count", id)
    if avg > 0 or now > 0 then
      out[#out + 1] = { key, math.floor(avg + 0.5), math.floor(now + 0.5) }
      if #out >= STATS_MAX then
        break
      end
    end
  end
  table.sort(out, function(a, b)
    if a[3] ~= b[3] then
      return a[3] > b[3]
    end
    return a[1] < b[1]
  end)
  return out
end

-- [[key, [stored...]], ...]: Factorio's accumulator graph lines, GRAPH_POINTS samples each, oldest first.
local function storage_graph(flow, precision, names, q_mode)
  q_mode = (type(q_mode) == "string" and q_mode ~= "") and q_mode or "separate"
  local out = {}
  local step = math.floor(300 / GRAPH_POINTS)
  local quals = q_mode == "merged" and stats_qualities() or nil
  for i = 1, math.min(#names, GRAPH_MAX) do
    local key = names[i]
    local pname, qual = parse_stat_key(key)
    if q_mode ~= "separate" and q_mode ~= "merged" and not string.find(key, "@", 1, true) then
      qual = q_mode
    end
    local series = {}
    local ok = pcall(function()
      if key == "-" then
        error("none")
      end
      for p = GRAPH_POINTS, 1, -1 do
        local v = 0
        for k = 1, step do
          local sample = (p - 1) * step + k
          if quals then
            for _, q in ipairs(quals) do
              v = v + safe_flow(flow, flow_id(pname, q, true), "storage", precision, sample)
            end
          else
            local id = flow_id(pname, qual, true)
            v = v + flow.get_flow_count({ name = id, category = "storage", precision_index = precision, sample_index = sample })
          end
        end
        series[#series + 1] = math.floor(v / step + 0.5)
      end
    end)
    if ok then
      out[#out + 1] = { key, series }
    end
  end
  return out
end

local SURFACE_STATS = {
  item = function(f, surface) return f.get_item_production_statistics(surface) end,
  fluid = function(f, surface) return f.get_fluid_production_statistics(surface) end,
  kill = function(f, surface) return f.get_kill_count_statistics(surface) end,
  build = function(f, surface) return f.get_entity_build_count_statistics(surface) end,
  pollution = function(_, surface) return game.get_pollution_statistics(surface) end,
}

-- The network's last update (LuaElectricNetwork.flow_last_tick, 2.1): what Factorio's three
-- summary bars show, in joules per tick: [consumption met, demand, production used, production
-- available, accumulators stored, accumulators' capacity]. nil where the API doesn't have it.
local function electric_flow(e)
  local ok, f = pcall(function()
    local net = e.electric_network
    if net and net.object_name == "LuaElectricSubNetwork" then
      net = net.parent_network
    end
    return net and net.flow_last_tick
  end)
  if not (ok and type(f) == "table") then
    return nil
  end
  local function n(v) return math.floor((tonumber(v) or 0) * 100 + 0.5) / 100 end
  local demand, avail = tonumber(f.maximum_consumption) or 0, tonumber(f.maximum_production) or 0
  return { n(demand * (tonumber(f.consumption_satisfaction) or 0)), n(demand),
    n(avail * (tonumber(f.production_satisfaction) or 0)), n(avail), n(f.accumulator_energy), n(f.accumulator_capacity) }
end

-- {kind ("item", "fluid", "kill", "build", "pollution", or "electric" with u, p, x, y of a pole),
-- prec (1-8, Factorio's time scales from 5 seconds to 1000 hours; 9 "All": the 1000 hour rates and
-- graph, rows chosen and ordered by all-time totals), si? (a surface index, 0 for all;
-- the character's by default), g? (names to draw graph lines for; [] for the busiest)}: `stats`
-- with the rows of that window.
function M.stats(cmd)
  local c = puppet.get()
  if not c then
    return
  end
  local kind = tostring(cmd.kind or "item")
  local prec = math.max(1, math.min(#PRECISIONS + 1, math.floor(tonumber(cmd.prec) or 2)))
  local precision = defines.flow_precision_index[PRECISIONS[math.min(prec, #PRECISIONS)]]
  local flows = {}
  local pole
  local si = c.surface.index
  if kind == "electric" then
    local e = target(c, cmd)
    pole = e
    local ok, stats = pcall(function() return e and e.electric_network_statistics end)
    if not (ok and stats) then
      return puppet.refuse_any("That isn't on an electric network")
    end
    flows[1] = stats
  elseif SURFACE_STATS[kind] then
    si = math.floor(tonumber(cmd.si) or si)
    for _, surface in pairs(game.surfaces) do
      if si == 0 or surface.index == si then
        flows[#flows + 1] = SURFACE_STATS[kind](c.force, surface)
      end
    end
  else
    return
  end
  local supports_q = QUALITY_STATS[kind] == true
  local q_mode = (supports_q and type(cmd.q) == "string" and cmd.q ~= "") and cmd.q or "separate"
  local rows = flow_rows(flows, precision, prec > #PRECISIONS, supports_q, q_mode)
  local msg = { t = "stats", kind = kind, prec = prec, si = kind ~= "electric" and si or nil, l = rows }
  if supports_q and type(cmd.q) == "string" and cmd.q ~= "" then
    msg.q = q_mode
  end
  if kind == "electric" then
    msg.st = storage_rows(flows[1], precision, q_mode)
    msg.ef = electric_flow(pole)
    if type(cmd.sg) == "table" or type(cmd.g) == "table" then
      local snames = {}
      if type(cmd.sg) == "table" then
        for _, n in ipairs(cmd.sg) do
          snames[#snames + 1] = tostring(n)
        end
      end
      if #snames == 0 then
        for i = 1, math.min(GRAPH_MAX, #msg.st) do
          snames[i] = msg.st[i][1]
        end
      end
      msg.sgr = storage_graph(flows[1], precision, snames, q_mode)
    end
  end
  if type(cmd.g) == "table" then
    local names = {}
    for _, n in ipairs(cmd.g) do
      names[#names + 1] = tostring(n)
    end
    if #names == 0 then
      for i = 1, math.min(5, #rows) do
        names[i] = rows[i][1]
      end
    end
    msg.gr = graph(flows, precision, names, supports_q, q_mode)
  end
  transport.send_now(msg)
end

---------------------------------------------------------------------------------------------
-- Build cursor previews: entity prototype properties the client needs (reliable, at the handshake)

-- A MapPosition ({x, y} or {x = , y = }, both occur) rounded to hundredths.
local function vec(p)
  return { math.floor((p.x or p[1]) * 100 + 0.5) / 100, math.floor((p.y or p[2]) * 100 + 0.5) / 100 }
end

-- A prototype's ordinary pipe connections: [x, y (from the centre, facing north), direction the pipe leaves
-- by, "i" | "o" | "b" (input, output, both)], or nil. `shown_only`: those the game shows (no
-- hide_connection_info).
local FLOWS = { input = "i", output = "o", ["input-output"] = "b" }
local function pipe_connections(proto, shown_only)
  local ok, boxes = pcall(function() return proto.fluidbox_prototypes end)
  if not ok or not boxes then
    return nil
  end
  local out = {}
  for _, box in pairs(boxes) do
    for _, conn in pairs(box.pipe_connections or {}) do
      if conn.connection_type == "normal" and conn.positions and conn.positions[1]
          and not (shown_only and conn.hide_connection_info) then
        local p = vec(conn.positions[1])
        out[#out + 1] = { p[1], p[2], conn.direction, FLOWS[conn.flow_direction] or "b" }
      end
    end
  end
  return #out > 0 and out or nil
end

-- Fluid connections drawn as arrows on hover (`fb`), or nil. Pipes, tanks, valves and fluid wagons show none.
local NO_FLUID_ARROWS = { pipe = true, ["pipe-to-ground"] = true, ["infinity-pipe"] = true, ["storage-tank"] = true,
  valve = true, ["fluid-wagon"] = true }
fluid_connections = function(proto)
  if NO_FLUID_ARROWS[proto.type] then
    return nil
  end
  return pipe_connections(proto, true)
end

-- Where it joins a pipeline (`fj`, the same shape as `fb`, never drawn as arrows): for the types with no
-- arrows whose records carry no `pc` (pipes, pipes to ground and infinity pipes do, world.lua), so the
-- client's pipeline marks (N9) run through a storage tank as the game's fluid segment does. Every connection,
-- hidden or not: a hidden one still joins. Fluid wagons join no pipeline of their own.
local FLUID_JOINS = { ["storage-tank"] = true, valve = true }
local function fluid_joins(proto)
  if not FLUID_JOINS[proto.type] then
    return nil
  end
  return pipe_connections(proto, false)
end

-- Its heat connections (`hc`): [[x, y (from the centre, facing north), direction it leaves by], ...] of its heat
-- buffer (heat pipes, reactors, heat interfaces) or its heat energy source (heat exchangers), or nil.
local function heat_connections(proto)
  local ok, list = pcall(function()
    local from = proto.heat_buffer_prototype or proto.heat_energy_source_prototype
    return from and from.connections
  end)
  if not ok or type(list) ~= "table" then
    return nil
  end
  local out = {}
  for _, c in pairs(list) do
    if c.position and c.direction and #out < 16 then
      local p = vec(c.position)
      out[#out + 1] = { p[1], p[2], c.direction }
    end
  end
  return #out > 0 and out or nil
end

-- A collision mask's tile kind as the client tells tiles apart: "w" water tiles, "g" ground
-- tiles, "" neither (or none).
local function tile_kind(mask)
  local layers = type(mask) == "table" and mask.layers or nil
  if type(layers) ~= "table" then
    return ""
  end
  if layers.water_tile then
    return "w"
  end
  if layers.ground_tile then
    return "g"
  end
  return ""
end

-- [[x1, y1, x2, y2, need, avoid], ...] for the entity facing north: each rule's area, the tiles it
-- needs all of and those it may have none of (tile_kind), or nil without rules.
local function tile_rules(proto)
  local ok, rules = pcall(function() return proto.tile_buildability_rules end)
  if not (ok and type(rules) == "table") then
    return nil
  end
  local out = {}
  for _, r in pairs(rules) do
    local a = r.area
    local lt = a and (a.left_top or a[1])
    local rb = a and (a.right_bottom or a[2])
    local need, avoid = tile_kind(r.required_tiles), tile_kind(r.colliding_tiles)
    if lt and rb and (need ~= "" or avoid ~= "") and #out < 8 then
      local p, q = vec(lt), vec(rb)
      out[#out + 1] = { p[1], p[2], q[1], q[2], need, avoid }
    end
  end
  return #out > 0 and out or nil
end

-- What hover and the build cursor draw for a prototype besides its reach (`eprops`' fifth entry):
-- an inserter's pickup and drop vectors, a roboport's logistic and construction radius, a mining
-- drill's mining radius and where it drops, fluid connections; its own mining sound (J11); where
-- Alt-mode puts its icons (K1, K2). nil when none.
local function overlay(proto)
  local t = proto.type
  local x = { air = flight.air(proto) }  -- (a mod's plane: how it flies)
  if t == "inserter" then
    local ok, p, d = pcall(function() return proto.inserter_pickup_position, proto.inserter_drop_position end)
    if ok and p and d then
      x.ip, x.id = vec(p), vec(d)
    end
    -- Its hand's speeds at normal quality (turns and tiles a tick), for the client's swing model
    -- (inserter_arms.gd): quality multiplies both.
    local ok2, rs, es = pcall(function() return proto.get_inserter_rotation_speed(), proto.get_inserter_extension_speed() end)
    if ok2 and rs and es then
      x.rs, x.es = rs, es
    end
  elseif t == "roboport" then
    local ok, lr, cr = pcall(function() return proto.logistic_radius, proto.construction_radius end)
    if ok and lr then
      x.lr, x.cr = lr, cr or 0
    end
  elseif t == "logistic-robot" or t == "construction-robot" then
    local ok, spd = pcall(function() return proto.speed end)
    if ok and type(spd) == "number" and spd > 0 then
      x.spd = spd
    end
    local ok2, low = pcall(function() return proto.speed_multiplier_when_out_of_energy end)
    if ok2 and type(low) == "number" and low >= 0 then
      x.low = low
    end
    local ok3, epm = pcall(function() return proto.energy_per_move end)
    if ok3 and type(epm) == "number" and epm >= 0 then
      x.epm = epm
    end
    local ok4, ept = pcall(function() return proto.energy_per_tick end)
    if ok4 and type(ept) == "number" and ept >= 0 then
      x.ept = ept
    end
  elseif t == "mining-drill" then
    local ok, r, v = pcall(function() return proto.mining_drill_radius, proto.vector_to_place_result end)
    if ok and r then
      x.mr = math.floor(r * 100 + 0.5) / 100
      x.vp = v and vec(v) or nil
    end
    -- What it mines and whether it needs a resource under it to be built (L8: the build cursor red off
    -- them, "Pumpjack can only be built on resources", and the resources it can mine marked).
    local okc, cats = pcall(function() return proto.resource_categories end)
    if okc and type(cats) == "table" then
      local l = {}
      for c in pairs(cats) do
        l[#l + 1] = c
      end
      table.sort(l)
      x.rk = #l > 0 and l or nil
    end
    local okr, rr = pcall(function() return proto.require_resources_to_place end)
    x.rr = okr and rr and 1 or nil
  elseif t == "resource" then
    -- Its category (L8, against a held drill's `rk`); `hl` for those Factorio marks while a drill that mines
    -- them is held (the prototype's `highlight`, which the runtime can't read: crude oil and Space Age's
    -- geysers, vents and brine, the infinite resources that give fluid, are the ones that set it).
    local okc, cat = pcall(function() return proto.resource_category end)
    x.rk = okc and type(cat) == "string" and cat or nil
    local okh, inf, mp = pcall(function() return proto.infinite_resource, proto.mineable_properties end)
    local product = okh and inf and mp and mp.products and mp.products[1]
    x.hl = product and product.type == "fluid" and 1 or nil
    -- `rf`: it needs a fluid to be mined (uranium ore's sulfuric acid). Factorio refuses a drill with a fluid input over
    -- it until the force can mine with fluid ("Uranium mining not researched."), and a drill without one can't mine it.
    local okf, rf = pcall(function() return proto.mineable_properties.required_fluid end)
    x.rf = okf and rf and 1 or nil
  elseif t == "assembling-machine" or t == "furnace" then
    -- Where a recycler (or any machine putting its results out) drops them: Alt-mode's arrow (#9).
    local ok, v = pcall(function() return proto.vector_to_place_result end)
    if ok and v and ((v.x or v[1] or 0) ~= 0 or (v.y or v[2] or 0) ~= 0) then
      x.vp = vec(v)
    end
  end
  x.fb = fluid_connections(proto)
  x.fj = fluid_joins(proto)
  x.hc = heat_connections(proto)
  -- Wire tools: how far a circuit wire reaches from it (and a power switch's copper wire).
  local okc, cw = pcall(function() return proto.get_max_circuit_wire_distance() end)
  if okc and type(cw) == "number" and cw > 0 then
    x.cw = math.floor(cw * 10 + 0.5) / 10
  end
  if t == "power-switch" then
    local okw, ww = pcall(function() return proto.get_max_wire_distance() end)
    x.ww = okw and type(ww) == "number" and math.floor(ww * 10 + 0.5) / 10 or nil
  end
  -- The tiles it must stand on and keep off (tile_buildability_rules: an offshore pump's water in
  -- front and land under it), for the build cursor's red and green tiles (I10).
  x.tb = tile_rules(proto)
  -- What the build cursor needs to colour a placement as the game does (bughunt build2): its fast-replace group
  -- (a big pole isn't a small pole's, a long-handed inserter isn't an inserter's, a rail chain signal is a rail signal's),
  -- its collision box when it isn't its selection box (a tree's crown is selectable, not solid), and whether water
  -- under it stops it (a chest on a lake).
  local okg, fg = pcall(function() return proto.fast_replaceable_group end)
  x.fg = okg and type(fg) == "string" and fg ~= "" and fg or nil
  -- Q18: items_to_place_this[1].name when different from proto.name and not already mapped straight
  -- back via `iprotos`'s place_result (curved, half-diagonal and elevated rails -> "rail", and
  -- modded multi-entity items), for Q pipette.
  local oki_pb, items_pb = pcall(function() return proto.items_to_place_this end)
  if oki_pb and type(items_pb) == "table" and items_pb[1] then
    local pb_name = items_pb[1].name
    if type(pb_name) == "string" and pb_name ~= "" and pb_name ~= proto.name then
      local item_proto = prototypes.item[pb_name]
      local placed = item_proto and registry.place_result(item_proto) or nil
      if not (placed and placed.name == proto.name) then
        x.pb = pb_name
      end
    end
  end
  local okb, cbx, sbx = pcall(function() return proto.collision_box, proto.selection_box end)
  if okb and cbx and cbx.left_top and cbx.right_bottom and (cbx.right_bottom.x - cbx.left_top.x) > 0 then
    local sb = sbx and sbx.left_top and sbx.right_bottom and (sbx.right_bottom.x - sbx.left_top.x) > 0 and sbx or nil
    if sb and (math.abs(cbx.left_top.x - sb.left_top.x) > 0.05 or math.abs(cbx.left_top.y - sb.left_top.y) > 0.05
      or math.abs(cbx.right_bottom.x - sb.right_bottom.x) > 0.05 or math.abs(cbx.right_bottom.y - sb.right_bottom.y) > 0.05) then
      local function r2(v) return math.floor(v * 100 + 0.5) / 100 end
      x.cb = { r2(cbx.left_top.x), r2(cbx.left_top.y), r2(cbx.right_bottom.x), r2(cbx.right_bottom.y) }
    end
  end
  local okm, mask = pcall(function() return proto.collision_mask end)
  if okm and type(mask) == "table" and type(mask.layers) == "table" and mask.layers.water_tile and t ~= "tree" and t ~= "cliff" then
    local oki, items = pcall(function() return proto.items_to_place_this end)
    if oki and items and #items > 0 then
      x.wb = 1
    end
  end
  -- Its own mining sound, the one each swing of the character's hand plays (J11, mining_sounds.lua).
  x.ms = mining_sounds.of(proto.name)
  -- Where Alt-mode draws its own icon and the rows of its modules and a lab's science packs (K1, K2).
  x.ids = alt_mode.draw_spec(proto)
  x.isq = alt_mode.sequences(proto)
  -- And its repair sound, the one a repair pack mending it plays (K13).
  x.rsd = mining_sounds.repair_of(proto.name)
  -- Its window's open and close sounds, `[sound, volume x 100]` (v032-open-sounds; the ghost's own too).
  x.os, x.cs = mining_sounds.open_of(proto.name)
  -- Its own build, mined and rotated sounds and a vehicle's engine/no-fuel/brake sounds (v032-snd-w3).
  x.bd, x.md, x.rd = mining_sounds.world_of(proto.name)
  x.vs = mining_sounds.vehicle_of(proto.name)
  -- Assemblers' and drills' pipe connections show only while their recipe (resource) needs fluid. Not a
  -- pumpjack's: its output is always there (L8: its arrow didn't show while placing it).
  local ok, off = pcall(function() return proto.fluid_boxes_off_when_no_fluid_recipe end)
  local drill_input = false
  if t == "mining-drill" then
    for _, c in ipairs(x.fb or {}) do
      drill_input = drill_input or c[4] ~= "o"
    end
  end
  if x.fb and ((ok and off) or drill_input) then
    x.fo = 1
  end
  if t == "ammo-turret" or t == "electric-turret" or t == "fluid-turret" or t == "artillery-turret" then
    local okt, tbd = pcall(function() return proto.turret_base_has_direction end)
    if okt and tbd == true then
      x.tbd = 1
    end
    -- B2: its range, as the build cursor draws it (`tr`), the hole in the middle it can't shoot into
    -- (`tmr`, min_range) and the share of a full turn it aims over (`ttr`, turn_range, when less than all
    -- round). An artillery turret's come from its gun's attack parameters.
    local oka, ap = pcall(function() return proto.attack_parameters end)
    if not (oka and type(ap) == "table") then
      ap = nil
      local okg, guns = pcall(function() return proto.guns end)
      for _, g in pairs(okg and type(guns) == "table" and guns or {}) do
        local okp, gp = pcall(function() return g.attack_parameters end)
        if okp and type(gp) == "table" then
          ap = gp
          break
        end
      end
    end
    local r = ap and type(ap.range) == "number" and ap.range or nil
    if not r then
      local okr, tr = pcall(function() return proto.turret_range end)
      r = okr and type(tr) == "number" and tr or nil
    end
    if r and r > 0 then
      x.tr = math.floor(r * 100 + 0.5) / 100
      local mr = ap and type(ap.min_range) == "number" and ap.min_range or 0
      x.tmr = mr > 0 and mr < r and math.floor(mr * 100 + 0.5) / 100 or nil
      local turn = ap and type(ap.turn_range) == "number" and ap.turn_range or 1
      x.ttr = turn > 0 and turn < 1 and math.floor(turn * 10000 + 0.5) / 10000 or nil
    end
  end
  return next(x) and x or nil
end

-- `eprops`: [[proto id, underground belt or pipe-to-ground reach (tiles, 0 none), pole wire reach,
-- pole supply area (half side, tiles; a beacon's: how far past its edges it reaches), overlay?], ...] for the prototypes that have any.
-- Prototypes only, so read once per load (7 ms on Space Age, every handshake).
local eprops_cache

-- Bytes of the list's records a part holds at most (about: each record's JSON). With Space Age the
-- whole message came to 84 KB, over UDP's 65,507-byte datagram, so it was never received (eprops-split).
M.EPROPS_PART_BYTES = 30000

-- The list split into parts of at most EPROPS_PART_BYTES (a record bigger than that alone), in order;
-- at least one part. Module-local cache only: prototypes, the same every handshake.
local eprops_slices
function M.eprops_slices(l)
  local parts, part, size = {}, {}, 0
  for _, rec in ipairs(l) do
    local b = #helpers.table_to_json(rec) + 1
    if size + b > M.EPROPS_PART_BYTES and size > 0 then
      parts[#parts + 1] = part
      part, size = {}, 0
    end
    part[#part + 1] = rec
    size = size + b
  end
  parts[#parts + 1] = part
  return parts
end

-- The messages: each part's slice of the list, `part` / `parts` (from 1); the first part also carries the
-- window sounds' defaults (`ou`, `og`) and the world sounds' tables (v032-snd-w3: `gb`, `ua`, `ba`, `tsd`,
-- `cu`). The client joins the parts into one message before it uses any (bridge.gd).
function M.eprops_messages(l)
  if not eprops_slices or eprops_slices.l ~= l then
    eprops_slices = { l = l, parts = M.eprops_slices(l) }
  end
  local parts = eprops_slices.parts
  local out = {}
  for i, slice in ipairs(parts) do
    local msg = { t = "eprops", l = slice, part = i, parts = #parts }
    if i == 1 then
      msg.ou = mining_sounds.gui_defaults()
      msg.og = mining_sounds.ghost_sounds()
      for k, v in pairs(mining_sounds.message_extras(registry.tile_id)) do
        msg[k] = v
      end
    end
    out[#out + 1] = msg
  end
  return out
end

-- A map setting a plane's take-off speed comes from (flight.lua) was changed: what is kept is no longer so, and every
-- client hears of it (`everyone`: session.each_client). The same on every peer, whether or not it had made its list yet
-- (one that has just joined hasn't): what is sent is counted in `storage`.
function M.on_setting(event, everyone)
  if not flight.sets(event.setting) then
    return
  end
  eprops_cache = nil
  everyone(function()
    if storage.f3d and storage.f3d.client then
      M.send_eprops()
    end
  end)
end

local function send_eprops_messages(l)
  for _, msg in ipairs(M.eprops_messages(l)) do
    transport.send_reliable(msg)
  end
end

M.overlay_of = overlay  -- (tools/live/building_joins_live.py)

function M.send_eprops(warm_only)
  if eprops_cache then
    if not warm_only then
      send_eprops_messages(eprops_cache)
    end
    return
  end
  local l = {}
  eprops_cache = l
  for name, proto in pairs(prototypes.entity) do
    local t = proto.type
    local extra = overlay(proto)
    if t == "underground-belt" or t == "pipe-to-ground" or t == "electric-pole" or t == "beacon" then
      local under, wire, supply = 0, 0, 0
      if t == "underground-belt" then
        local ok, d = pcall(function() return proto.max_underground_distance end)
        under = ok and d or 0
      elseif t == "pipe-to-ground" then
        local ok, d = pcall(function()
          local box = proto.fluidbox_prototypes[1]
          for _, conn in pairs(box.pipe_connections) do
            if conn.connection_type == "underground" then
              return conn.max_underground_distance
            end
          end
          return 0
        end)
        under = ok and d or 0
      else
        local ok, d = pcall(function() return proto.get_max_wire_distance() end)
        wire = ok and d or 0
        local ok2, a = pcall(function() return proto.get_supply_area_distance() end)
        supply = ok2 and a or 0
      end
      l[#l + 1] = { registry.entity_id(name), under or 0, math.floor((wire or 0) * 10 + 0.5) / 10, math.floor((supply or 0) * 10 + 0.5) / 10, extra }
    elseif extra then
      l[#l + 1] = { registry.entity_id(name), 0, 0, 0, extra }
    end
  end
  if not warm_only then
    send_eprops_messages(l)
  end
end

function M.reset()
  if storage and storage.f3d then
    storage.f3d.alt = nil
    drop_into_seen[storage.f3d] = nil
  end
  M.counts.drop_into_calls = 0
  M.counts.drop_into_belts = 0
  M.counts.drop_into_nonbelts = 0
  M.counts.drop_into_deduped = 0
end

return M
