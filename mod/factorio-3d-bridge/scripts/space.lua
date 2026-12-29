-- Space Age's gameplay screens and what they need, for machine screens (screens.lua) and the
-- client's space map:
--   hub        a space platform hub: the platform's state, speed, weight, thrusters and their
--              fuel, its schedule (records, wait conditions, interrupts), its requests from
--              planets (logistic sections with "import from", minimum delivery counts), and
--              whether it provides to other platforms
--   silo       a rocket silo: its status, automatic launches, and where its rocket can go; `ride`
--              takes the character up in the rocket
--   pad        a cargo landing pad: its requests and its circuit settings (a cargo bay opens its
--              hub's or pad's screen: screens.lua)
--   collector  an asteroid collector's chunk filters
--   eff, rq    a machine's module effects (quality among them) and its recipe's quality
--   smap       the solar system: space locations with their star map positions, the connections
--              between them with their length and asteroid danger (on request)
--   ach        asteroid chunks floating near the focus on a platform
--   nb         (in `planet`) the entities that can't be built on this surface, and why
-- and the commands that change them. Commands run from on_udp_packet_received, which every peer
-- replays alike; nothing here keeps module state except prototype-derived caches.

local registry = require("scripts.registry")
local transport = require("scripts.transport")
local world = require("scripts.world")
local puppet = require("scripts.puppet")
local platforms = require("scripts.platforms")
local modules = require("scripts.modules")
local interrupts = require("scripts.interrupts")
local conditions = require("scripts.surface_conditions")
local schedule_edit = require("scripts.schedule_edit")

local M = {}

local CHUNK_INTERVAL = 10
local MAX_CHUNKS = 300
local MAX_SECTIONS = 20
-- A section shows its first MAX_FILTERS requests, and more while all sections together show fewer than MAX_SHOWN: they
-- go in one message, which has to fit in one datagram. A character's and a chest's have every active section's requests
-- in it besides (logistics.lua), so with many of those fewer are shown, ROOM_FOR both ways together. What isn't shown
-- is counted (`n`) and kept by every change.
local MAX_FILTERS = 100
local MAX_SHOWN = 400
local ROOM_FOR = 1100
local SECTION_SIZE = 1000 -- utility-constants.lua's max_logistic_filter_count

local function define_index(name)
  local ok, index = pcall(function() return defines.inventory[name] end)
  return ok and index or nil
end

local function try(fn, ...)
  local ok, v = pcall(fn, ...)
  if ok then
    return v
  end
  return nil
end

local function bit(v)
  return v and 1 or 0
end

-- A prototype's name: 2.1 gives LuaObjects (userdata) where names were asked for (a filter's
-- import_from, get_recipe's quality, a collector's filter).
local function name_of(v)
  if type(v) == "table" or type(v) == "userdata" then
    return v.name
  end
  return v
end

-- The screen kind for Space Age's entities, or nil.
function M.kind(e)
  local t = e.type
  if t == "space-platform-hub" then
    return "hub"
  elseif t == "cargo-landing-pad" then
    return "pad"
  elseif t == "asteroid-collector" then
    return "collector"
  end
  return nil
end

-- Kinds whose get_output_inventory isn't shown as "output".
function M.no_output(kind)
  return kind == "hub" or kind == "pad"
end

-- Adds this module's inventories through add(role, inventory): the hub's and pad's trash, the
-- silo's rocket cargo and trash.
function M.add_inventories(e, kind, add)
  local names
  if kind == "hub" then
    names = { { "trash", "hub_trash" } }
  elseif kind == "pad" then
    names = { { "trash", "cargo_landing_pad_trash" } }
  elseif kind == "silo" then
    names = { { "rocket", "rocket_silo_rocket" }, { "trash", "rocket_silo_trash" } }
  end
  for _, pair in ipairs(names or {}) do
    local index = define_index(pair[2])
    local inv = index and try(function() return e.get_inventory(index) end)
    if inv then
      add(pair[1], inv)
    end
  end
end

---------------------------------------------------------------------------------------------
-- Qualities

-- The names of the qualities the force has unlocked, normal first (by level).
local function qualities(force)
  local out = {}
  pcall(function()
    local list = {}
    for name, q in pairs(prototypes.quality) do
      if not q.hidden and force.is_quality_unlocked(name) then
        list[#list + 1] = { name, q.level }
      end
    end
    table.sort(list, function(a, b) return a[2] < b[2] end)
    for _, q in ipairs(list) do
      out[#out + 1] = q[1]
    end
  end)
  return out
end

M.qualities = qualities

local function quality_ok(name)
  return type(name) == "string" and name ~= "" and try(function() return prototypes.quality[name] end) ~= nil
end

---------------------------------------------------------------------------------------------
-- Logistic sections (the hub's requests from planets, a landing pad's requests from orbit)

local VALID_COMPARATORS = {
  ["="] = true, ["≠"] = true, ["!="] = true, ["<"] = true, ["≤"] = true, ["<="] = true, [">"] = true, ["≥"] = true, [">="] = true,
}

local function normalize_comparator(cmp)
  if type(cmp) ~= "string" then
    return "="
  end
  if cmp == "!=" then return "≠" end
  if cmp == "<=" then return "≤" end
  if cmp == ">=" then return "≥" end
  return VALID_COMPARATORS[cmp] and cmp or "="
end

local function wire_comparator(cmp)
  if type(cmp) ~= "string" or cmp == "" or cmp == "=" then
    return nil
  end
  if cmp == "!=" then return "≠" end
  if cmp == "<=" then return "≤" end
  if cmp == ">=" then return "≥" end
  return VALID_COMPARATORS[cmp] and cmp or nil
end

M.normalize_comparator = normalize_comparator

-- One filter: [item, quality ("" any), min, max (-1 none), import from ("" anywhere), minimum
-- delivery count (-1 the default), comparator? (only when ~= "=")]. nil for a signal or fluid, which a section has from a
-- group it shares with a combinator: the client would take it for an item of that name.
local function filter_out(f)
  local v = f.value
  if type(v) ~= "table" or not v.name or (v.type or "item") ~= "item" then
    return nil
  end
  local out = {
    name_of(v.name), name_of(v.quality) or "", math.floor(f.min or 0), f.max and math.floor(f.max) or -1,
    name_of(f.import_from) or "", f.minimum_delivery_count and math.floor(f.minimum_delivery_count) or -1,
  }
  local cmp = wire_comparator(v.comparator)
  if cmp then
    out[7] = cmp
  end
  return out
end

-- What a section holds now, as the game gives it, without its empty slots: requests, and a shared group's signals.
local function filters_in(sec)
  local out = {}
  for _, f in pairs(sec.filters or {}) do
    if type(f.value) == "table" and f.value.name then
      out[#out + 1] = f
    end
  end
  return out
end

-- Group details { [name] = { member_count, { item1, item2, ... } } } for Factorio's logistic group
-- picker popup (up to 50 groups, 4 preview item/signal names each). nil when the API gives none.
function M.group_details(force, groups)
  if not (force and type(groups) == "table") then
    return nil
  end
  local out = {}
  local limit = math.min(#groups, 50)
  for i = 1, limit do
    local name = groups[i]
    if type(name) == "string" and name ~= "" then
      local g = try(function() return force.get_logistic_group(name) end)
      if type(g) == "table" then
        local count = type(g.members) == "table" and #g.members or 0
        local icons, seen = {}, {}
        if type(g.filters) == "table" then
          for _, f in pairs(g.filters) do
            local v = type(f) == "table" and f.value
            local iname = type(v) == "table" and name_of(v.name) or nil
            if type(iname) == "string" and iname ~= "" and not seen[iname] then
              seen[iname] = true
              icons[#icons + 1] = iname
              if #icons >= 4 then
                break
              end
            end
          end
        end
        out[name] = { count, icons }
      end
    end
  end
  return next(out) and out or nil
end

-- [{i, g (group), on, m (multiplier), man (can be edited), n (requests and signals in it), f = [filter, ...] (the shown
-- requests)}, ...]
function M.sections_of(e)
  local secs = try(function() return e.get_logistic_sections() end)
  if not secs then
    return nil
  end
  return M.sections_list(secs)
end

-- The same from anything with `sections` (LuaLogisticSections, or a character's requester
-- LuaLogisticPoint).
function M.sections_list(secs)
  local out, active = {}, 0
  for i, sec in ipairs(try(function() return secs.sections end) or {}) do
    if #out >= MAX_SECTIONS then
      break
    end
    local rec = { i = i, g = sec.group or "", on = bit(sec.active), m = sec.multiplier or 1, man = 1, n = 0, f = {} }
    local manual = try(function() return sec.is_manual end)
    if manual == false then
      rec.man = 0
    end
    for _, f in ipairs(filters_in(sec)) do
      rec.n = rec.n + 1
      rec.f[#rec.f + 1] = filter_out(f)
    end
    active = active + rec.on * #rec.f
    out[#out + 1] = rec
  end
  local room = math.min(MAX_SHOWN, ROOM_FOR - active)
  for _, rec in ipairs(out) do
    for k = #rec.f, math.max(MAX_FILTERS, room) + 1, -1 do
      rec.f[k] = nil
    end
    room = room - #rec.f
  end
  return out
end

local function filter_in(entry)
  if type(entry) ~= "table" or type(entry[1]) ~= "string" or not prototypes.item[entry[1]] then
    return nil
  end
  local quality = quality_ok(entry[2]) and entry[2] or "normal"
  local cmp = normalize_comparator(entry[7])
  local f = { value = { type = "item", name = entry[1], quality = quality, comparator = cmp },
    min = math.max(0, math.floor(tonumber(entry[3]) or 0)) }
  if entry[2] == "" and f.min == 0 then
    f.value.quality, f.value.comparator = nil, nil -- any quality (LogisticFilter: only a request for none may have it)
  end
  local max = tonumber(entry[4])
  if max and max >= 0 then
    f.max = math.max(f.min, math.floor(max))
  end
  local from = entry[5]
  if type(from) == "string" and from ~= "" and prototypes.space_location[from] then
    f.import_from = from
  end
  local mdc = tonumber(entry[6])
  if mdc and mdc >= 0 then
    f.minimum_delivery_count = math.floor(mdc)
  end
  return f
end

local MAX_TRANSFERS = 100

local function transfer_entries(tbl)
  if type(tbl) ~= "table" then
    return nil
  end
  local acc = {}
  for k, v in pairs(tbl) do
    local name, q, count
    if type(k) == "string" and type(v) == "number" then
      name, count = k, v
    elseif type(k) == "table" and k.name and type(v) == "number" then
      name, q, count = name_of(k.name), name_of(k.quality), v
    elseif type(v) == "table" and v.name and type(v.count) == "number" then
      name, q, count = name_of(v.name), name_of(v.quality), v.count
    end
    if type(name) == "string" and name ~= "" and count and count > 0 then
      q = (type(q) == "string" and q ~= "") and q or "normal"
      local key = name .. "/" .. q
      local entry = acc[key]
      if entry then
        entry[2] = entry[2] + math.floor(count + 0.5)
      else
        acc[key] = { name, math.floor(count + 0.5), q }
      end
    end
  end
  local out = {}
  for _, e in pairs(acc) do
    if e[3] == "normal" then
      out[#out + 1] = { e[1], e[2] }
    else
      out[#out + 1] = { e[1], e[2], e[3] }
    end
  end
  if #out == 0 then
    return nil
  end
  table.sort(out, function(a, b)
    if a[1] ~= b[1] then
      return a[1] < b[1]
    end
    return (a[3] or "normal") < (b[3] or "normal")
  end)
  for i = MAX_TRANSFERS + 1, #out do
    out[i] = nil
  end
  return out
end

-- Reads targeted_items_deliver and targeted_items_pickup from a LuaLogisticPoint.
function M.point_transfers(point)
  if not point then
    return nil, nil
  end
  local del = transfer_entries(try(function() return point.targeted_items_deliver end))
  local pick = transfer_entries(try(function() return point.targeted_items_pickup end))
  return del, pick
end

-- What tells a request (filter_out's form) from the others of its section: the item and its quality.
local function key_of(entry)
  return tostring(entry[1]) .. "/" .. tostring(entry[2] or "") .. "/" .. normalize_comparator(entry[7])
end

local function position_of(list, key, but)
  for i, f in ipairs(list) do
    local entry = i ~= but and filter_out(f)
    if entry and key_of(entry) == key then
      return i
    end
  end
  return nil
end

-- One request of a section: `was` becomes `now` (either may be missing: a new one, one taken away). The others stay as
-- the section has them, whatever the client saw. Returns why it can't be done, or nil.
local function change_request(sec, was, now)
  local list, at = filters_in(sec), nil
  if was then
    at = position_of(list, key_of(was))
    if not at then
      return "That request isn't in the section any more"
    end
  end
  if now then
    local f = filter_in(now)
    if not f then
      return "That can't be requested"
    end
    if position_of(list, key_of(filter_out(f)), at) then
      return "That is requested in this section already"
    end
    if at then
      f.request_from = list[at].request_from -- (not in the window)
    elseif #list >= SECTION_SIZE then
      return "No more requests fit in that section"
    end
    list[at or #list + 1] = f
  else
    table.remove(list, at)
  end
  sec.filters = list
  return nil
end

-- A client that doesn't know `was` and `now` sends all the requests it shows: those it left as they were stay exactly
-- that, and what it wasn't sent, the requests after the first `shown` and a shared group's signals, is kept. Returns why
-- it can't be done, or nil.
local function change_shown(sec, entries, shown)
  local function text(entry)
    local parts = {}
    for i = 1, 7 do
      parts[i] = tostring(entry[i])
    end
    return table.concat(parts, "/")
  end
  local same, rest, out, has, count = {}, {}, {}, {}, 0
  for _, f in ipairs(filters_in(sec)) do
    local sent = filter_out(f)
    count = count + (sent and 1 or 0)
    if sent and count <= shown then
      same[text(sent)] = f
    else
      rest[#rest + 1] = f
    end
  end
  for _, entry in ipairs(entries) do
    local f = type(entry) == "table" and same[text(entry)] or filter_in(entry)
    if f then
      out[#out + 1] = f
      has[key_of(filter_out(f))] = true
    end
  end
  for _, f in ipairs(rest) do
    local entry = filter_out(f)
    if not (entry and has[key_of(entry)]) then
      out[#out + 1] = f
    end
  end
  if #out > SECTION_SIZE then
    return "No more requests fit in that section"
  end
  sec.filters = out
  return nil
end

-- {u, i (section index, 0 adds one), del? 1, was? now? (one request changed), f? [filters] (an older client),
-- g? group, on? 0/1, m? multiplier}
function M.set_section(e, cmd)
  M.write_section(e.get_logistic_sections(), cmd)
end

-- set_section on anything with add_section / get_section / remove_section (an entity's
-- LuaLogisticSections or the character's requester LuaLogisticPoint).
function M.write_section(secs, cmd)
  local i = math.floor(tonumber(cmd.i) or 0)
  if cmd.del == 1 then
    -- Sections go by index, which shifts when another player removes one: the client says which one it was shown
    -- (its group, how many requests, the first of them).
    if cmd.was_g ~= nil then
      local sec = secs.get_section(i)
      local list = sec and filters_in(sec)
      local first = nil -- the first shown: a shared group's signals aren't (filter_out)
      for _, f in ipairs(list or {}) do
        first = first or filter_out(f)
      end
      if not sec or (sec.group or "") ~= cmd.was_g or (cmd.was_n ~= nil and #list ~= cmd.was_n)
          or (type(cmd.was_1) == "table" and not (first and key_of(first) == key_of(cmd.was_1))) then
        return puppet.refuse_any("That section has changed")
      end
    end
    if not secs.remove_section(i) then
      puppet.refuse_any("That section can't be removed")
    end
    return
  end
  local sec
  if i == 0 then
    if type(cmd.g) == "string" and cmd.g ~= "" then
      sec = secs.add_section(cmd.g)
    else
      sec = secs.add_section()
    end
    if not sec then
      return puppet.refuse_any("No more sections fit")
    end
  else
    sec = secs.get_section(i)
    if not sec then
      return puppet.refuse_any("No such section")
    end
  end
  local ok_man, is_man = pcall(function() return sec.is_manual end)
  if ok_man and is_man == false then
    puppet.refuse_any("That section is read-only")
    return
  end
  local refused = nil
  local ok_edit, edit_err = pcall(function()
    local was, now = type(cmd.was) == "table" and cmd.was or nil, type(cmd.now) == "table" and cmd.now or nil
    if was or now then
      refused = change_request(sec, was, now)
    elseif type(cmd.f) == "table" then
      local shown = i == 0 and SECTION_SIZE or 0
      for _, rec in ipairs(i ~= 0 and M.sections_list(secs) or {}) do
        shown = rec.i == i and #rec.f or shown
      end
      refused = change_shown(sec, cmd.f, shown)
    end
    -- A section's group: one of the force's groups or a new name ("" takes it out of its group).
    if i ~= 0 and type(cmd.g) == "string" and #cmd.g <= 200 then
      sec.group = cmd.g
    end
    if cmd.on == 0 or cmd.on == 1 then
      sec.active = cmd.on == 1
    end
    local m = tonumber(cmd.m)
    if m and m >= 0 then
      sec.multiplier = m
    end
  end)
  if refused or not ok_edit then
    puppet.refuse_any(refused or "Can't edit section: " .. tostring(edit_err))
  end
end

---------------------------------------------------------------------------------------------
-- The space platform hub

-- A schedule's record, or an interrupt's target, as the client sees it and sends it back (record_in).
local function record_out(rec)
  return { station = rec.station or "", wait_conditions = rec.wait_conditions or {}, temporary = rec.temporary or nil,
    created_by_interrupt = rec.created_by_interrupt or nil, allows_unloading = rec.allows_unloading }
end

-- Platform schedules are LuaSchedules like a train's, with space locations for stations.
local function schedule_of(p)
  local sched = try(function() return p.get_schedule() end)
  if not sched then
    return nil
  end
  local records = {}
  for _, rec in pairs(try(function() return sched.get_records() end) or {}) do
    records[#records + 1] = record_out(rec)
  end
  local interrupts = {}
  for _, int in pairs(try(function() return sched.get_interrupts() end) or {}) do
    local targets = {}
    for _, rec in pairs(int.targets or {}) do
      targets[#targets + 1] = record_out(rec)
    end
    interrupts[#interrupts + 1] = { name = int.name or "", conditions = int.conditions or {}, targets = targets,
      inside_interrupt = int.inside_interrupt and true or false }
  end
  return { current = try(function() return sched.current end) or 0, records = records,
    group = try(function() return sched.group end) or "", interrupts = interrupts }
end

-- Thrusters on the platform: [count, working], and their fuel and oxidizer [[fluid, amount, capacity]].
local function thrusters(surface)
  local count, working, fluids, order = 0, 0, {}, {}
  if not registry.has_type("thruster") then
    return { 0, 0 }, {}
  end
  for _, t in pairs(surface.find_entities_filtered({ type = "thruster" })) do
    count = count + 1
    if t.status == defines.entity_status.working then
      working = working + 1
    end
    for i = 1, (try(function() return t.fluids_count end) or 0) do
      local fl = try(function() return t.get_fluid(i) end)
      local cap = try(function() return t.get_fluid_capacity(i) end) or 0
      if fl then
        local acc = fluids[fl.name]
        if not acc then
          acc = { fl.name, 0, 0 }
          fluids[fl.name] = acc
          order[#order + 1] = fl.name
        end
        acc[2] = acc[2] + fl.amount
        acc[3] = acc[3] + cap
      end
    end
  end
  local out = {}
  table.sort(order)
  for _, name in ipairs(order) do
    local acc = fluids[name]
    out[#out + 1] = { name, math.floor(acc[2] + 0.5), math.floor(acc[3] + 0.5) }
  end
  return { count, working }, out
end

local function destinations(force)
  local out = {}
  pcall(function()
    for name in pairs(prototypes.space_location) do
      if force.is_space_location_unlocked(name) then
        out[#out + 1] = name
      end
    end
  end)
  table.sort(out)
  return out
end

-- gui.hub: {i, n, st, pa, sp, w, loc?, from?, to?, d?, len?, th: [count, working], fuel, sched,
-- sec, prov, dest}
local function hub_info(e)
  local p = platforms.of_surface(e.surface)
  if not p then
    return nil
  end
  local info = { i = p.index, n = p.name, st = platforms.state_name(p.state), pa = bit(p.paused),
    sp = math.floor((p.speed or 0) * 600 + 0.5) / 10, w = math.floor((try(function() return p.weight end) or 0) + 0.5) }
  local loc = p.space_location
  if loc then
    info.loc = loc.name
  end
  info.from, info.to, info.d, info.len = platforms.journey(p)
  info.th, info.fuel = thrusters(e.surface)
  info.sched = schedule_of(p)
  info.sec = M.sections_of(e)
  info.prov = bit(try(function() return e.providing_to_other_platforms end))
  info.reqc = bit(try(function() return e.request_missing_construction_materials end))
  info.dest = destinations(e.force)
  -- The force's platform interrupts by name, for "+ Add interrupt" (interrupts.lua).
  info.ints = try(interrupts.names, e.force, "platform")
  return info
end

-- The platform's schedule from its hub's screen: {u, records} / {u, i} / {u, interrupts}, in the
-- shapes gui.hub.sched has. Records name space locations; anything else is refused.
local function record_in(force, rec)
  if type(rec) ~= "table" or type(rec.station) ~= "string" then
    return nil
  end
  local ok = false
  for _, d in ipairs(destinations(force)) do
    ok = ok or d == rec.station
  end
  if not ok then
    return nil
  end
  local out = { station = rec.station }
  if type(rec.wait_conditions) == "table" then
    out.wait_conditions = rec.wait_conditions
  end
  if rec.allows_unloading == false then
    out.allows_unloading = false
  end
  -- An interrupt's stop goes when the platform has been there: without these it would stay in the schedule.
  if rec.temporary == true then
    out.temporary = true
    out.created_by_interrupt = rec.created_by_interrupt == true or nil
  end
  return out
end

function M.set_schedule(e, cmd)
  local p = platforms.of_surface(e.surface)
  if type(cmd.records) ~= "table" then
    return puppet.refuse_any("That isn't a schedule")
  end
  local records = {}
  for _, rec in ipairs(cmd.records) do
    local r = record_in(e.force, rec)
    if r then
      records[#records + 1] = r
    end
  end
  local schedule = p.get_schedule()
  interrupts.with_temporary(schedule.get_records() or {}, records)
  -- (As a train's, trains.lua: it goes on to where it was going, a waiting one keeps its time, a paused one stays so.)
  schedule_edit.apply(schedule, p, "paused", records)
end

-- {i, keep?}, as trains.go_to: with keep 1 set_schedule has seen to it.
function M.go_to(e, cmd)
  if cmd.keep == 1 then
    return
  end
  platforms.of_surface(e.surface).get_schedule().go_to_station(math.floor(tonumber(cmd.i) or 1))
end

function M.set_interrupts(e, cmd)
  if type(cmd.interrupts) ~= "table" then
    return puppet.refuse_any("Those aren't interrupts")
  end
  local list = {}
  for _, int in ipairs(cmd.interrupts) do
    if type(int) == "table" then
      local targets = {}
      for _, rec in ipairs(type(int.targets) == "table" and int.targets or {}) do
        targets[#targets + 1] = record_in(e.force, rec)
      end
      list[#list + 1] = { name = tostring(int.name or ""), conditions = type(int.conditions) == "table" and int.conditions or {},
        targets = targets, inside_interrupt = int.inside_interrupt == true or int.inside_interrupt == 1 }
    end
  end
  -- The force's, as a train's (interrupts.lua): one it has already is added as it is, a change
  -- is made for every platform that has it.
  interrupts.set(platforms.of_surface(e.surface).get_schedule(), e.force, "platform", list)
end

-- {u, old, new}: Factorio's "Edit interrupt name", for every platform of the force that has it.
function M.rename_interrupt(e, cmd)
  local refused = interrupts.rename(platforms.of_surface(e.surface).get_schedule(), e.force, "platform", cmd.old, cmd.new)
  if refused then
    puppet.refuse_any(refused)
  end
end

-- {u, prov?: 0/1, reqc?: 0/1, pa?: 0/1}: provide to other platforms; request missing construction
-- materials; pause the platform.
function M.set_hub(e, cmd)
  if cmd.prov == 0 or cmd.prov == 1 then
    e.providing_to_other_platforms = cmd.prov == 1
  end
  if cmd.reqc == 0 or cmd.reqc == 1 then
    pcall(function() e.request_missing_construction_materials = cmd.reqc == 1 end)
  end
  if cmd.pa == 0 or cmd.pa == 1 then
    platforms.of_surface(e.surface).paused = cmd.pa == 1
  end
end

---------------------------------------------------------------------------------------------
-- Rocket silos

local silo_states
local function silo_status(e)
  if not silo_states then
    silo_states = {}
    for name, v in pairs(defines.rocket_silo_status) do
      silo_states[v] = name
    end
  end
  local s = try(function() return e.rocket_silo_status end)
  return s and silo_states[s] or ""
end

local function launch_targets(e)
  local out = {}
  local planet = platforms.planet_of(e.surface)
  local list = try(function() return e.force.platforms end) or {}
  for _, p in pairs(list) do
    if p.valid and p.scheduled_for_deletion == 0 then
      local loc = p.space_location
      if planet and loc and loc.name == planet then
        out[#out + 1] = { p.index, p.name, platforms.state_name(p.state) }
      end
    end
  end
  table.sort(out, function(a, b) return a[1] < b[1] end)
  return out
end

local function silo_starter_pack(e)
  local inv = try(function() return e.get_inventory(defines.inventory.rocket_silo_rocket) end)
  if not inv then
    return nil, nil
  end
  for i = 1, #inv do
    local stack = inv[i]
    if stack and stack.valid_for_read then
      local proto = prototypes.item[stack.name]
      if proto and proto.type == "space-platform-starter-pack" then
        local q = try(function() return stack.quality and stack.quality.name end)
        return stack.name, q
      end
    end
  end
  return nil, nil
end

-- Whether a silo's rockets go to space platforms (Space Age's silo). Factorio launches none of them
-- without one to go to ("Rocket cannot be launched without a destination space platform"); the base
-- game's go up without a destination.
local function needs_platform(e)
  return try(function() return e.prototype.launch_to_space_platforms end) == true
end

-- Adds to gui.rk: st (rocket_silo_status), auto (sends to orbit by itself), tr (automatic
-- requests from space platforms, use_transitional_requests), sp (1 if the rocket carries a
-- space-platform-starter-pack), pf (1 if its rockets need a platform to go to, 0 if they just
-- launch), to (platforms in orbit that a rocket can go to: [[index, name, state], ...]),
-- pl (whether this silo supplies space platforms: its prototype's launch_to_space_platforms),
-- tl (1 while travelling to platforms isn't researched).
function M.silo_info(e, rk)
  rk.st = silo_status(e)
  rk.auto = bit(try(function() return e.send_to_orbit_automatically end))
  rk.tr = bit(try(function() return e.use_transitional_requests end))
  rk.sp = silo_starter_pack(e) and 1 or 0
  rk.pf = needs_platform(e) and 1 or 0
  rk.to = launch_targets(e)
  rk.pl = bit(try(function() return e.prototype.launch_to_space_platforms end))
  if try(function() return e.force.unlock_travel_to_space_platforms end) == false then
    rk.tl = 1
  end
  return rk
end

-- {u, auto?: 0/1, tr?: 0/1}
function M.set_silo(e, cmd)
  if cmd.auto == 0 or cmd.auto == 1 then
    e.send_to_orbit_automatically = cmd.auto == 1
  end
  if cmd.tr == 0 or cmd.tr == 1 then
    pcall(function() e.use_transitional_requests = cmd.tr == 1 end)
  end
end

-- {u, to?: platform index}: launch the rocket that stands ready to platform `to`, orbiting this
-- planet: its hub when it has one, else the starter pack the platform is waiting for.
function M.launch(e, cmd)
  -- Without a platform (no Space Age) the rocket just launches: Factorio decides whether it may, and
  -- says why not. Space Age's would go up with its cargo and nowhere to take it: refused.
  if cmd.to == nil then
    if needs_platform(e) then
      return puppet.refuse_any("The rocket needs a space platform in orbit to go to")
    end
    local ok, launched = pcall(function() return e.launch_rocket() end)
    if not ok then
      return puppet.refuse_any("Can't launch: " .. tostring(launched))
    end
    if not launched then
      puppet.refuse_any("The rocket isn't ready")
    end
    return
  end
  local target
  for _, p in pairs(try(function() return e.force.platforms end) or {}) do
    if p.valid and p.index == math.floor(tonumber(cmd.to) or -1) then
      target = p
    end
  end
  if not target then
    return puppet.refuse_any("No such platform")
  end
  if target.scheduled_for_deletion ~= 0 then
    return puppet.refuse_any("That platform is being deleted")
  end
  local loc = target.space_location
  if not (loc and loc.name == platforms.planet_of(e.surface)) then
    return puppet.refuse_any("That platform isn't in orbit here")
  end
  -- A platform still waiting for its starter pack gets it from any rocket that carries one: the
  -- game launches that by itself (seen in 2.1.23).
  local dest
  if target.hub and target.hub.valid then
    dest = { type = defines.cargo_destination.station, station = target.hub }
  else
    dest = { type = defines.cargo_destination.space_platform, space_platform = target }
  end
  -- launch_rocket(destination?, character?) takes its arguments in order (2.1.23).
  local ok, launched = pcall(function() return e.launch_rocket(dest) end)
  if not ok then
    return puppet.refuse_any("Can't launch: " .. tostring(launched))
  end
  if not launched then
    puppet.refuse_any("The rocket isn't ready")
  end
end

-- {u, to: platform index}: the character gets into the rocket standing ready and rides it up to
-- platform `to`'s hub, as a player does from the silo. launch_rocket's second argument puts a
-- character in the rocket's cargo pod; it works without a player (2.1.23): the pod climbs with the
-- character for about 20 s, changes surface, comes down onto the platform and leaves the
-- character inside the hub (LuaControl.hub). The client follows it all through `me`.
function M.ride(e, cmd)
  local c = puppet.get()
  if not c then
    return
  end
  if puppet.pod(c) or puppet.hub(c) then
    return puppet.refuse_any("You're already on your way")
  end
  if puppet.vehicle(c) then
    return puppet.refuse_any("Get out of the vehicle first")
  end
  if not c.can_reach_entity(e) then
    return puppet.refuse("The rocket silo is out of reach")
  end
  local target
  for _, p in pairs(try(function() return e.force.platforms end) or {}) do
    if p.valid and p.index == math.floor(tonumber(cmd.to) or -1) then
      target = p
    end
  end
  if not target then
    return puppet.refuse_any("No such platform")
  end
  if target.scheduled_for_deletion ~= 0 then
    return puppet.refuse_any("That platform is being deleted")
  end
  local loc = target.space_location
  if not (loc and loc.name == platforms.planet_of(e.surface)) then
    return puppet.refuse_any("That platform isn't in orbit here")
  end
  if not (target.hub and target.hub.valid) then
    return puppet.refuse_any("That platform has no hub yet: send it its starter pack first")
  end
  local ok, launched = pcall(function()
    return e.launch_rocket({ type = defines.cargo_destination.station, station = target.hub }, c)
  end)
  if not ok then
    return puppet.refuse_any("Can't launch: " .. tostring(launched))
  end
  if not launched or not puppet.pod(c) then
    return puppet.refuse_any("The rocket isn't ready")
  end
  storage.f3d.trip = { up = true }
end

---------------------------------------------------------------------------------------------
-- Cargo landing pads, bays, asteroid collectors

-- gui.pad: {cb?: {read, req, empty}, sec}
local function pad_info(e)
  local info = { sec = M.sections_of(e) }
  local cb = try(function() return e.get_control_behavior() end)
  if cb then
    info.cb = {
      read = bit(try(function() return cb.read_contents end)),
      req = bit(try(function() return cb.set_requests end)),
      empty = bit(try(function() return cb.read_empty_slots end)),
    }
  end
  return info
end

-- {u, read?, req?, empty?: 0/1}: the pad's circuit settings.
function M.set_pad(e, cmd)
  local cb = e.get_or_create_control_behavior()
  if cmd.read == 0 or cmd.read == 1 then
    cb.read_contents = cmd.read == 1
  end
  if cmd.req == 0 or cmd.req == 1 then
    cb.set_requests = cmd.req == 1
  end
  if cmd.empty == 0 or cmd.empty == 1 then
    cb.read_empty_slots = cmd.empty == 1
  end
end

-- How many chunk filters a collector shows: in 2.1.23 filter_slot_count is how many are set (0
-- for a new collector) and set_filter takes any slot, so one per asteroid chunk kind.
local function collector_slots(e)
  local n = 0
  for name, chunk in pairs(prototypes.asteroid_chunk) do
    if not chunk.hidden and name:sub(-15) == "-asteroid-chunk" then
      n = n + 1
    end
  end
  return math.max(e.filter_slot_count, math.min(n, 8), 1)
end

-- gui.col: {n, f: [chunk name or "", ...]}
local function collector_info(e)
  local n = collector_slots(e)
  local f = {}
  for i = 1, n do
    f[i] = name_of(try(function() return e.get_filter(i) end)) or ""
  end
  return { n = n, f = f }
end

-- {u, f: [chunk name or "", ...]}
function M.set_collector(e, cmd)
  if type(cmd.f) ~= "table" then
    return
  end
  for i = 1, collector_slots(e) do
    local name = cmd.f[i]
    if type(name) == "string" and name ~= "" and prototypes.asteroid_chunk[name] then
      e.set_filter(i, name)
    else
      e.set_filter(i, nil)
    end
  end
end

-- Adds Space Age's fields to a `gui` message.
function M.fill(msg, e, kind)
  if kind == "hub" then
    msg.hub = try(hub_info, e)
    local q = qualities(e.force)
    if #q > 1 then
      msg.ql = q
    end
  elseif kind == "pad" then
    msg.pad = try(pad_info, e)
    local q = qualities(e.force)
    if #q > 1 then
      msg.ql = q
    end
  elseif kind == "collector" then
    msg.col = try(collector_info, e)
  elseif kind == "silo" and msg.rk then
    pcall(M.silo_info, e, msg.rk)
  end
  if kind == "crafter" or kind == "furnace" or kind == "lab" or kind == "other" or kind == "silo" then
    msg.eff = modules.effects_of(e)
  end
  if kind == "crafter" or kind == "furnace" then
    local ok, _, quality = pcall(function() return e.get_recipe() end)
    local qn = ok and name_of(quality)
    if qn and qn ~= "normal" then
      msg.rq = qn
    end
    if kind == "crafter" then
      local q = qualities(e.force)
      if #q > 1 then
        msg.ql = q
      end
    end
  end
end

---------------------------------------------------------------------------------------------
-- The solar system (smap) and new platforms

-- {t = "smap", loc = [[name, type, x, y (thousandths of a star map unit), unlocked, has surface,
--  magnitude (thousandths), draw orbit, label orientation (thousandths of a turn)]],
--  con = [[from, to, length (km), danger (0-1000)]]}
function M.smap_message(force)
  local msg = { t = "smap", loc = {}, con = {} }
  for name, loc in pairs(try(function() return prototypes.space_location end) or {}) do
    -- Hidden ones ("space-location-unknown") aren't on Factorio's star map.
    if try(function() return loc.hidden end) then
      goto continue
    end
    local pos = try(function() return loc.position end) or { x = 0, y = 0 }
    local unlocked = try(function() return force.is_space_location_unlocked(name) end)
    local planet = game.planets[name]
    local has_surface = planet and try(function() return planet.surface end) and 1 or 0
    -- How Factorio's star map draws it: its size, whether its orbit is drawn, where its label goes.
    local function thousandths(key, default)
      local v = try(function() return loc[key] end)
      return math.floor((type(v) == "number" and v or default) * 1000 + 0.5)
    end
    local orbit = try(function() return loc.draw_orbit end)
    msg.loc[#msg.loc + 1] = { name, loc.type or "planet", math.floor((pos.x or pos[1] or 0) * 1000 + 0.5),
      math.floor((pos.y or pos[2] or 0) * 1000 + 0.5), bit(unlocked), has_surface, thousandths("magnitude", 1),
      orbit == false and 0 or 1, thousandths("label_orientation", 0.25) }
    ::continue::
  end
  table.sort(msg.loc, function(a, b) return a[1] < b[1] end)
  local raw, most = {}, 0
  for _, c in pairs(try(function() return prototypes.space_connection end) or {}) do
    -- Danger: how many asteroids a platform meets along it, from the spawn definitions.
    local danger = 0
    for _, def in pairs(try(function() return c.asteroid_spawn_definitions end) or {}) do
      for _, point in pairs(def.spawn_points or {}) do
        danger = danger + (point.probability or 0) * math.max(0.1, point.speed or 0)
      end
    end
    most = math.max(most, danger)
    raw[#raw + 1] = { c.from.name, c.to.name, math.floor((c.length or 0) + 0.5), danger }
  end
  for _, r in ipairs(raw) do
    r[4] = most > 0 and math.floor(r[4] / most * 1000 + 0.5) or 0
    msg.con[#msg.con + 1] = r
  end
  table.sort(msg.con, function(a, b) return a[1] .. a[2] < b[1] .. b[2] end)
  return msg
end

-- {}: the client asks for the solar system when it opens the space map.
function M.smap_request()
  local c = puppet.get()
  transport.send_now(M.smap_message(c and c.force or game.forces.player))
end

-- {planet?, q?, u?, name?}: Factorio's "new platform": a platform over the planet, waiting for
-- a starter pack (a rocket silo then takes it up). When `u` names an open rocket silo that
-- carries a starter pack in its rocket inventory, uses that pack (and its quality) and launches
-- the rocket immediately if ready. Otherwise uses a pack from the character's main inventory
-- (which stays in the inventory until launched, as in the game). A silo with automatic requests from
-- space platforms needs none: the platform waits for its pack and the silo asks the network for it.
function M.new_platform(cmd)
  local c = puppet.get()
  if not c then
    return
  end
  local silo
  local sc = storage.f3d and storage.f3d.screen
  if cmd.u ~= nil and sc and sc.entity and sc.entity.valid and tonumber(cmd.u) == sc.unit and sc.entity.type == "rocket-silo" then
    silo = sc.entity
  end
  local pack, pack_q
  local in_silo = false
  if silo then
    pack, pack_q = silo_starter_pack(silo)
    in_silo = pack ~= nil
  end
  if not pack then
    local main = c.get_main_inventory()
    for name, item in pairs(prototypes.item) do
      if item.type == "space-platform-starter-pack" and main and main.get_item_count(name) > 0 then
        pack = pack or name
      end
    end
    -- (A bare name counts normal quality alone: one of a higher quality, and the platform is made for it.)
    for _, held in ipairs(not pack and main and main.get_contents() or {}) do
      if not pack and (prototypes.item[held.name] or {}).type == "space-platform-starter-pack" then
        pack, pack_q = held.name, held.quality
      end
    end
  end
  local requested = false
  if not pack and silo and try(function() return silo.use_transitional_requests end) == true then
    local packs = {}
    for name, item in pairs(prototypes.item) do
      if item.type == "space-platform-starter-pack" and not try(function() return item.hidden end) then
        packs[#packs + 1] = name
      end
    end
    table.sort(packs)
    pack = packs[1]
    requested = pack ~= nil
  end
  if not pack then
    return puppet.refuse_any("You need a space platform starter pack")
  end
  local planet = type(cmd.planet) == "string" and cmd.planet ~= "" and cmd.planet
    or (silo and platforms.planet_of(silo.surface))
    or platforms.planet_of(c.surface)
  if not (planet and game.planets[planet]) then
    return puppet.refuse_any("Platforms are made over a planet")
  end
  local spec = { planet = planet, starter_pack = pack }
  local q = quality_ok(cmd.q) and cmd.q or (quality_ok(pack_q) and pack_q or nil)
  if q then
    spec.starter_pack = { name = pack, quality = q }
  end
  if type(cmd.name) == "string" and cmd.name ~= "" then
    spec.name = cmd.name
  end
  local ok, p = pcall(function() return c.force.create_space_platform(spec) end)
  if not (ok and p) then
    return puppet.refuse_any("Can't make a platform there: " .. tostring(p))
  end
  local launched = false
  if silo and in_silo and try(function() return silo.rocket_silo_status end) == defines.rocket_silo_status.rocket_ready then
    local lok, lres = pcall(function()
      return silo.launch_rocket({ type = defines.cargo_destination.space_platform, space_platform = p })
    end)
    launched = lok and lres == true
  end
  if launched then
    puppet.message("New platform " .. p.name .. " over " .. planet .. ": launching starter pack")
  elseif requested then
    puppet.message("New platform " .. p.name .. " over " .. planet .. ": the silo requests its starter pack")
  else
    puppet.message("New platform " .. p.name .. " over " .. planet .. ": launch its starter pack from a rocket silo")
  end
  platforms.send()
end

---------------------------------------------------------------------------------------------
-- Asteroid chunks near the focus (on a platform)

-- [[name, x, y, vx, vy], ...]: positions fixed, movement in 1/256 tile per second.
local function chunks(surface, f)
  local out = {}
  local p = platforms.of_surface(surface)
  if not p then
    return out
  end
  local found = try(function()
    return p.find_asteroid_chunks_filtered({ area = { { f.x - f.r, f.y - f.r }, { f.x + f.r, f.y + f.r } }, limit = MAX_CHUNKS })
  end) or {}
  for _, ch in pairs(found) do
    local mv = ch.movement or { x = 0, y = 0 }
    out[#out + 1] = { ch.name, world.fixed(ch.position.x), world.fixed(ch.position.y),
      math.floor((mv.x or mv[1] or 0) * 60 * 256 + 0.5), math.floor((mv.y or mv[2] or 0) * 60 * 256 + 0.5) }
  end
  return out
end

-- An empty list goes once after the last chunks, to clear them. Whether one is owed is kept per
-- client (storage.f3d): each client's tick runs in turn, and a shared flag let one client's empty
-- list use up another's.
function M.tick()
  if game.tick % CHUNK_INTERVAL ~= 0 then
    return
  end
  local s = storage.f3d
  local list = chunks(world.surface(), s.focus)
  if #list > 0 or s.ach_sent then
    transport.send_now({ t = "ach", l = list })
  end
  s.ach_sent = #list > 0 or nil
end

---------------------------------------------------------------------------------------------
-- Surface conditions: what can't be built here

-- "Can't build here: ..." for an entity the surface's conditions forbid, or nil.
function M.cant_build(surface, proto)
  local f = conditions.failed(surface, proto)
  return f and conditions.why("Can't build here", f) or nil
end

-- For `planet`: [[entity proto id, property, min, max], ...] for the buildable entities this
-- surface's conditions forbid.
function M.blocked(surface)
  local out = {}
  pcall(function()
    for name, proto in pairs(prototypes.entity) do
      local items = try(function() return proto.items_to_place_this end)
      if items and #items > 0 then
        local f = conditions.failed(surface, proto)
        if f then
          out[#out + 1] = { registry.entity_id(name), f[1], math.max(f[2], -1e9), math.min(f[3], 1e9) }
        end
      end
    end
  end)
  table.sort(out, function(a, b) return a[1] < b[1] end)
  return out
end

---------------------------------------------------------------------------------------------

function M.add_handlers(handlers, screens)
  handlers.smap = M.smap_request
  handlers.plat_new = M.new_platform
  handlers.set_section = screens.space_command({ hub = true, pad = true, container = true, silo = true, vehicle = true, roboport = true }, M.set_section, "That has no requests")
  handlers.set_hub = screens.space_command({ hub = true }, M.set_hub, "That isn't a platform hub")
  handlers.set_silo = screens.space_command({ silo = true }, M.set_silo, "That isn't a rocket silo")
  handlers.silo_launch = screens.space_command({ silo = true }, M.launch, "That isn't a rocket silo")
  handlers.ride = screens.space_command({ silo = true }, M.ride, "That isn't a rocket silo")
  handlers.set_pad = screens.space_command({ pad = true }, M.set_pad, "That isn't a landing pad")
  handlers.set_collector = screens.space_command({ collector = true }, M.set_collector, "That isn't an asteroid collector")
end

return M
