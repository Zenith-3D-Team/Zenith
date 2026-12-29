-- The character's inventories slot by slot, moving stacks between slots (its own, or an open
-- machine screen's), sorting, and a quickbar. Everything Factorio's inventory window needs. The
-- older `inv` message (totals, puppet.lua) is still sent: today's client fills its inventory from
-- it only until the first `slots` arrives (ui_model.gd set_inventory_totals), clients before
-- `slots` have nothing else.
--
-- The quickbar lives in storage and changes only from client commands, so it is deterministic.
-- A player-less character has no quickbar of its own; this one outlives client restarts.

local transport = require("scripts.transport")
local puppet = require("scripts.puppet")
local screens = require("scripts.screens")
local perf = require("scripts.perf")
local alt_mode = require("scripts.alt_mode")
local stacks = require("scripts.stacks")

local M = {}

local SLOTS_INTERVAL = 10
local SAFETY_TICKS = 120
local QUICKBAR_SIZE = 100 -- 10 pages of 10

M.counts = { fast_skips = 0, full_scans = 0, planner_reads = 0, filter_reads = 0,
  main_inv_hits = 0, main_inv_misses = 0 }

function M.mark_dirty(filter_dirty)
  local s = storage.f3d
  if s then
    s.inv_dirty = true
    if filter_dirty then
      s.inv_filter_dirty = true
    end
  end
end

-- Character inventories by role, with the defines.inventory name of each.
local ROLES = {
  { "main", "character_main" },
  { "guns", "character_guns" },
  { "ammo", "character_ammo" },
  { "armor", "character_armor" },
  { "trash", "character_trash" },
}

local inv_handle_cache = setmetatable({}, { __mode = "k" })
local inv_role_ids = {}

local function role_inv_id(pair_key)
  local id = inv_role_ids[pair_key]
  if id ~= nil then
    return id or nil
  end
  local ok, index = pcall(function() return defines.inventory[pair_key] end)
  id = (ok and index) or false
  inv_role_ids[pair_key] = id
  return id or nil
end

local function main_inventory(c)
  if not (c and c.valid) then
    return nil
  end
  local s = storage.f3d
  if not perf.on("obs_share") then
    if s then
      inv_handle_cache[s] = nil
    end
    M.counts.main_inv_misses = M.counts.main_inv_misses + 1
    return c.get_main_inventory()
  end
  local entry = s and inv_handle_cache[s]
  if entry and entry.c == c and entry.main and entry.main.valid then
    M.counts.main_inv_hits = M.counts.main_inv_hits + 1
    return entry.main
  end
  M.counts.main_inv_misses = M.counts.main_inv_misses + 1
  local inv = c.get_main_inventory()
  if s then
    if inv and inv.valid then
      local roles = (entry and entry.c == c and entry.roles) or {}
      inv_handle_cache[s] = { c = c, main = inv, roles = roles }
    else
      inv_handle_cache[s] = nil
    end
  end
  return inv
end

local function character_inventory(c, role)
  if not (c and c.valid) then
    return nil
  end
  if role == "main" then
    return main_inventory(c)
  end
  for _, pair in ipairs(ROLES) do
    if pair[1] == role then
      local index = role_inv_id(pair[2])
      return index and c.get_inventory(index) or nil
    end
  end
  return nil
end

-- N3: "vammo", the ammo of the car or spidertron the character sits in (the tool bar's ammo slots
-- while driving).
local VEHICLE_AMMO = { car = "car_ammo", ["spider-vehicle"] = "spider_ammo" }
local function vehicle_ammo(c)
  local v = puppet.vehicle(c)
  local name = v and v.valid and VEHICLE_AMMO[v.type]
  local ok, inv = pcall(function() return name and v.get_inventory(defines.inventory[name]) end)
  return ok and inv or nil
end

-- The "trash" slots a command means, and whether they are the character's own: with `u` the open
-- building's, unless the client says they are the character's (`own`, from the command's fc / tc). A
-- client from before those says nothing: in a building without trash slots it can only mean its own.
local function trash_for(c, cmd, own, intra_hub)
  if not own and (tonumber(cmd.u) or 0) > 0 then
    if not screens.entity(cmd, intra_hub) then
      return nil, false
    end
    local inventory = screens.inventory("trash", cmd, intra_hub)
    if inventory then
      return inventory, false
    end
  end
  return character_inventory(c, "trash"), true
end

-- A character inventory, the vehicle's ammo, or the open machine screen's inventory with that
-- role (chest, input, hub trash...). `own`: for "trash", the character's own (trash_for).
local function inventory_for(c, role, cmd, intra_hub, own)
  if role == "vammo" then
    return vehicle_ammo(c)
  end
  if role == "trash" then
    return (trash_for(c, cmd, own, intra_hub))
  end
  return character_inventory(c, role) or screens.inventory(role, cmd, intra_hub)
end

local quality_of = stacks.quality_of

local function same_item(a, b)
  return a.name == b.name and quality_of(a) == quality_of(b)
end

-- Moves up to `n` from one stack into a slot (as much as fits), as the game does it (LuaItemStack.transfer_stack):
-- the items keep their age, health, rounds and data. Whether any went.
local function transfer(dst, src, n)
  local before = src.count
  local ok = pcall(dst.transfer_stack, src, n)
  return ok and (not src.valid_for_read or src.count < before)
end

---------------------------------------------------------------------------------------------
-- State sent to the client

local function signature(lists)
  local parts = {}
  for role, list in pairs(lists) do
    local slots = {}
    for i, slot in ipairs(list) do
      slots[i] = slot == 0 and "" or table.concat(slot, "/")
    end
    parts[#parts + 1] = role .. "=" .. table.concat(slots, ",")
  end
  table.sort(parts)
  return table.concat(parts, ";")
end

-- The main inventory's slot filters (Factorio's middle click): [[slot, item], ...].
local function filter_list(inventory)
  local out = {}
  local ok, supports = pcall(function() return inventory.supports_filters() end)
  if not (ok and supports) then
    return out
  end
  for i = 1, #inventory do
    local f = inventory.get_filter(i)
    local name = type(f) == "table" and f.name or f
    if type(name) == "table" then
      name = name.name
    end
    if type(name) == "string" then
      out[#out + 1] = { i, name }
    end
  end
  return out
end

local PLANNERS = { blueprint = true, ["blueprint-book"] = true, ["deconstruction-planner"] = true, ["upgrade-planner"] = true }

-- Q3x: an upgrade planner the player gave no icons is drawn by Factorio with what it upgrades to (the
-- mappers' "to" entities and modules, each once, in mapper order, up to four): [[index, type, name], ...]
-- as planner_icons' list. Its preview_icons read empty then (checked on 2.1.25), so they come from
-- get_mapper. `/f3d-perf upgrade_to_icons` off: none, as before.
function M.upgrade_to_icons(stack)
  local list, seen = {}, {}
  local okc, count = pcall(function() return stack.mapper_count end)
  for j = 1, (okc and type(count) == "number") and count or 0 do
    local okm, to = pcall(function() return stack.get_mapper(j, "to") end)
    local name = okm and type(to) == "table" and to.name or nil
    if type(name) == "string" and not seen[name] then
      seen[name] = true
      list[#list + 1] = { #list + 1, to.type == "item" and "item" or "entity", name }
      if #list >= 4 then
        break
      end
    end
  end
  return list
end

-- The icons the player gave each blueprint, book and planner in the main inventory, which Factorio
-- draws over the item: [[slot, [[type, name], ...]], ...] in their order, and a signature of them.
local function planner_icons(inventory)
  local out, sig = {}, {}
  for i = 1, #inventory do
    local stack = inventory[i]
    if stack.valid_for_read and PLANNERS[stack.name] then
      local ok, icons = pcall(function() return stack.preview_icons end)
      local list = {}
      for _, icon in pairs(ok and icons or {}) do
        local signal = icon.signal or {}
        if signal.name then
          list[#list + 1] = { icon.index or #list + 1, signal.type or "item", signal.name }
        end
      end
      table.sort(list, function(a, b) return a[1] < b[1] end)
      local targets = false
      if #list == 0 and stack.name == "upgrade-planner" and perf.on("upgrade_to_icons") then
        list = M.upgrade_to_icons(stack)
        targets = #list > 0
      end
      if #list > 0 then
        local pairs_ = {}
        for j, l in ipairs(list) do
          pairs_[j] = { l[2], l[3] }
          sig[#sig + 1] = i .. ":" .. l[2] .. ":" .. l[3]
        end
        -- (a third 1: the upgrade planner's targets, not icons the player gave it)
        out[#out + 1] = targets and { i, pairs_, 1 } or { i, pairs_ }
      end
    end
  end
  return out, table.concat(sig, ",")
end

local function fast_signature(c)
  local parts = {}
  for _, pair in ipairs(ROLES) do
    local inv = character_inventory(c, pair[1])
    if inv then
      local ok, count = pcall(function() return inv.get_item_count() end)
      parts[#parts + 1] = pair[1] .. ":" .. (ok and count or -1)
    end
  end
  return table.concat(parts, ",")
end

local function role_signature(list)
  local slots = {}
  for i, slot in ipairs(list) do
    slots[i] = slot == 0 and "" or table.concat(slot, "/")
  end
  return table.concat(slots, ",")
end

local function send_slots(c, s, force_check)
  local gate = perf.gate_waits()
  local fast_sig = nil
  if gate then
    local queue_size = 0
    local okq, qs = pcall(function() return c.crafting_queue_size end)
    if okq and type(qs) == "number" then
      queue_size = qs
    end
    if not force_check and not s.inv_dirty and queue_size == 0
        and game.tick - (s.inv_full_tick or -999) < SAFETY_TICKS then
      fast_sig = fast_signature(c)
      if fast_sig == s.inv_fast_sig then
        M.counts.fast_skips = M.counts.fast_skips + 1
        return
      end
    end
  end
  M.counts.full_scans = M.counts.full_scans + 1
  local lists = {}
  for _, pair in ipairs(ROLES) do
    local inventory = character_inventory(c, pair[1])
    if inventory then
      lists[pair[1]] = screens.slot_list(inventory)
    end
  end
  local main = character_inventory(c, "main")
  local filters, fsig_str
  if not gate or s.inv_filter_dirty or s.inv_filters_cache == nil
      or game.tick - (s.inv_filter_tick or -999) >= SAFETY_TICKS then
    filters = main and filter_list(main) or {}
    M.counts.filter_reads = M.counts.filter_reads + 1
    local fsig = {}
    for i, f in ipairs(filters) do
      fsig[i] = f[1] .. "=" .. f[2]
    end
    fsig_str = table.concat(fsig, ",")
    if gate then
      s.inv_filters_cache = filters
      s.inv_fsig_cache = fsig_str
      s.inv_filter_tick = game.tick
      s.inv_filter_dirty = nil
    end
  else
    filters = s.inv_filters_cache
    fsig_str = s.inv_fsig_cache or ""
  end
  local icons, isig = {}, ""
  if main then
    if gate then
      local main_sig = lists.main and role_signature(lists.main) or ""
      if main_sig ~= s.main_slots_sig or s.planner_icons_cache == nil then
        icons, isig = planner_icons(main)
        M.counts.planner_reads = M.counts.planner_reads + 1
        s.main_slots_sig = main_sig
        s.planner_icons_cache = icons
        s.planner_isig_cache = isig
      else
        icons = s.planner_icons_cache
        isig = s.planner_isig_cache or ""
      end
    else
      icons, isig = planner_icons(main)
      M.counts.planner_reads = M.counts.planner_reads + 1
    end
  elseif gate then
    s.main_slots_sig = nil
    s.planner_icons_cache = nil
    s.planner_isig_cache = nil
  end
  local sig = signature(lists) .. "|" .. fsig_str .. "|" .. isig
  if gate then
    s.inv_dirty = nil
    s.inv_full_tick = game.tick
    s.inv_fast_sig = fast_sig or fast_signature(c)
  end
  if sig ~= s.slots_sig then
    s.slots_sig = sig
    local msg = { t = "slots", l = lists }
    if #filters > 0 then
      msg.fl = filters
    end
    if #icons > 0 then
      msg.ic = icons
    end
    transport.send_reliable_priority(msg)
  end
end

-- The quickbar: 10 pages of 10. In single-player (hybrid mode) the character's player has a real
-- one, which the Factorio window shows too, so the bridge reads and writes that; for a player-less
-- character the bridge keeps its own in storage. The selected slot is the bridge's either way.
local function quickbar()
  local s = storage.f3d
  s.quickbar = s.quickbar or { page = 1, sel = 0, items = {} }
  return s.quickbar
end

-- The player whose quickbar this is: the one playing the character, or the one the bridge's
-- character stands in for on a server (their quickbar stays with them while they're away).
local function quickbar_player()
  local c = puppet.get()
  return c and (puppet.player_of(c) or puppet.held_for())
end

local function page_and_slot(i)
  return math.ceil(i / 10), (i - 1) % 10 + 1
end

-- I3: blueprint-library records on the quickbar, as Factorio pins them: {src, item (the record's
-- kind as its item), label, ic (its icons, [[type, name], ...])} with `path` (src "mine": the
-- client's own library, a place in it as the client names one) or `ix` (src "game" / "player": the
-- libraries the mod reads, planners.lua). The client sends one with qb_set's `rec`; the mod keeps it
-- (qb.recs, slot -> record) and sends it back in `qb`'s `rec`. A player's own quickbar (hybrid mode,
-- a taken-over player's) holds the game's and the player's records itself (set_quick_bar_slot with
-- a QuickBarSlot {type = "record"}, 2.1), so Factorio's window shows them too and a record pinned
-- there comes back the same way; the client's own records stay the mod's.
-- planners.lua sets M.library = {record_of(src, ix), find(record) -> src, ix, icons(record)}.
M.library = nil

local REC_ITEMS = { blueprint = true, ["blueprint-book"] = true, ["deconstruction-planner"] = true, ["upgrade-planner"] = true }

-- What qb_set's `rec` may hold, or nil when it isn't one.
local function clean_rec(rec)
  if type(rec) ~= "table" or not REC_ITEMS[rec.item] then
    return nil
  end
  local out = { src = rec.src, item = rec.item, label = type(rec.label) == "string" and rec.label:sub(1, 200) or "", ic = {} }
  if rec.src == "mine" then
    local path = {}
    if type(rec.path) ~= "table" then
      return nil
    end
    for k = 1, 9 do
      local v = rec.path[k]
      if v == nil then
        break
      end
      v = tonumber(v)
      if not (v and v >= 0 and v <= 65535 and v == math.floor(v)) or k == 9 then
        return nil
      end
      path[k] = v
    end
    if #path == 0 then
      return nil
    end
    out.path = path
  elseif rec.src == "game" or rec.src == "player" then
    local ix = tonumber(rec.ix)
    if not (ix and ix >= 1 and ix == math.floor(ix)) then
      return nil
    end
    out.ix = ix
  else
    return nil
  end
  for _, icon in ipairs(type(rec.ic) == "table" and rec.ic or {}) do
    if #out.ic < 4 and type(icon) == "table" and type(icon[1]) == "string" and type(icon[2]) == "string" then
      out.ic[#out.ic + 1] = { icon[1]:sub(1, 40), icon[2]:sub(1, 200) }
    end
  end
  return out
end

-- A record in a player's quickbar slot as the client names it, or nil (not one the mod can read).
local function rec_of_record(r)
  local lib = M.library
  local ok, src, ix = pcall(function() return lib.find(r) end)
  if not (lib and ok and src) then
    return nil
  end
  local okt, t = pcall(function() return r.type end)
  local okl, label = pcall(function() return r.label end)
  local item = okt and t or ""
  if not REC_ITEMS[item] then
    return nil
  end
  local oki, icons = pcall(function() return lib.icons(r) end)
  return { src = src, ix = ix, item = item, label = okl and label or "", ic = oki and icons or {} }
end

-- The item in the player's slot i, or "" (empty, or something that isn't an item filter), and the
-- library record in it (I3), if any.
local function player_slot(p, i)
  local ok, slot = pcall(p.get_quick_bar_slot, page_and_slot(i))
  if not (ok and slot) then
    return ""
  end
  local okt, kind = pcall(function() return slot.type end)
  if okt and kind == "record" then
    local okr, r = pcall(function() return slot.record end)
    return "", okr and r and rec_of_record(r) or nil
  end
  local ok2, name = pcall(function() return slot.filter and slot.filter.name end)
  return ok2 and name or ""
end

-- The quality in the player's slot i, or nil (no item, or a filter that names none).
local function player_quality(p, i)
  local ok, q = pcall(function()
    local f = p.get_quick_bar_slot(page_and_slot(i)).filter
    local q = f.quality
    return type(q) == "string" and q or q.name
  end)
  return ok and q or nil
end

local function qual_sig(quals)
  local parts = {}
  for i = 1, QUICKBAR_SIZE do
    if quals[i] then
      parts[#parts + 1] = i .. ":" .. quals[i]
    end
  end
  return table.concat(parts, ",")
end

local function rec_sig(recs)
  local parts = {}
  for i = 1, QUICKBAR_SIZE do
    local r = recs[i]
    if r then
      parts[#parts + 1] = i .. ":" .. r.src .. ":" .. (r.ix or table.concat(r.path or {}, ".")) .. ":" .. r.item .. ":" .. r.label
    end
  end
  return table.concat(parts, ",")
end

local function quickbar_state()
  local qb = quickbar()
  local p = quickbar_player()
  local list, recs, quals = {}, {}, {}
  qb.recs = qb.recs or {}
  for i = 1, QUICKBAR_SIZE do
    if p then
      local name, rec = player_slot(p, i)
      list[i] = name
      if name ~= "" or rec then
        qb.recs[i] = nil  -- the player's slot holds something else now (Factorio's window)
      end
      recs[i] = rec or qb.recs[i]
      quals[i] = name ~= "" and player_quality(p, i) or nil
    else
      list[i] = qb.items[i] or ""
      recs[i] = qb.recs[i]
      quals[i] = list[i] ~= "" and qb.quals and qb.quals[i] or nil
    end
  end
  local page = qb.page
  if p then
    local ok, active = pcall(p.get_active_quick_bar_page, 1)
    page = ok and active or page
  end
  return list, page, recs, quals
end

local function send_quickbar()
  local qb = quickbar()
  local list, page, recs, quals = quickbar_state()
  qb.sig = table.concat(list, ",") .. "|" .. page .. "|" .. qb.sel .. "|" .. rec_sig(recs) .. "|" .. qual_sig(quals)
  local msg = { t = "qb", p = page, sel = qb.sel, held = list[qb.sel] or "", l = list }
  local lq = {}
  for i = 1, QUICKBAR_SIZE do
    if quals[i] then
      lq[#lq + 1] = { i, quals[i] }
    end
  end
  if #lq > 0 then
    msg.lq = lq
  end
  local r = {}
  for i = 1, QUICKBAR_SIZE do
    local rec = recs[i]
    if rec then
      r[#r + 1] = { i = i, src = rec.src, ix = rec.ix, path = rec.path, item = rec.item, label = rec.label, ic = rec.ic }
    end
  end
  if #r > 0 then
    msg.rec = r  -- (not `r`: the reliable sequence number)
  end
  transport.send_reliable_priority(msg)
end

-- The slots now, if they changed (ui_actions.lua's Ctrl+clicks: the client's hand and its sound
-- follow them, I1, I3).
function M.send_slots_now()
  M.mark_dirty()
  local c = puppet.get()
  if c then
    send_slots(c, storage.f3d, true)
  end
end

local sending_from_changed = false

-- And after the character mined something (J20: the hand's count and the quickbar follow at once).
puppet.mined_listeners[#puppet.mined_listeners + 1] = function(c)
  M.mark_dirty()
  send_slots(c, storage.f3d, true)
end

-- And after send_inventory_now or screens.take (auto-sort sees slot changes without waiting for SLOTS_INTERVAL).
puppet.inventory_listeners[#puppet.inventory_listeners + 1] = function(c)
  if not sending_from_changed then
    M.mark_dirty()
    send_slots(c, storage.f3d, true)
  end
end

puppet.dirty_listeners[#puppet.dirty_listeners + 1] = M.mark_dirty

screens.take_listeners[#screens.take_listeners + 1] = function(c)
  M.mark_dirty()
  send_slots(c, storage.f3d, true)
end

-- Right after a command: the client sees the result on the next tick instead of within half a
-- second.
local function changed()
  M.mark_dirty()
  local c = puppet.get()
  if c then
    send_slots(c, storage.f3d, true)
  end
  sending_from_changed = true
  local ok, err = pcall(puppet.send_inventory_now)
  sending_from_changed = false
  if not ok then
    error(err)
  end
  screens.refresh()
end

---------------------------------------------------------------------------------------------
-- Commands

local READ_ONLY = { output = true, burnt = true }

local function belt_lane_of(role)
  if role == "belt_1" then
    return 1
  elseif role == "belt_2" then
    return 2
  end
  return nil
end

-- Moves the stack in slot `fi` of inventory `from` to slot `ti` of inventory `to`, like clicking
-- in Factorio: into an empty slot or onto the same item (as much as fits), or swapping with a
-- different item. `n` moves only that many (0 or absent: the whole stack). Roles are the
-- character's (main, guns, ammo, armor, trash), the ridden vehicle's ammo (vammo) or the open
-- screen's (chest, input, output, fuel, burnt, modules, hand, belt_1, belt_2), which also need `u`.
function M.move(cmd)
  local c = puppet.get()
  if not c then
    return
  end
  local from_role, to_role = tostring(cmd.from or ""), tostring(cmd.to or "")
  local fi, ti = math.floor(tonumber(cmd.fi) or 0), math.floor(tonumber(cmd.ti) or 0)
  local own_from, own_to = cmd.fc == 1, cmd.tc == 1 -- the character's own trash slots, with a building open
  -- A machine's output and burnt-result slots only give: the script API's transfer_stack would
  -- fill a furnace's result slot with anything (an assembler's has a filter from its recipe).
  local corpse = screens.is_corpse(cmd)
  if READ_ONLY[to_role] or (corpse and to_role == "chest") then
    return puppet.refuse_any("Can't put that there")
  end
  if from_role == "hand" or to_role == "hand" then
    local e = cmd.u and screens.entity(cmd) or nil
    if not (e and e.type == "inserter") then
      return
    end
    local okh, held = pcall(function() return e.held_stack end)
    if not (okh and held) then
      return
    end
    if from_role == "hand" and to_role ~= "hand" then
      local to = inventory_for(c, to_role, cmd, nil, own_to)
      if not (to and fi == 1 and ti >= 1 and ti <= #to and held.valid_for_read) then
        return
      end
      local dst = to[ti]
      local before = held.count
      local n = math.floor(tonumber(cmd.n) or 0)
      if n <= 0 or n > before then
        n = before
      end
      local moved = false
      if dst.valid_for_read and not same_item(held, dst) then
        if n == before then
          local oks, swapped = pcall(function() return held.swap_stack(dst) end)
          moved = oks and swapped == true
        end
      else
        moved = transfer(dst, held, n)
      end
      if not moved then
        puppet.refuse_any("Can't put that there")
      end
      changed()
      return
    elseif to_role == "hand" and from_role ~= "hand" then
      local from = inventory_for(c, from_role, cmd, nil, own_from)
      if not (from and ti == 1 and fi >= 1 and fi <= #from) then
        return
      end
      local src = from[fi]
      if not src.valid_for_read then
        return
      end
      local moved = false
      if not held.valid_for_read then
        local before = src.count
        local n = math.floor(tonumber(cmd.n) or 0)
        if n <= 0 or n > before then
          n = before
        end
        moved = transfer(held, src, n)
      end
      if not moved then
        puppet.refuse_any("Can't put that there")
      end
      changed()
      return
    end
    return
  end
  local from_lane = belt_lane_of(from_role)
  if from_lane then
    local e = cmd.u and screens.entity(cmd) or nil
    local to = inventory_for(c, to_role, cmd, nil, own_to)
    if not (e and e.type == "transport-belt" and to and ti >= 1 and ti <= #to) then
      return
    end
    local okl, line = pcall(function() return e.get_transport_line(from_lane) end)
    if not (okl and line) then
      return
    end
    local okn, len = pcall(function() return #line end)
    if not (okn and fi >= 1 and fi <= len) then
      return
    end
    local st = line[fi]
    if not (st and st.valid_for_read) then
      return
    end
    local dst = to[ti]
    local before = st.count
    local n = math.floor(tonumber(cmd.n) or 0)
    if n <= 0 or n > before then
      n = before
    end
    local moved = transfer(dst, st, n)
    if moved then
      screens.belt_lanes_changed(e)
    else
      puppet.refuse_any("Can't put that there")
    end
    changed()
    return
  end
  if belt_lane_of(to_role) then
    puppet.refuse_any("Can't put that there")
    return
  end
  -- (Between a hub's own two inventories, from any distance; never with the character's trash on one side.)
  local intra_hub = (tonumber(cmd.u) or 0) > 0 and not own_from and not own_to
    and (from_role == "chest" or from_role == "trash")
    and (to_role == "chest" or to_role == "trash")
  local from = inventory_for(c, from_role, cmd, intra_hub, own_from)
  local to = inventory_for(c, to_role, cmd, intra_hub, own_to)
  if not (from and to and fi >= 1 and fi <= #from and ti >= 1 and ti <= #to) then
    return
  end
  local src, dst = from[fi], to[ti]
  if not src.valid_for_read or (from == to and fi == ti) then
    return
  end
  local before = src.count
  local n = math.floor(tonumber(cmd.n) or 0)
  if n <= 0 or n > before then
    n = before
  end
  local moved
  if dst.valid_for_read and not same_item(src, dst) then
    -- (Not out of an output slot or a corpse: the other stack would land in it.)
    moved = n == before and not READ_ONLY[from_role] and not (corpse and from_role == "chest") and src.swap_stack(dst)
  else
    moved = transfer(dst, src, n)
  end
  if not moved then
    puppet.refuse_any("Can't put that there")
  end
  changed()
end

-- Factorio's Shift and Ctrl clicks on a slot (LuaPlayer::stack_transfers' four actions): `k`
-- "stack" (Shift+click: this stack), "half" (Shift+right click: half of it), "all" (Ctrl+click:
-- every stack of the item, or of everything from an empty slot) or "allhalf" (Ctrl+right click:
-- half of each). They go to "the other inventory": from the character to the open screen's entity
-- (wherever the game puts it, like an inserter: fuel to fuel, ingredients to the input), from the
-- screen to the character, or with no screen open between the main inventory and the guns, ammo
-- and armour. With a player playing the character (hybrid mode) the game does it itself.
local XFER_ACTIONS = { stack = "stack_transfer", half = "stack_split", all = "inventory_transfer", allhalf = "inventory_split" }
local TOOLBELT = { gun = "guns", ammo = "ammo", armor = "armor" }

-- What Shift+right and Ctrl+right clicks move of a stack: the smaller half, the bigger one staying
-- (37 moves 18, as 2.1.23's stack_transfers does; the cursor's right click takes the bigger half).
local function half_of(n)
  return math.max(1, math.floor(n / 2))
end

-- Where a stack from the character goes with no screen open: the gun, ammo or armour slots for
-- those, back to the main inventory from them.
local function toolbelt_target(c, role, stack)
  if role ~= "main" then
    return character_inventory(c, "main")
  end
  local ok, kind = pcall(function() return stack.prototype.type end)
  local to = ok and TOOLBELT[kind]
  return to and character_inventory(c, to) or nil
end

function M.xfer(cmd)
  local c = puppet.get()
  local kind = tostring(cmd.k or "")
  local role = tostring(cmd.from or "")
  if not (c and XFER_ACTIONS[kind]) then
    return
  end
  local fi = math.floor(tonumber(cmd.fi) or 0)
  if role == "hand" then
    local e = cmd.u and screens.entity(cmd) or nil
    if not (e and e.type == "inserter" and fi == 1) then
      return
    end
    local okh, held = pcall(function() return e.held_stack end)
    if not (okh and held and held.valid_for_read) then
      return
    end
    local before = held.count
    local n = (kind == "half" or kind == "allhalf") and half_of(before) or before
    if stacks.move(held, n, stacks.into(c)) == 0 then
      puppet.refuse_any("Inventory full")
    end
    changed()
    return
  end
  local lane_idx = belt_lane_of(role)
  if lane_idx then
    local e = cmd.u and screens.entity(cmd) or nil
    if not (e and e.type == "transport-belt") then
      return
    end
    local okl, line = pcall(function() return e.get_transport_line(lane_idx) end)
    if not (okl and line) then
      return
    end
    local okn, len = pcall(function() return #line end)
    local line_len = okn and len or 0
    local moved, had = 0, false
    if kind == "stack" or kind == "half" then
      if fi < 1 or fi > line_len then
        return
      end
      local st = line[fi]
      if not (st and st.valid_for_read) then
        return
      end
      had = true
      local count = st.count
      local n = kind == "half" and half_of(count) or count
      moved = stacks.move_line_stack(line, fi, n, stacks.into(c))
    else
      local target_name, target_q
      if fi >= 1 and fi <= line_len then
        local st = line[fi]
        if st and st.valid_for_read then
          target_name = st.name
          target_q = quality_of(st)
        end
      end
      for _, entry in pairs(line.get_contents()) do
        local eq = entry.quality or "normal"
        if not target_name or (entry.name == target_name and eq == target_q) then
          had = true
          local n = kind == "allhalf" and half_of(entry.count) or entry.count
          moved = moved + stacks.move_line_item(line, entry.name, eq, n, stacks.into(c))
        end
      end
    end
    if moved > 0 then
      screens.belt_lanes_changed(e)
    elseif had then
      puppet.refuse_any("Inventory full")
    end
    changed()
    return
  end
  local unit_u = tonumber(cmd.u) or 0
  local sc = storage.f3d.screen
  local own = role == "trash" and cmd.fc == 1 -- the character's own trash slots, with a building open
  -- Only a hub's own screen is asked for its entity here: any other one out of reach refuses, and would again below.
  local hub_open = unit_u > 0 and not own and (role == "chest" or role == "trash")
    and sc ~= nil and sc.entity.valid and sc.entity.type == "space-platform-hub"
  local hub_e = hub_open and screens.entity(cmd, true) or nil
  local hub_intra = hub_e ~= nil and (cmd.trash == 1 or sc.remote or not puppet.can_reach(c, hub_e))
  if hub_intra then
    local from = screens.inventory(role, cmd, true)
    local dst_role = role == "chest" and "trash" or "chest"
    local dst = screens.inventory(dst_role, cmd, true)
    if not (from and dst and fi >= 1 and fi <= #from) then
      return
    end
    local first = from[fi]
    local slots = {}
    if kind == "stack" or kind == "half" then
      if first.valid_for_read then
        slots[1] = fi
      end
    else
      for i = 1, #from do
        local st = from[i]
        if st.valid_for_read and (not first.valid_for_read or same_item(st, first)) then
          slots[#slots + 1] = i
        end
      end
    end
    local moved = 0
    for _, i in ipairs(slots) do
      local st = from[i]
      local n = (kind == "half" or kind == "allhalf") and half_of(st.count) or st.count
      moved = moved + stacks.move(st, n, stacks.into(dst))
    end
    if moved == 0 and #slots > 0 then
      puppet.refuse_any(dst_role == "trash" and "Trash slots full" or "Inventory full")
    end
    changed()
    return
  end
  local mine, from = nil, nil
  if role == "trash" then
    from, own = trash_for(c, cmd, own)
    mine = own and from or nil
  else
    mine = character_inventory(c, role)
    from = mine or screens.inventory(role, cmd)
  end
  if not (from and fi >= 1 and fi <= #from) then
    return
  end
  local e = cmd.u and screens.entity(cmd) or nil
  local to_trash = cmd.trash == 1 and role == "main" and not e
  local trash_inv = to_trash and character_inventory(c, "trash") or nil
  if to_trash and not trash_inv then
    return
  end
  if not mine and not e then
    return
  end
  if mine and e and screens.is_corpse(cmd) then
    return puppet.refuse_any("Can't put that in there")
  end
  local p = puppet.player_of(c)
  if p then
    local ok, moved = pcall(function()
      return p.stack_transfers({ source_inventory = from, index = fi, target = trash_inv or (mine and e) or p,
        transfer_type = defines.inventory_actions[XFER_ACTIONS[kind]] })
    end)
    if ok then
      changed()
      return
    end
  end
  local first = from[fi]
  local slots = {}
  if kind == "stack" or kind == "half" then
    if first.valid_for_read then
      slots[1] = fi
    end
  else
    for i = 1, #from do
      local st = from[i]
      if st.valid_for_read and (not first.valid_for_read or same_item(st, first)) then
        slots[#slots + 1] = i
      end
    end
  end
  local moved = 0
  for _, i in ipairs(slots) do
    local st = from[i]
    local n = (kind == "half" or kind == "allhalf") and half_of(st.count) or st.count
    local dst = (mine and e) or trash_inv or (not mine and c) or toolbelt_target(c, role, st)
    if dst then
      moved = moved + stacks.move(st, n, stacks.into(dst))
    end
  end
  if moved == 0 and #slots > 0 then
    puppet.refuse_any(to_trash and "Trash slots full" or (mine and e and "Can't put that in there" or (mine and "Nowhere to put that" or "Inventory full")))
  end
  changed()
end

-- {i, item}: sets the filter of slot i of the character's main inventory ("" clears it), like
-- Factorio's middle click on a slot.
function M.set_filter(cmd)
  local c = puppet.get()
  local main = main_inventory(c)
  local i = math.floor(tonumber(cmd.i) or 0)
  if not (main and i >= 1 and i <= #main) then
    return
  end
  local item = tostring(cmd.item or "")
  local ok, set = pcall(function()
    if item == "" then
      return main.set_filter(i, nil)
    end
    return main.set_filter(i, item)
  end)
  if not (ok and set ~= false) then
    puppet.refuse_any("Can't filter that slot")
  end
  M.mark_dirty(true)
  changed()
end

-- I1: Factorio's copy-inventory-filter and paste-inventory-filter (Shift+right / Shift+left click
-- on an empty slot): one slot's filter kept for the paste, between the character's main inventory
-- and an open cargo wagon or vehicle (`inv` "main", or "cargo" or "trunk" with its `u`). The whole ItemFilter is kept,
-- quality and comparator too; a slot without a filter copies "none", whose paste clears one. The
-- clipboard is the bridge character's, in storage (it changes only from these commands).
local function filter_inventory(c, cmd)
  local role = tostring(cmd.inv or "main")
  local inv
  if role == "main" then
    inv = main_inventory(c)
  elseif cmd.u and screens.FILTERED_ROLES[role] then
    inv = screens.inventory(role, cmd)
  end
  local i = math.floor(tonumber(cmd.i) or 0)
  if not (inv and i >= 1 and i <= #inv) then
    return nil
  end
  local ok, supports = pcall(function() return inv.supports_filters() end)
  if not (ok and supports) then
    return nil
  end
  return inv, i, role
end

-- {inv, i, u?}: keeps slot i's filter (none too).
function M.copy_filter(cmd)
  local c = puppet.get()
  local inv, i = nil, 0
  if c then
    inv, i = filter_inventory(c, cmd)
  end
  if not inv then
    return
  end
  local ok, f = pcall(function() return inv.get_filter(i) end)
  if not ok then
    return
  end
  local kept = false
  if type(f) == "string" then
    kept = { name = f }
  elseif type(f) == "table" and type(f.name) == "string" then
    -- A comparator only with a quality (an any-quality filter has neither).
    local q = type(f.quality) == "string" and f.quality or nil
    kept = { name = f.name, quality = q, comparator = q and f.comparator or nil }
  end
  storage.f3d.filter_clip = { f = kept }
end

-- {inv, i, u?}: sets slot i's filter to the one copied (clears it when none was); nothing before a copy.
function M.paste_filter(cmd)
  local clip = storage.f3d.filter_clip
  local c = puppet.get()
  if not (clip and c) then
    return
  end
  local inv, i, role = filter_inventory(c, cmd)
  if not inv then
    return
  end
  local f = clip.f
  local ok, set = pcall(function()
    if f then
      return inv.set_filter(i, { name = f.name, quality = f.quality, comparator = f.comparator })
    end
    return inv.set_filter(i, nil)
  end)
  if not (ok and set ~= false) then
    puppet.message("Can't filter that slot")
  end
  if role == "main" then
    M.mark_dirty(true)
    changed()
  else
    screens.refresh()
  end
end

local SORTABLE_ROLES = { main = true, trash = true, chest = true, cargo = true, trunk = true }

-- Sorts and merges an inventory: the character's main/trash, or an open screen's chest/cargo/trunk/trash.
function M.sort(cmd)
  local c = puppet.get()
  local role = tostring(cmd.inv or "main")
  if not (c and SORTABLE_ROLES[role]) then
    return
  end
  local u = tonumber(cmd.u)
  local inventory
  if u and u ~= 0 then
    inventory = screens.inventory(role, cmd)
  else
    inventory = character_inventory(c, role) or screens.inventory(role, cmd)
  end
  if inventory then
    local ok = pcall(function() inventory.sort_and_merge() end)
    if ok then
      if (not u or u == 0) and (role == "main" or role == "trash") then
        storage.f3d.slots_sig = nil
        M.mark_dirty(true)
      end
      changed()
    end
  end
end

-- Puts an item in quickbar slot i (1-100), or clears it with "". With `rec` (I3), a library record
-- instead of an item (see clean_rec). `q`: the pin's quality; without one the pin has none, as before.
function M.qb_set(cmd)
  local qb = quickbar()
  local i = math.floor(tonumber(cmd.i) or 0)
  local item = tostring(cmd.item or "")
  local rec = nil
  if cmd.rec ~= nil then
    rec = clean_rec(cmd.rec)
    if not rec then
      return
    end
    item = ""
  end
  if i < 1 or i > QUICKBAR_SIZE or (item ~= "" and not prototypes.item[item]) then
    return
  end
  qb.recs = qb.recs or {}
  qb.recs[i] = nil
  local quality = item ~= "" and type(cmd.q) == "string" and prototypes.quality[cmd.q] and cmd.q or nil
  qb.quals = qb.quals or {}
  qb.quals[i] = nil
  local p = quickbar_player()
  if p then
    local page, slot = page_and_slot(i)
    -- The filter is required but may be nil (clears the slot).
    local value = item ~= "" and item or nil
    if rec then
      local r = rec.src ~= "mine" and M.library and M.library.record_of(rec.src, rec.ix)
      if r then
        value = { type = "record", record = r }
      else
        qb.recs[i] = rec  -- the client's own record (or one gone from the game): the mod keeps it
      end
    end
    if quality and quality ~= "normal" then -- (a bare name is the normal quality's filter)
      value = { type = "filter", filter = { name = item, quality = quality } }
    end
    local ok, err = pcall(p.set_quick_bar_slot, page, slot, value)
    if not ok and quality and quality ~= "normal" then
      ok, err = pcall(p.set_quick_bar_slot, page, slot, item) -- (a Factorio that takes no quality here)
    end
    if not ok and rec and not qb.recs[i] then
      -- A Factorio whose quickbar takes no records: the mod keeps this one, the player's slot stays empty.
      qb.recs[i] = rec
      ok, err = pcall(p.set_quick_bar_slot, page, slot, nil)
    end
    if not ok then
      puppet.refuse_any("Can't set the quickbar: " .. tostring(err))
    end
  else
    qb.items[i] = item ~= "" and item or nil
    qb.quals[i] = quality
    qb.recs[i] = rec
  end
  send_quickbar()
end

-- Selects a quickbar slot (0 for none), kept and sent back in `qb` (sel, held); nothing in the game
-- uses it, and no client sends it since the Factorio-style quickbar (kept for tests).
function M.qb_sel(cmd)
  local qb = quickbar()
  local i = math.floor(tonumber(cmd.i) or 0)
  if i >= 0 and i <= QUICKBAR_SIZE then
    qb.sel = i
    send_quickbar()
  end
end

-- Shows quickbar page p (1-10).
function M.qb_page(cmd)
  local qb = quickbar()
  local p = math.floor(tonumber(cmd.p) or 0)
  if p >= 1 and p <= QUICKBAR_SIZE / 10 then
    qb.page = p
    local player = quickbar_player()
    if player then
      pcall(player.set_active_quick_bar_page, 1, p)
    end
    send_quickbar()
  end
end

---------------------------------------------------------------------------------------------

function M.tick()
  local c = puppet.get()
  if c and game.tick % SLOTS_INTERVAL == 0 then
    send_slots(c, storage.f3d)
    -- In hybrid mode the player can change the quickbar in the Factorio window too.
    if quickbar_player() then
      local list, page, recs, quals = quickbar_state()
      local qb = quickbar()
      if table.concat(list, ",") .. "|" .. page .. "|" .. qb.sel .. "|" .. rec_sig(recs) .. "|" .. qual_sig(quals) ~= qb.sig then
        send_quickbar()
      end
    end
  end
end

function M.register()
  script.on_event({
    defines.events.on_player_main_inventory_changed,
    defines.events.on_player_ammo_inventory_changed,
    defines.events.on_player_armor_inventory_changed,
    defines.events.on_player_gun_inventory_changed,
    defines.events.on_player_trash_inventory_changed,
  }, function(event)
    M.mark_dirty()
    if event and event.name == defines.events.on_player_main_inventory_changed then
      alt_mode.on_player_event(event)
    end
  end)
  -- (alt_now) Factorio's own window (hybrid): a chest's Alt-mode icons follow a take, put or fast transfer at once.
  script.on_event({
    defines.events.on_player_fast_transferred,
    defines.events.on_player_cursor_stack_changed,
  }, alt_mode.on_player_event)
end

-- After a handshake: everything again for the new client.
function M.send_initial()
  local s = storage.f3d
  inv_handle_cache[s] = nil
  s.slots_sig = nil
  s.inv_fast_sig = nil
  s.inv_full_tick = nil
  s.main_slots_sig = nil
  s.planner_icons_cache = nil
  s.planner_isig_cache = nil
  s.inv_filters_cache = nil
  s.inv_fsig_cache = nil
  s.inv_filter_tick = nil
  s.inv_dirty = true
  s.inv_filter_dirty = true
  local c = puppet.get()
  if c then
    send_slots(c, s, true)
  end
  send_quickbar()
end

M.character_inventory = character_inventory

return M
