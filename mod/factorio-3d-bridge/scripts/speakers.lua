-- Programmable speakers: what they play (`spks`) and the alerts they show (`al`'s `custom`, alerts.lua).
--
-- A speaker sounds while it is wired, has power and its circuit condition holds. Its note comes from its settings
-- or, with "Signal value is pitch", from the condition's signal (1 is the instrument's first note; a value with no
-- note is silent), its volume from its settings or a signal (0 to 100 per cent). The bridge says when that begins,
-- changes and ends; the client plays the note, over and over while it is on, as many at once as `most` allows.
-- What the game itself plays can't be read, nor its alerts without a player.
--
-- A song's notes are one tick long, so those that can be heard (by their playback mode: near the focus, on the
-- surface looked at, anywhere) and those that show an alert are all looked at every tick, up to EVERY of them, first
-- those whose circuit changed lately, then the nearest; any more SLOW_READS a tick in turn. That is cheap because the
-- game is asked per circuit network, not per speaker: whether its signals changed (LuaEntity.get_signals_changed), and
-- only then each signal some speaker there goes by, once. A speaker itself is read whole (its power, its networks) every
-- REFRESH ticks. A condition with a wildcard signal is the game's to judge (`fulfilled`): such a speaker is read whole as
-- its circuit changes, WILD_WHOLE a tick in turn; any other condition is always worked out here from the signals, never by
-- `fulfilled` as well, which may be the last tick's word. Settings are
-- read when it is built, set or pasted, and one speaker's every SETTINGS_TURN ticks in turn, each at most every
-- SETTINGS_AGAIN ticks (what a script or another
-- player's open window set raises no event).
-- When the game is slow (the client's or the governor's highest rate level; rate.lua `spk`) all that is looked at every tick
-- is looked at every second one: a note of a single tick may then be missed, nothing else.
--
-- Where they are: LuaForce.get_entity_count says how many the force has (no work with none); while the bridge knows
-- fewer, it looks through the map in rings of blocks, the surface looked at first and from the focus outwards, a few a
-- tick. (Not surface.get_chunks: an iterator can't be kept across a save, so a joining player would search other chunks
-- than the rest, and a list of all chunks is one long tick.) New ones come from the build events.
--
-- `spks` {l, on?, p?, ps?}: `l` [[unit, state, x, y, surface index, mode, most, reach x 100, volume x 100, file], ...] as
-- one is heard the first time (or is another now), [unit, state, volume x 100, file?] as it begins again or its volume or
-- note changed, [unit, state] as one falls silent. state: 1 on, 0 off, +2 what it plays now stops at once ("Stop playing
-- sounds", gone, or left behind on another surface). mode: 0 local, 1 surface, 2 universe. `on`: every unit that is on
-- after this message, any other is off: the first message, one after a resync, and every TELL ticks, so an "off" that was
-- lost can't sound for ever. A message stays under PART_BYTES: rows go in several, a long `on` as parts `p` of `ps`.
--
-- Everything is in storage.f3d.spks and changes only from events and on_tick, by what storage and the game say: module
-- values (names, notes, M.counts) never decide whether or when it is written, so a peer that has just joined writes the
-- same. Only for a client whose hello says `spks`. `speakers` (/f3d-perf) off: nothing is read or sent, as before.

local transport = require("scripts.transport")
local tracker = require("scripts.tracker")
local world = require("scripts.world")
local budget = require("scripts.budget")
local rate = require("scripts.rate")
local mp = require("scripts.mp")
local perf = require("scripts.perf")
local notes = require("scripts.speaker_notes")
local display_panel = require("scripts.display_panel")

perf.OPTIONS.speakers = true
perf.ORDER[#perf.ORDER + 1] = "speakers"

local M = {}

local TYPE = "programmable-speaker"
local EVERY = 400            -- speakers looked at every tick, at most
local SLOW_READS = 8         -- others read a tick, in turn
local HELD = 100             -- of the others, those that are on looked at a tick (their end is not missed for long)
local WHOLE = 40             -- whole reads a tick for power and wires, at most
local WILD_WHOLE = 100       -- whole reads a tick with those for wildcard conditions
local SETTINGS_A_TICK = 8    -- new or changed ones whose settings are read a tick
local SETTINGS_TURN = 4      -- ticks between reading one speaker's settings again, in turn
local SETTINGS_AGAIN = 60    -- and at least so many until the same one's turn comes round (a map with only a few)
local REFRESH = 15           -- ticks between whole reads of a quiet one
local CHOOSE = 30            -- ticks between choosing which are looked at every tick
local CHOOSE_A_TICK = 500    -- speakers gone through a tick while choosing
local LATELY = 600           -- ticks for which one whose circuit changed comes before the quiet ones
local COUNT = 60             -- ticks between counting the force's speakers
local SEARCH_AGAIN = 3600    -- ticks until a count the search did not reach is searched for again
local BLOCK = 128            -- tiles: a block of the search (4 x 4 chunks)
local BLOCKS_A_TICK = 4      -- of them a tick, one with a small work budget (LOW_BUDGET units a tick)
local LOW_BUDGET = 160
local RINGS_FIRST = 8        -- rings of blocks (1,100 tiles) looked through on each surface first
local RINGS = 64             -- and then on (8,300 tiles)
local RINGS_PLATFORM = 4     -- on a space platform
local TELL, TELL_AT = 300, 53 -- ticks between saying which are on, and on which (each client's slot before it)
local PART_BYTES = 40000     -- a message's rows, or a part's unit numbers, by a high estimate (a datagram holds 65,507)
local MARGIN = 32            -- tiles past its audible distance a local one is looked at (the focus moves)
local AUDIBLE = 40           -- Factorio's audible distance (tiles), times the prototype's modifier
local ALERT_TICKS = 600      -- Factorio's custom alert stays 10 s after its last sound (its wiki)
local MODES = { ["local"] = 0, surface = 1, global = 2 }
local WILD = { ["signal-everything"] = true, ["signal-anything"] = true, ["signal-each"] = true }
local BUCKETS, BUCKET = 64, 16   -- distance classes of the choice, and how wide one is (tiles)

-- Module-local counters for tests (never in storage).
M.counts = { asked = 0, whole = 0, settings = 0, blocks = 0, chosen = 0, most_chosen = 0 }

local names        -- the speakers' prototypes, sorted
local function speaker_names()
  if not names then
    names = {}
    for name, proto in pairs(prototypes.entity) do
      if proto.type == TYPE then
        names[#names + 1] = name
      end
    end
    table.sort(names)
  end
  return names
end

local off_status   -- statuses in which a speaker is silent
local function silent_status(status)
  if not off_status then
    off_status = {}
    for _, name in ipairs({ "no_power", "not_plugged_in_electric_network", "disabled_by_script", "frozen" }) do
      local ok, v = pcall(function() return defines.entity_status[name] end)
      if ok and v ~= nil then
        off_status[v] = true
      end
    end
  end
  return status ~= nil and off_status[status] == true
end

-- A SignalID as the bridge keeps it: {id = the SignalID, key}, nil for none.
local function signal(sig)
  if type(sig) ~= "table" or type(sig.name) ~= "string" or sig.name == "" then
    return nil
  end
  local quality = type(sig.quality) == "string" and sig.quality or "normal"
  return { id = sig, key = (sig.type or "item") .. "|" .. sig.name .. "|" .. quality }
end

---------------------------------------------------------------------------------------------
-- Its settings

local function get_selection(b) return b.input_networks end
local function get_polyphony(e) return e.prototype.max_polyphony end

-- Its circuit condition: {first, second, constant, op, plain}, plain when the bridge can work it out itself.
local function condition_of(c)
  if type(c) ~= "table" then
    return nil
  end
  local first, second = signal(c.first_signal), signal(c.second_signal)
  return { first = first, second = second, constant = c.constant or 0, op = c.comparator or "<",
    plain = first ~= nil and not WILD[first.id.name] and not (second and WILD[second.id.name]) }
end

local function settings_of(e)
  local p, a, b = e.parameters, e.alert_parameters, e.get_control_behavior()
  local cp = b and b.circuit_parameters or {}
  local ok, most = pcall(get_polyphony, e)
  local list = notes.of(e.name)
  local ids = defines.wire_connector_id
  local wires = { ids.circuit_red, ids.circuit_green }
  local oks, selection = pcall(get_selection, b)
  if b and oks and type(selection) == "table" then
    wires = {}
    if selection.red ~= false then
      wires[1] = ids.circuit_red
    end
    if selection.green ~= false then
      wires[#wires + 1] = ids.circuit_green
    end
  end
  local icon = signal(a.icon_signal_id)
  local quality = icon and icon.id.quality
  return {
    mode = MODES[p.playback_mode] or 0,
    vol = math.floor(math.max(0, math.min(1, p.playback_volume or 1)) * 100 + 0.5),
    vsig = p.volume_controlled_by_signal and signal(p.volume_signal_id) or nil, vctl = p.volume_controlled_by_signal == true,
    most = p.allow_polyphony and math.max(1, ok and tonumber(most) or 1) or 1,
    inst = (cp.instrument_id or 0) + 1, note = (cp.note_id or 0) + 1, pitch = cp.signal_value_is_pitch == true,
    stop = cp.stop_playing_sounds == true, cond = b and condition_of(b.circuit_condition) or nil,
    show = a.show_alert == true, map = a.show_on_map == true and 1 or 0,
    icon = icon and { icon.id.type or "item", icon.id.name,
      type(quality) == "string" and quality ~= "normal" and quality or nil } or nil,
    msg = display_panel.cut(type(a.alert_message) == "string" and a.alert_message or "", display_panel.MAX_TEXT),
    wires = wires, reach = list and list.r or 200,
  }
end

---------------------------------------------------------------------------------------------
-- What it does now. `seen`: what was asked of the game this tick, by circuit networks (rec.net).

local function get_value(e, sig, wires)
  if wires[2] then
    return e.get_signal(sig, wires[1], wires[2])
  end
  return e.get_signal(sig, wires[1])
end

local function value_of(rec, sig, seen)
  local wires = rec.c.wires
  if not sig or #wires == 0 or not rec.net then
    return 0
  end
  local by = seen.values[rec.net]
  if not by then
    by = {}
    seen.values[rec.net] = by
  end
  local v = by[sig.key]
  if v == nil then
    local ok, got = pcall(get_value, rec.e, sig.id, wires)
    v = ok and got or 0
    by[sig.key] = v
  end
  return v
end

local COMPARE = {
  ["<"] = function(a, b) return a < b end, [">"] = function(a, b) return a > b end, ["="] = function(a, b) return a == b end,
  ["≤"] = function(a, b) return a <= b end, ["≥"] = function(a, b) return a >= b end, ["≠"] = function(a, b) return a ~= b end,
}

local function holds(rec, cond, seen)
  if not (cond and cond.first) then
    return false
  end
  local right = cond.second and value_of(rec, cond.second, seen) or cond.constant
  return (COMPARE[cond.op] or COMPARE["<"])(value_of(rec, cond.first, seen), right)
end

-- rec.on, rec.val (the condition's signal), rec.n (the note), rec.v (volume, 0-100) from what is known.
local function set_state(rec, on, seen)
  local c = rec.c
  rec.on = on
  rec.val = on and value_of(rec, c.cond.first, seen) or nil
  rec.n = c.pitch and (rec.val or 0) or c.note
  rec.v = c.vctl and math.max(0, math.min(100, value_of(rec, c.vsig, seen))) or c.vol
end

-- Reads it whole: its networks, its power, the game's own word for its condition.
local function look(rec, seen, t)
  M.counts.whole = M.counts.whole + 1
  local e, c = rec.e, rec.c
  local net, linked
  for _, id in ipairs(c.wires) do
    local n = e.get_circuit_network(id)
    if n then
      net = (net or e.surface.index .. ":") .. id .. "=" .. n.network_id .. ","
      linked = linked or {}
      linked[#linked + 1] = id
    end
  end
  rec.net, rec.looked = net, t
  rec.linked = linked -- (the wires with a network: no other is asked whether its signals changed)
  local b = e.get_control_behavior()
  local raw = b and b.circuit_condition
  c.cond = condition_of(raw)
  rec.able = net ~= nil and c.cond ~= nil and c.cond.first ~= nil and not silent_status(e.status)
  local on = rec.able
  if on and c.cond.plain then
    on = holds(rec, c.cond, seen)
  elseif on then
    on = raw.fulfilled == true
  end
  set_state(rec, on, seen)
end

-- `seen`, made once: a tick's answers are dropped with the next one's (module-local, never read across ticks).
local tick_seen = { changed = {}, values = {} }
local function fresh_seen()
  local seen = tick_seen
  if next(seen.changed) ~= nil then
    seen.changed = {}
  end
  if next(seen.values) ~= nil then
    seen.values = {}
  end
  seen.whole, seen.asked, seen.read = 0, 0, 0
  return seen
end

local function get_changed(e, id, since) return e.get_signals_changed(id, since) end

-- Whether its networks' signals may have changed since tick `since` (a game without the question: always).
local function changed(rec, since, seen, fresh)
  if not rec.net then
    return false
  end
  if fresh and seen.changed[rec.net] ~= nil then
    return seen.changed[rec.net]
  end
  M.counts.asked = M.counts.asked + 1
  seen.asked = seen.asked + 1
  local yes = false
  for _, id in ipairs(rec.linked or rec.c.wires) do
    local ok, v = pcall(get_changed, rec.e, id, since)
    if not ok or v then
      yes = true
      break
    end
  end
  if fresh then
    seen.changed[rec.net] = yes
  end
  return yes
end

---------------------------------------------------------------------------------------------
-- The list

local function place(rec)
  local at = rec.e.position
  rec.x, rec.y, rec.si, rec.name = world.fixed(at.x), world.fixed(at.y), rec.e.surface.index, rec.e.name
end

local function add(p, e)
  local unit = e.unit_number
  if not unit or p.by[unit] then
    return
  end
  local rec = { e = e }
  place(rec)
  p.by[unit] = rec
  p.n = p.n + 1
  p.order[#p.order + 1] = unit
  p.fresh[#p.fresh + 1] = unit
end

local function off(p, unit, rec, cut)
  if rec.sent then
    rec.sent = nil
    p.on[unit] = nil
    p.rows[#p.rows + 1] = { unit, cut and 2 or 0 }
  end
end

-- (Its place in p.order goes as the next choice is made.)
local function drop(p, unit, rec)
  off(p, unit, rec, true)
  p.by[unit] = nil
  p.n = p.n - 1
  p.sought = nil
end

-- A fault in one speaker (a mod's) leaves that one out until it is set or built again, not the others.
local function failed(p, unit, rec, err)
  off(p, unit, rec, true)
  rec.c, rec.bad = nil, true
  log("[factorio-3d-bridge] speaker " .. unit .. ": " .. tostring(err))
end

-- Built, removed, turned, moved or set again (tracker.lua, for each client in turn).
local function touched(e)
  local p = storage.f3d and storage.f3d.spks
  if not (p and e and e.valid and e.type == TYPE and e.force.name == p.force) then
    return
  end
  local rec = p.by[e.unit_number]
  if rec then
    rec.bad = nil
    p.fresh[#p.fresh + 1] = e.unit_number
  else
    add(p, e)
  end
end
tracker.listeners[#tracker.listeners + 1] = touched
tracker.configure_listeners[#tracker.configure_listeners + 1] = touched

local function count_of(force)
  local n = 0
  for _, name in ipairs(speaker_names()) do
    n = n + force.get_entity_count(name)
  end
  return n
end

-- The search's plan: [{surface index, middle block x, y, first ring, last ring}, ...].
local function plan(s, here)
  local jobs, later = {}, {}
  local function put(surface, x, y)
    local platform = surface.platform ~= nil
    local last = platform and RINGS_PLATFORM or RINGS_FIRST
    local job = { surface.index, math.floor(x / BLOCK), math.floor(y / BLOCK), 0, last }
    jobs[#jobs + 1] = job
    if not platform then
      later[#later + 1] = { job[1], job[2], job[3], last + 1, RINGS }
    end
  end
  if here then
    put(here, s.focus.x, s.focus.y)
  end
  for _, surface in pairs(game.surfaces) do
    if not (here and surface.index == here.index) then
      put(surface, 0, 0)
    end
  end
  for _, job in ipairs(later) do
    jobs[#jobs + 1] = job
  end
  return jobs
end

-- Block `j` (from 0) of ring `r` round a middle block: a ring is the edge of a square 2r + 1 blocks wide.
local function ring_block(r, j)
  if r == 0 then
    return 0, 0
  end
  local side = 2 * r
  local k, m = math.floor(j / side), j % side
  if k == 0 then
    return m - r, -r
  elseif k == 1 then
    return r, m - r
  elseif k == 2 then
    return r - m, r
  end
  return -r, r - m
end

-- Looks for those the bridge doesn't know, a few blocks a tick.
local function search(p, force)
  local scan = p.scan
  -- (By the budget's size, which is in storage, not by what other jobs left of it this tick.)
  for _ = 1, budget.limit() > LOW_BUDGET and BLOCKS_A_TICK or 1 do
    local job = scan.jobs[scan.i]
    if p.n >= scan.want or not job then
      p.scan = nil
      return
    end
    budget.spend(4, "speakers")
    M.counts.blocks = M.counts.blocks + 1
    local surface = game.get_surface(job[1])
    if not (surface and surface.valid) then
      scan.i, scan.j = scan.i + 1, 0
    else
      local dx, dy = ring_block(job[4], scan.j)
      local x, y = (job[2] + dx) * BLOCK, (job[3] + dy) * BLOCK
      for _, e in pairs(surface.find_entities_filtered({ type = TYPE, force = force, area = { { x, y }, { x + BLOCK, y + BLOCK } } })) do
        add(p, e)
      end
      scan.j = scan.j + 1
      if scan.j >= math.max(1, 8 * job[4]) then
        job[4], scan.j = job[4] + 1, 0
        if job[4] > job[5] then
          scan.i = scan.i + 1
        end
      end
    end
  end
end

-- Which are looked at every tick, which in turn: CHOOSE_A_TICK speakers gone through a tick, into classes by how
-- lately their circuit changed and how far they are; no sort, so thousands cost no more than a few hundred a tick. How many it
-- went through.
local function choose(p, s, si, t)
  local job = p.pick
  if not job then
    job = { i = 1, list = p.order, order = {}, class = {} }
    p.pick, p.order = job, {}
  end
  local fx, fy = world.fixed(s.focus.x), world.fixed(s.focus.y)
  local n = 0
  while job.i <= #job.list and n < CHOOSE_A_TICK do
    local unit = job.list[job.i]
    local rec = p.by[unit]
    job.i, n = job.i + 1, n + 1
    if rec then
      job.order[#job.order + 1] = unit
      local c = rec.c
      if c then
        local d, heard = 0, c.mode == 2
        if rec.si == si then
          d = math.sqrt(((rec.x - fx) / 256) ^ 2 + ((rec.y - fy) / 256) ^ 2)
          heard = c.mode > 0 or d <= c.reach / 100 * AUDIBLE + MARGIN
        end
        rec.heard = heard
        if not heard then
          off(p, unit, rec, false)
        end
        if heard or c.show then
          local k = math.min(BUCKETS - 1, math.floor(d / BUCKET)) + 1
          if not (rec.moved and t - rec.moved <= LATELY) then
            k = k + BUCKETS
          end
          if not heard then
            k = k + 2 * BUCKETS
          end
          local class = job.class[k]
          if not class then
            class = {}
            job.class[k] = class
          end
          class[#class + 1] = unit
        end
      end
    end
  end
  M.counts.chosen, M.counts.most_chosen = M.counts.chosen + n, math.max(M.counts.most_chosen, n)
  if job.i <= #job.list then
    return n
  end
  -- (Those built meanwhile are in p.order already.)
  for _, unit in ipairs(p.order) do
    job.order[#job.order + 1] = unit
  end
  p.order, p.pick = job.order, nil
  p.every, p.slow, p.held, p.held_at = {}, {}, {}, 0
  for k = 1, 4 * BUCKETS do
    local class = job.class[k]
    for i = 1, class and #class or 0 do
      local unit = class[i]
      local rec = p.by[unit]
      if #p.every < EVERY then
        p.every[#p.every + 1] = unit
        if rec then
          rec.slow = nil
        end
      elseif rec then
        p.slow[#p.slow + 1] = unit
        rec.slow = true
        if rec.sent then
          p.held[#p.held + 1] = unit
        end
      end
    end
  end
  return n
end

-- Says that it is on: in short when the client knows the rest of it (rec.told), which it does until the speaker moves or
-- is another, or, heard on one surface only, until the view leaves that (p.epoch).
local function say_on(p, unit, rec, state, vol, file)
  local c, told = rec.c, rec.told
  if told and told.mode == c.mode and told.most == c.most and told.reach == c.reach and (c.mode == 2 or told.epoch == p.epoch) then
    p.rows[#p.rows + 1] = { unit, state, vol, told.file ~= file and file or nil }
    told.vol, told.file = vol, file
  else
    rec.told = { mode = c.mode, most = c.most, reach = c.reach, epoch = p.epoch, vol = vol, file = file }
    p.rows[#p.rows + 1] = { unit, state, rec.x, rec.y, rec.si, c.mode, c.most, c.reach, vol, file }
  end
end

-- One speaker, now: its alert, and a row when what it plays began, changed or ended.
local function read(p, s, unit, t, seen)
  seen.read = seen.read + 1
  local rec = p.by[unit]
  if not (rec and rec.c) then
    return
  end
  if not rec.e.valid then
    drop(p, unit, rec)
    return
  end
  local c, was = rec.c, rec.on and rec.val
  local looked = false
  local moved = rec.t ~= nil and changed(rec, rec.t - 1, seen, rec.t == p.read_at)
  if moved then
    rec.moved = t
  end
  local wild = moved and not (c.cond and c.cond.plain)
  if wild and seen.whole >= WILD_WHOLE then
    return  -- (rec.t stays: asked again next time, since then)
  end
  if rec.t == nil or wild or t - rec.looked >= REFRESH and seen.whole < WHOLE then
    seen.whole = seen.whole + 1
    local ok, err = pcall(look, rec, seen, t)
    if not ok then
      failed(p, unit, rec, err)
      return
    end
    looked = true
  elseif moved then
    set_state(rec, rec.able and holds(rec, c.cond, seen), seen)
    looked = true
  end
  rec.t = t
  if not (looked or rec.on) then
    return
  end
  local list = notes.of(rec.e.name)
  local sound = rec.on and list and list.n[c.inst] and list.n[c.inst][rec.n]
  -- "Show an alert ... when a sound is played" (its window's words): not with a pitch that has no note.
  if rec.on and c.show and (sound or not list) then
    if not rec.al or t - rec.al > ALERT_TICKS then
      s.al_dirty = true
    end
    rec.al = t
  end
  if not rec.heard or not looked and (rec.sent ~= nil or not rec.on) then
    return
  end
  if type(sound) ~= "table" then
    off(p, unit, rec, c.stop)
    return
  end
  local vol = math.floor(rec.v * sound[2] / 100 + 0.5)
  local told = rec.told
  local cut = c.stop and rec.sent ~= nil and was ~= rec.val
  if rec.sent and not cut and told.vol == vol and told.file == sound[1] and told.mode == c.mode and told.most == c.most then
    return
  end
  if not rec.sent then
    rec.sent = true
    p.on[unit] = true
    if rec.slow then
      p.held[#p.held + 1] = unit
    end
  end
  say_on(p, unit, rec, cut and 3 or 1, vol, sound[1])
end

-- Reads its settings again. True when which speakers are looked at may change with them.
local function read_settings(p, unit)
  local rec = p.by[unit]
  if not rec or rec.bad then
    return false
  end
  if not rec.e.valid then
    drop(p, unit, rec)
    return false
  end
  M.counts.settings = M.counts.settings + 1
  local old = rec.c
  local ok, c = pcall(settings_of, rec.e)
  if not ok then
    failed(p, unit, rec, c)
    return false
  end
  local x, y, si = rec.x, rec.y, rec.si
  place(rec)
  rec.c, rec.t = c, nil
  if x ~= rec.x or y ~= rec.y or si ~= rec.si then
    off(p, unit, rec, true)  -- moved: it begins again where it is now
    rec.told, old = nil, nil
  end
  return not old or old.mode ~= c.mode or old.show ~= c.show
end

-- What this tick has to say, in messages that fit a datagram.
local function send(p)
  local list, bytes = {}, 0
  for _, row in ipairs(p.rows) do
    local file = row[10] or row[4]
    local size = 90 + (type(file) == "string" and 2 * #file or 0)
    if bytes + size > PART_BYTES then
      transport.send_reliable_priority({ t = "spks", l = list })
      list, bytes = {}, 0
    end
    list[#list + 1], bytes = row, bytes + size
  end
  if p.tell then
    local parts = { {} }
    for unit in pairs(p.on) do
      local part = parts[#parts]
      if #part * 12 >= PART_BYTES then
        part = {}
        parts[#parts + 1] = part
      end
      part[#part + 1] = unit
    end
    p.told = #parts[1] > 0 or nil
    if #parts > 1 or bytes + #parts[1] * 12 > PART_BYTES then
      if #list > 0 then
        transport.send_reliable_priority({ t = "spks", l = list })
      end
      for i, part in ipairs(parts) do
        transport.send_reliable_priority({ t = "spks", l = {}, on = part, p = i, ps = #parts })
      end
    else
      transport.send_reliable_priority({ t = "spks", l = list, on = parts[1] })
    end
  elseif #list > 0 then
    transport.send_reliable_priority({ t = "spks", l = list })
  end
  p.rows, p.tell = {}, nil
end

-- What is looked at every tick (rate.lua `spk`), a part of the others that are on, and a few of the rest in turn.
local function look_at_them(p, s, t, seen)
  -- (From another place each time, so what is read only so many a tick comes to all in turn.)
  local every = p.every
  p.from = #every > 0 and (p.from + WILD_WHOLE) % #every or 0
  for i = 1, #every do
    read(p, s, every[(p.from + i - 1) % #every + 1], t, seen)
  end
  for _ = 1, math.min(HELD, #p.held) do
    p.held_at = p.held_at % #p.held + 1
    local unit = p.held[p.held_at]
    read(p, s, unit, t, seen)
    local rec = p.by[unit]
    if not (rec and rec.sent) then
      p.held[p.held_at] = p.held[#p.held]
      p.held[#p.held] = nil
      if #p.held == 0 then
        p.held_at = 0
        break
      end
      p.held_at = p.held_at - 1
    end
  end
  for _ = 1, math.min(SLOW_READS, #p.slow) do
    p.at = p.at % #p.slow + 1
    read(p, s, p.slow[p.at], t, seen)
  end
  p.read_at = t
end

-- Each tick, for the client served (alerts.lua), `force` its force.
function M.tick(force)
  local s = storage.f3d
  local p = s.spks
  if not (s.client.spks and perf.on("speakers")) or #speaker_names() == 0 then
    if p then
      s.spks = nil
      transport.send_reliable_priority({ t = "spks", l = {}, on = {} })
    end
    return
  end
  local t = game.tick
  if not p or p.force ~= force.name then
    p = { force = force.name, by = {}, n = 0, fresh = {}, fresh_at = 0, every = {}, slow = {}, held = {}, held_at = 0, from = 0,
      order = {}, on = {}, rows = {}, at = 0, turn = 0, epoch = 0, tell = true, chosen = t }
    s.spks = p
  end
  -- (The surface the client was told of, so no row for a new one comes before its `surface`.)
  local surface = s.surface_index and game.get_surface(s.surface_index) or world.surface()
  if not p.counted or t - p.counted >= COUNT then
    p.counted = t
    local want = count_of(force)
    if want > p.n and not p.scan and (want ~= p.sought or t - p.sought_at >= SEARCH_AGAIN) then
      p.sought, p.sought_at = want, t
      p.scan = { jobs = plan(s, surface), i = 1, j = 0, want = want }
    end
  end
  if p.scan then
    search(p, force)
  end
  if p.n > 0 then
    local chosen, set = 0, math.min(#p.fresh - p.fresh_at, SETTINGS_A_TICK)
    for _ = 1, set do
      p.fresh_at = p.fresh_at + 1
      p.again = read_settings(p, p.fresh[p.fresh_at]) or p.again
    end
    if p.fresh_at > 0 and p.fresh_at >= #p.fresh then
      p.fresh, p.fresh_at = {}, 0
    end
    local si = surface and surface.index or 0
    if si ~= p.si then
      -- What was heard on the surface left behind stops with it.
      p.si, p.again, p.epoch = si, true, p.epoch + 1
      for unit in pairs(p.on) do
        local rec = p.by[unit]
        if rec and rec.c and rec.c.mode < 2 and rec.si ~= si then
          rec.heard = false
          off(p, unit, rec, true)
        end
      end
    end
    -- (While many are read for the first time, chosen again only with the last of them, or every CHOOSE ticks.)
    if p.pick or p.again and #p.fresh == 0 or t - p.chosen >= CHOOSE then  -- (p.fresh is empty once all are read)
      if not p.pick then
        p.again, p.chosen = nil, t
      end
      chosen = choose(p, s, si, t)
    end
    local seen = fresh_seen()
    if rate.due("spk", 1) then
      look_at_them(p, s, t, seen)
    end
    if #p.order > 0 and t % math.max(SETTINGS_TURN, math.ceil(SETTINGS_AGAIN / #p.order)) == 0 then
      p.turn = p.turn % #p.order + 1
      local rec = p.by[p.order[p.turn]]
      if rec and rec.c then
        p.fresh[#p.fresh + 1] = p.order[p.turn]
      end
    end
    -- (A unit is 20 us: 30 glances at what is known, 20 questions for a change, 3 whole reads, one speaker's settings.)
    budget.spend(math.ceil(seen.read / 30 + seen.asked / 20 + seen.whole / 3 + set + chosen / 60), "speakers")
  end
  if (t + mp.slot()) % TELL == TELL_AT and (next(p.on) or p.told) then
    p.tell = true
  end
  if #p.rows > 0 or p.tell then
    send(p)
  end
end

-- The client lost messages for good (session.lua's resync): every speaker that is on is said again whole with the next
-- tick, those read only in turn too, and what the client was told of the others counts no more.
function M.again()
  local p = storage.f3d and storage.f3d.spks
  if not p then
    return
  end
  p.tell = true
  for unit, rec in pairs(p.by) do
    local told = rec.told
    rec.told = nil
    if rec.sent and told and rec.c then
      say_on(p, unit, rec, 1, told.vol, told.file)
    end
  end
end

-- The speakers' alerts now, for `al`'s `custom` and the overview: the units to ask alert_entry for (looked at only, not
-- to be kept), and one's entry, [x, y, surface index, name, unit, message, icon or "", on the map 0/1], or nil. From what
-- was read already: no call to the game, nothing written.
function M.units()
  local p = storage.f3d and storage.f3d.spks
  if not p then
    return {}
  end
  return p.pick and p.pick.list or p.order
end

function M.alert_entry(unit)
  local p = storage.f3d and storage.f3d.spks
  local rec = p and p.by[unit]
  local c = rec and rec.c
  if not (c and c.show and rec.al and game.tick - rec.al <= ALERT_TICKS) then
    return nil
  end
  return { rec.x, rec.y, rec.si, rec.name, unit, c.msg, c.icon or "", c.map }
end

-- A fault: the client hears nothing more of what was on.
function M.stop()
  if storage.f3d.spks then
    storage.f3d.spks = nil
    transport.send_reliable_priority({ t = "spks", l = {}, on = {} })
  end
end

-- A new client, or none any more.
function M.reset()
  if storage.f3d then
    storage.f3d.spks = nil
  end
end

return M
