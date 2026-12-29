-- The character's steps from Factorio's own prototypes (step 5 task 3a): each tile's walking_sound, the
-- rails' and resources' (what is walked over), each decorative's (grass and bushes rustling underfoot),
-- the two utility sounds (belts and other metal: metal_walking_sound; heat pipes), and armours'
-- steps_sound and moving_sound. With them every entity's event sounds (EVENTS below: doors, robots, enemies,
-- trains, working sounds the client can't read from the install's text) in the same list. The runtime API has no
-- reader for any of them, so the data stage (data-final-fixes.lua) lists them in a `mod-data` prototype,
-- "zenith-step-sounds", kept apart from zenith-mining-sounds so a fault in one list doesn't cost the
-- other. The handshake sends them as `steps` (session.lua, after `eprops`), in parts.
--
-- A sound is listed once, {key, volume x 100, variations}: the key is its files' prefix as
-- mining_sounds.prefix() makes it ("base/sound/walking/grass") when they are prefix-1..n (or one file,
-- prefix.ogg), else the list of its files ("my-mod/sound/steps/a.ogg", ...), as a mod may name them
-- anyhow. Names then point at it by its place in the list (from 1), 0 for a prototype that has no sound
-- (a tile walked on in silence: deep water, lava). A sound that is there but can't be read leaves its
-- prototype out, so the client plays its own table there rather than nothing. Only prototype data: the
-- same on every peer.

local mining_sounds = require("scripts.mining_sounds")

local M = {}

M.NAME = "zenith-step-sounds"
-- Entries a `steps` part holds at most, counted by the bytes they take (about): the outbox sends
-- f3d-bytes-per-tick (at least 4096) a tick.
M.PART_BYTES = 3000

-- Every file a Sound plays, in order: {filename}, {variations = {...}}, or a list of variations as
-- sound_variations() makes them. Odd shapes give what can be read of them.
local function files_of(sound, out, depth)
  if type(sound) ~= "table" or depth > 4 then
    return out
  end
  if type(sound.filename) == "string" then
    out[#out + 1] = sound.filename
    return out
  end
  if type(sound.variations) == "table" then
    files_of(sound.variations, out, depth + 1)
  end
  for _, v in ipairs(sound) do
    files_of(v, out, depth + 1)
  end
  return out
end

-- The volume of the first variation that gives one (min and max: their middle), else the sound's own, else 1.
local function volume_of(sound, depth)
  if type(sound) ~= "table" or depth > 4 then
    return nil
  end
  if type(sound.volume) == "number" then
    return sound.volume
  end
  if type(sound.min_volume) == "number" and type(sound.max_volume) == "number" then
    return (sound.min_volume + sound.max_volume) / 2
  end
  if type(sound.variations) == "table" then
    local v = volume_of(sound.variations, depth + 1)
    if v then
      return v
    end
  end
  return volume_of(sound[1], depth + 1)
end

-- "__base__/sound/x-1.ogg" -> "base/sound/x-1.ogg", as the client looks files up; nil for anything else.
local function path_of(file)
  local mod, path = string.match(file, "^__([%w_%-]+)__/(.+)$")
  return mod and (mod .. "/" .. path) or nil
end

-- {key, volume x 100, count} for a Sound, or nil when it plays no file.
function M.entry(sound)
  local files = files_of(sound, {}, 0)
  local paths = {}
  for _, f in ipairs(files) do
    local p = path_of(f)
    if p then
      paths[#paths + 1] = p
    end
  end
  if #paths == 0 then
    return nil
  end
  local volume = math.floor((volume_of(sound, 0) or 1) * 100 + 0.5)
  local prefix = mining_sounds.prefix(files[1])
  local numbered = prefix ~= nil and #paths == #files
  for i, p in ipairs(numbered and paths or {}) do
    if p ~= prefix .. "-" .. i .. ".ogg" and not (#paths == 1 and p == prefix .. ".ogg") then
      numbered = false
      break
    end
  end
  return M.rules({ numbered and prefix or paths, volume, #paths }, sound)
end

-- How far it carries (audible_distance_modifier x 100) and how many may play at once (aggregation's
-- max_count, and 1 when it drops the rest), after the count; left out when a sound has neither.
function M.rules(e, sound)
  local agg = type(sound.aggregation) == "table" and sound.aggregation or {}
  local reach = type(sound.audible_distance_modifier) == "number" and math.floor(sound.audible_distance_modifier * 100 + 0.5) or 100
  local most = type(agg.max_count) == "number" and math.floor(agg.max_count) or 0
  if reach ~= 100 or most > 0 then
    e[4], e[5], e[6] = reach, most, agg.remove and 1 or 0
  end
  return e
end

local function key_of(e)
  local k = type(e[1]) == "table" and table.concat(e[1], "|") or e[1]
  return k .. "@" .. e[2] .. (e[4] and "@" .. e[4] .. "@" .. e[5] .. "@" .. e[6] or "")
end

-- The sound of the first play-sound effect in a trigger effect, a list of them or a trigger, or nil.
local function sound_in(t, depth)
  if type(t) ~= "table" or depth > 8 then
    return nil
  end
  if t.type == "play-sound" and t.sound then
    return t.sound
  end
  for _, k in ipairs({ "action", "action_delivery", "target_effects", "source_effects" }) do
    local s = sound_in(t[k], depth + 1)
    if s then
      return s
    end
  end
  for _, v in ipairs(t) do
    local s = sound_in(v, depth + 1)
    if s then
      return s
    end
  end
  return nil
end

-- What an InterruptibleSound plays while it goes on, and as it stops.
local function going(s)
  return type(s) == "table" and (s.sound or s) or nil
end

local function stopped(s)
  return type(s) == "table" and s.stopped_sound or nil
end

-- A WorkingSound's own sound: its `sound`, its first main sound's, or itself when it is a plain Sound.
local function working(ws)
  if type(ws) ~= "table" then
    return nil
  end
  local main = ws.main_sounds
  if type(main) == "table" then
    main = main.sound and main or main[1]
    return type(main) == "table" and main.sound or nil
  end
  if ws.sound then
    return ws.sound
  end
  return (ws.filename or ws.variations or type(ws[1]) == "table") and ws or nil
end

-- A cargo bay's, landing pad's or platform hub's hatch sound: the first hatch (or giga hatch) with one.
local function hatch(p, key)
  local station = type(p.cargo_station_parameters) == "table" and p.cargo_station_parameters or {}
  for _, list in ipairs({ p.hatch_definitions or {}, station.hatch_definitions or {}, station.giga_hatch_definitions or {} }) do
    for _, h in ipairs(list) do
      if type(h) == "table" and h[key] then
        return h[key]
      end
    end
  end
  return nil
end

-- Every event sound of an entity, by the code the client asks for it with (`xl`): each a function of the
-- prototype and data.raw giving a Sound or nil. docs/PROTOCOL.md `steps` lists the codes.
local EVENTS = {
  ws = function(p) return working(p.working_sound) end,
  wi = function(p) return type(p.working_sound) == "table" and p.working_sound.idle_sound end,
  wa = function(p) return type(p.working_sound) == "table" and p.working_sound.activate_sound end,
  wd = function(p) return type(p.working_sound) == "table" and p.working_sound.deactivate_sound end,
  op = function(p) return p.opening_sound or sound_in(p.open_door_trigger_effect, 0) end,
  cl = function(p) return p.closing_sound or sound_in(p.close_door_trigger_effect, 0) end,
  rd = function(p) return type(p.robot_door) == "table" and p.robot_door.animation_sound or p.animation_sound end,
  ["do"] = function(p) return going(p.door_opening_sound) end,
  ds = function(p) return stopped(p.door_opening_sound) end,
  dc = function(p) return going(p.door_closing_sound) end,
  dt = function(p) return stopped(p.door_closing_sound) end,
  ch = function(p) return going(p.charging_sound) end,
  rp = function(p) return p.repairing_sound end,
  dy = function(p) return p.dying_sound or sound_in(p.dying_trigger_effect, 0) end,
  wc = function(p) return p.warcry end,
  at = function(p) return p.starting_attack_sound end,
  as = function(p) return type(p.attack_parameters) == "table" and p.attack_parameters.sound end,
  pr = function(p) return p.preparing_sound end,
  pd = function(p) return p.prepared_sound end,
  pv = function(p) return p.prepared_alternative_sound end,
  fo = function(p) return p.folding_sound end,
  dr = function(p) return going(p.drilling_sound) end,
  dm = function(p) return p.drilling_sound and going(p.moving_sound) end,
  dn = function(p) return p.drilling_sound and stopped(p.moving_sound) end,
  rt = function(p) return p.rotating_sound and going(p.rotating_sound) end,
  ro = function(p) return p.roar end,
  hr = function(p) return p.hurt_roar end,
  ax = function(p) return going(p.arm_extending_sound) end,
  ay = function(p) return stopped(p.arm_extending_sound) end,
  cx = function(p) return going(p.central_orienting_sound) end,
  cy = function(p) return stopped(p.central_orienting_sound) end,
  gx = function(p) return going(p.grappler_extending_sound) end,
  gy = function(p) return stopped(p.grappler_extending_sound) end,
  pl = function(p) return p.planting_sound end,
  hv = function(p) return p.harvesting_sound end,
  ae = function(p) return p.arm_extend_sound end,
  ar = function(p) return p.arm_retract_sound end,
  mu = function(p) return p.munch_sound end,
  de = function(p) return p.deposit_sound end,
  ti = function(p) return sound_in(p.drive_over_tie_trigger, 0) end,
  te = function(p) return sound_in(p.drive_over_elevated_tie_trigger, 0) end,
  el = function(p) return type(p.elevated_rail_sound) == "table" and going(p.elevated_rail_sound) end,
  ho = function(p) return hatch(p, "opening_sound") end,
  hc = function(p) return hatch(p, "closing_sound") end,
  -- A pump's arm swinging to a fluid wagon and clamping on.
  pa = function(p) return going(p.arm_orienting_sound) end,
  pc = function(p) return p.clamp_sound end,
  -- What its dying explosion plays through its created_effect (the splash of every biter's and pentapod's).
  dx = function(p, raw)
    local name = p.dying_explosion
    if type(name) == "table" then
      name = name.name or name[1]
    end
    if type(name) == "table" then
      name = name.name
    end
    local e = type(name) == "string" and raw.explosion and raw.explosion[name]
    return type(e) == "table" and not e.sound and sound_in(e.created_effect, 0)
  end,
  -- A spidertron's or pentapod's leg as it comes down.
  lg = function(p, raw)
    local legs = type(p.spider_engine) == "table" and p.spider_engine.legs
    local one = type(legs) == "table" and (legs.leg and legs or legs[1])
    local leg = type(one) == "table" and raw["spider-leg"] and raw["spider-leg"][one.leg]
    return type(leg) == "table" and working(leg.working_sound)
  end,
}

-- {frames, speed a tick x 1000} of an animation, its frame_sequence's frames when it has one (its first layer, first direction), or nil.
local function frames_of(a, depth)
  if type(a) ~= "table" or depth > 6 then
    return nil
  end
  local count = type(a.frame_sequence) == "table" and #a.frame_sequence or a.frame_count
  if type(count) == "number" then
    return { count * (a.repeat_count or 1), math.floor((a.animation_speed or 1) * 1000 + 0.5) }
  end
  for _, k in ipairs({ "layers", "north", "animation", "north_animation" }) do
    local f = frames_of(a[k], depth + 1)
    if f then
      return f
    end
  end
  for _, v in ipairs(a) do
    local f = frames_of(v, depth + 1)
    if f then
      return f
    end
  end
  return nil
end

-- A machine's sound accents: a list of {frames, speed x 1000, frame, sound, directions, ...}, one for each
-- animation they go by (the machine's own, or the working visualisation an accent names). `directions` has a
-- bit for each quarter turn it plays for (1 north, 2 east, 4 south, 8 west), 0 for all. A crafting machine's
-- animations run at its crafting speed (constant_speed: at their own).
function M.accents(p, add)
  local ws = p.working_sound
  local list = type(ws) == "table" and ws.sound_accents
  if type(list) ~= "table" then
    return nil
  end
  list = list.sound and { list } or list
  local set = type(p.graphics_set) == "table" and p.graphics_set or p
  local shown = type(set.working_visualisations) == "table" and set.working_visualisations or {}
  local rate = type(p.crafting_speed) == "number" and p.crafting_speed or 1
  local by, order = {}, {}
  for _, a in ipairs(list) do
    local i = type(a) == "table" and add(a.sound) or 0
    local name = type(a) == "table" and a.play_for_working_visualisation or ""
    if i and i > 0 and by[name] == nil then
      local f, constant
      if name ~= "" then
        for _, v in ipairs(shown) do
          if type(v) == "table" and v.name == name then
            f, constant = frames_of(v, 0), v.constant_speed
            if f and v.animated_shift and (set.shift_animation_waypoint_stop_duration or 0) > 0 then
              -- It plays once at each place, and waits while the machine goes to the next.
              f[1] = math.floor((set.shift_animation_waypoint_stop_duration + (set.shift_animation_transition_duration or 0))
                * f[2] / 1000 + 0.5)
            end
            break
          end
        end
      else
        f = frames_of(set.animation or p.on_animation, 0)
        for _, v in ipairs(f and f[1] > 1 and {} or shown) do
          f = frames_of(v, 0) or f
          if f and f[1] > 1 then
            break
          end
        end
      end
      by[name] = f and { f[1], constant and f[2] or math.floor(f[2] * rate + 0.5) } or false
      order[#order + 1] = name
    end
    local rec = i and i > 0 and by[name]
    if rec then
      local dirs = 0
      local ds = a.play_for_directions
      for _, d in ipairs(type(ds) == "table" and ds or { ds }) do
        dirs = dirs + 2 ^ math.floor((tonumber(d) or 0) / 4)
      end
      rec[#rec + 1], rec[#rec + 2], rec[#rec + 3] = a.frame or 0, i, math.floor(dirs)
    end
  end
  local out = {}
  for _, name in ipairs(order) do
    if by[name] and by[name][1] > 1 and by[name][2] > 0 then
      out[#out + 1] = by[name]
    end
  end
  return #out > 0 and out or nil
end

-- A drill whose head goes from place to place (drilling_sound, moving_sound): the ticks at which its drilling is
-- first and last heard at a place, at which it leaves, and of the whole round; or nil.
local function drill_round(p)
  local set = type(p.graphics_set) == "table" and p.graphics_set or {}
  local stay = set.shift_animation_waypoint_stop_duration or 0
  for _, v in ipairs(stay > 0 and type(set.working_visualisations) == "table" and set.working_visualisations or {}) do
    local f = type(v) == "table" and v.animated_shift and frames_of(v, 0)
    if f and f[2] > 0 then
      local tick = 1000 / f[2]
      return math.floor((p.drilling_sound_animation_start_frame or 0) * tick), math.floor((p.drilling_sound_animation_end_frame or 0) * tick),
        math.floor(stay), math.floor(stay + (set.shift_animation_transition_duration or 0))
    end
  end
end

local function dark(sound)
  local avc = type(sound.advanced_volume_control) == "table" and sound.advanced_volume_control or {}
  return type(avc.darkness_threshold) == "number" and math.floor(avc.darkness_threshold * 100 + 0.5) or 0
end

-- What a prototype sounds like around the listener: its own ambient_sounds, or those of the one its
-- ambient_sounds_group names (every tree counts towards tree-01's birds and leaves).
local function ambient_of(p, all)
  local group = type(p.ambient_sounds_group) == "string" and all[p.ambient_sounds_group]
  return p.ambient_sounds or type(group) == "table" and group.ambient_sounds or nil
end

-- WorldAmbientSoundDefinitions (one or a list) as {sound, radius x 10, least, most, sounds for each thing x 1000,
-- average pause x 10, darkness_threshold x 100 (0 none, below 0 by day)} each, with the documented defaults.
function M.ambient(defs, add)
  if type(defs) ~= "table" then
    return nil
  end
  local out = {}
  for _, d in ipairs(defs.sound and { defs } or defs) do
    local i = type(d) == "table" and add(d.sound) or 0
    if i and i > 0 then
      out[#out + 1] = { i, math.floor((d.radius or 10) * 10 + 0.5), d.min_entity_count or 5, d.max_entity_count or 15,
        math.floor((d.entity_to_sound_ratio or 0.2) * 1000 + 0.5), math.floor((d.average_pause_seconds or 0) * 10 + 0.5), dark(d.sound) }
    end
  end
  return #out > 0 and out or nil
end

-- What a vehicle running into something sounds like (event_sounds.lua's; not sent): `by` each vehicle's
-- {deliver_category, impact_speed_to_volume_ratio}, `of` the impact_category of what is hit (none: "default"), `s`
-- the sound of the two, "deliver/impact".
local function crashes(raw, each, add)
  local out = { by = {}, of = {}, s = {} }
  each("deliver-impact-combination", function(_, p)
    local i = add(sound_in(p.trigger_effect_item, 0))
    if i and i > 0 then
      out.s[p.deliver_category .. "/" .. p.impact_category] = i
    end
  end)
  for kind in pairs(raw) do
    each(kind, function(name, p)
      if not p.collision_box then
        return
      end
      if type(p.deliver_category) == "string" then
        out.by[name] = { p.deliver_category, p.impact_speed_to_volume_ratio or 5 }
      end
      if p.impact_category and p.impact_category ~= "default" then
        out.of[name] = p.impact_category
      end
    end)
  end
  return out
end

-- Kinds the client never sees as entities (no prototype id): their working and activate sound by name (`nl`).
local NAMED_KINDS = { "fire", "smoke-with-trigger", "beam", "projectile", "stream" }

-- Data stage: the mod-data prototype. Each part in its own pcall: a mod's odd sound costs only its name.
function M.prototype(raw)
  local sounds, index = {}, {}
  -- A sound's place in the list; 0 for no sound; nil for one that can't be read (left out).
  local function add(sound)
    if sound == nil then
      return 0
    end
    local ok, e = pcall(M.entry, sound)
    if not ok or not e then
      return nil
    end
    local k = key_of(e)
    if not index[k] then
      sounds[#sounds + 1] = e
      index[k] = #sounds
    end
    return index[k]
  end
  local function each(kind, fn)
    if type(raw[kind]) == "table" then
      for name, p in pairs(raw[kind]) do
        if type(p) == "table" then
          pcall(fn, name, p)
        end
      end
    end
  end
  local tile, entity, decorative, armor = {}, {}, {}, {}
  -- Every tile, those without a sound too: the client then knows it is walked on in silence.
  each("tile", function(name, p) tile[name] = add(p.walking_sound) end)
  for kind in pairs(raw) do
    if kind == "resource" or (type(kind) == "string" and kind:find("rail", 1, true)) then
      each(kind, function(name, p)
        if p.walking_sound then
          entity[name] = add(p.walking_sound)
        end
      end)
    end
  end
  for _, kind in ipairs({ "optimized-decorative", "decorative" }) do
    each(kind, function(name, p)
      if p.walking_sound then
        decorative[name] = add(p.walking_sound)
      end
    end)
  end
  each("armor", function(name, p)
    if p.steps_sound or p.moving_sound then
      armor[name] = { add(p.steps_sound) or 0, add(p.moving_sound) or 0 }
    end
  end)
  local u = { 0, 0 }
  pcall(function()
    local us = raw["utility-sounds"] and raw["utility-sounds"].default
    if type(us) == "table" then
      u = { add(us.metal_walking_sound) or 0, add(us.heat_pipe_walking_sound) or 0 }
    end
  end)
  -- The night vision equipment's activate and deactivate sounds (the client plays them as it turns on and
  -- off); the vanilla one's name first, else any. 0 for a sound it has none of.
  local nv = { 0, 0 }
  pcall(function()
    local all = raw["night-vision-equipment"]
    local p = type(all) == "table" and (all["night-vision-equipment"] or select(2, next(all)))
    if type(p) == "table" then
      nv = { add(p.activate_sound) or 0, add(p.deactivate_sound) or 0 }
    end
  end)
  -- Every entity's event sounds (EVENTS), with how a working sound is rationed: `wm` max_sounds_per_prototype, `wp`
  -- its chance to start each tick, in millionths (a biter's call, a robot's chirp; none: it loops).
  -- `rx` a demolisher's chance to roar each tick, in millionths; `hurt` when it roars hurt (event_sounds.lua's).
  local events, named, accents, around, hurt = {}, {}, {}, {}, {}
  for kind in pairs(raw) do
    each(kind, function(name, p)
      if not p.collision_box and not p.selection_box then
        return  -- not an entity
      end
      local rec
      for code, find in pairs(EVENTS) do
        local ok, sound = pcall(find, p, raw)
        local i = ok and type(sound) == "table" and add(sound) or nil
        if i and i > 0 then
          rec = rec or {}
          rec[code] = i
        end
      end
      if rec then
        local ws = p.working_sound
        if rec.ws and type(ws.max_sounds_per_prototype) == "number" then
          rec.wm = math.floor(ws.max_sounds_per_prototype)
        end
        if rec.ws and type(ws.probability) == "number" and ws.probability < 1 then
          rec.wp = math.floor(ws.probability * 1000000 + 0.5)
        end
        if type(p.tie_distance) == "number" and rec.ti then
          rec.td = math.floor(p.tie_distance * 10 + 0.5)
          rec.ts = math.floor((p.drive_over_tie_trigger_minimal_speed or 0) * 1000 + 0.5)
        end
        if rec.pv then
          rec.pw = math.floor((p.prepared_alternative_chance or 0) * 1000 + 0.5)
        end
        if rec.dr then
          rec.da, rec.db, rec.dw, rec.dl = drill_round(p)
        end
        if rec.ro then
          rec.rx = math.floor((p.roar_probability or 1 / 360) * 1000000 + 0.5)
        end
        if rec.hr and type(p.hurt_thresholds) == "table" then
          hurt[name] = {}
          for i, part in ipairs(p.hurt_thresholds) do
            hurt[name][i] = math.floor(part * 1000 + 0.5)
          end
        end
        events[name] = rec
      end
      local ok, list = pcall(M.accents, p, add)
      accents[name] = ok and list or nil
      ok, list = pcall(M.ambient, ambient_of(p, raw[kind]), add)
      around[name] = ok and list or nil
    end)
  end
  for _, kind in ipairs(NAMED_KINDS) do
    each(kind, function(name, p)
      local ws = p.working_sound
      local main = add(working(ws)) or 0
      local start = type(ws) == "table" and ws.activate_sound and add(ws.activate_sound) or 0
      if main > 0 or start > 0 then
        named[name] = { main, start }
      end
    end)
  end
  -- Each tile under a vehicle's wheels (driving_sound) and under mech armour coming down (landing_steps_sound).
  local tile_more, tile_around = {}, {}
  each("tile", function(name, p)
    local ok, list = pcall(M.ambient, ambient_of(p, raw.tile), add)
    tile_around[name] = ok and list or nil
    local drive = p.driving_sound and add(going(p.driving_sound)) or 0
    local land = p.landing_steps_sound and add(p.landing_steps_sound) or 0
    if drive > 0 or land > 0 then
      tile_more[name] = { drive, land }
    end
  end)
  local flight = {}
  each("armor", function(name, p)
    local up = p.takeoff_sound and add(p.takeoff_sound) or 0
    local fly = p.flight_sound and add(going(p.flight_sound)) or 0
    local down = p.landing_sound and add(p.landing_sound) or 0
    if up > 0 or fly > 0 or down > 0 then
      flight[name] = { up, fly, down }
    end
  end)
  return {
    type = "mod-data", name = M.NAME, data_type = M.NAME,
    data = { s = sounds, tile = tile, entity = entity, decorative = decorative, armor = armor, u = u, nv = nv,
      events = events, named = named, tile_more = tile_more, flight = flight,
      accents = accents, around = around, tile_around = tile_around, hurt = hurt,
      crash = crashes(raw, each, add) },
  }
end

-- Runtime: the `steps` messages, made once a load from the list (prototype data and the registry's ids
-- alone: module-local). None when there is no list (the data stage's failed): nothing is sent, and the
-- client keeps its own table. This file is loaded in the data stage too, so the registry comes as an
-- argument rather than a require.
local parts_cache

local function get(data, key)
  local ok, v = pcall(function() return data.get(key) end)
  return ok and type(v) == "table" and v or nil
end

local function bytes_of(rec)
  local n = 12
  for _, v in ipairs(rec) do
    n = n + (type(v) == "table" and #table.concat(v, "\",\"") + 4 or #tostring(v)) + 1
  end
  return n
end

-- A sound whose own file list is bigger than a part (a mod listing dozens of long, unnumbered files)
-- keeps as many of its files as fit, with a log line: a part over the outbox's bytes a tick would wait.
function M.fit(rec, i)
  if type(rec) ~= "table" or type(rec[1]) ~= "table" or bytes_of(rec) <= M.PART_BYTES then
    return rec
  end
  local files, n = {}, 12 + #tostring(rec[2]) + 8
  for _, f in ipairs(rec[1]) do
    n = n + #f + 3
    if n > M.PART_BYTES then
      break
    end
    files[#files + 1] = f
  end
  log("[Zenith] steps: sound " .. i .. " lists " .. #rec[1] .. " files, too many for one message: " .. #files .. " sent")
  return { files, rec[2], #files, rec[4], rec[5], rec[6] }
end

local function build(registry)
  local ok, data = pcall(function() return prototypes.mod_data[M.NAME] end)
  if not ok or not data then
    return false
  end
  local s = get(data, "s")
  if not s then
    return false
  end
  local lists = { s = {}, tl = {}, el = {}, dl = {}, al = {}, tm = {}, af = {}, xl = {}, nl = {}, ac = {}, ap = {}, at = {} }
  for i = 1, #s do
    lists.s[i] = M.fit(s[i], i)
  end
  local function ids(src, out, id_of)
    for name, v in pairs(src or {}) do
      local id = id_of(name)
      if id and id > 0 then
        if type(v) == "table" then
          out[#out + 1] = { id, v[1] or 0, v[2] or 0 }
        else
          out[#out + 1] = { id, v }
        end
      end
    end
    table.sort(out, function(a, b) return a[1] < b[1] end)
  end
  ids(get(data, "tile"), lists.tl, registry.tile_id)
  ids(get(data, "entity"), lists.el, registry.entity_id)
  ids(get(data, "decorative"), lists.dl, registry.decorative_id)
  ids(get(data, "armor"), lists.al, registry.item_id)
  ids(get(data, "tile_more"), lists.tm, registry.tile_id)
  -- [item id, take-off, flight, landing]; [entity id, code, sound, code, sound, ...], codes in order; [name, sound, start].
  for name, v in pairs(get(data, "flight") or {}) do
    local id = registry.item_id(name)
    if id and id > 0 then
      lists.af[#lists.af + 1] = { id, v[1] or 0, v[2] or 0, v[3] or 0 }
    end
  end
  for name, rec in pairs(get(data, "events") or {}) do
    local id = registry.entity_id(name)
    if id and id > 0 then
      local codes = {}
      for code in pairs(rec) do
        codes[#codes + 1] = code
      end
      table.sort(codes)
      local out = { id }
      for _, code in ipairs(codes) do
        out[#out + 1] = code
        out[#out + 1] = rec[code]
      end
      lists.xl[#lists.xl + 1] = out
    end
  end
  for name, v in pairs(get(data, "named") or {}) do
    lists.nl[#lists.nl + 1] = { name, v[1] or 0, v[2] or 0 }
  end
  for _, key in ipairs({ "af", "xl", "nl" }) do
    table.sort(lists[key], function(a, b) return a[1] < b[1] end)
  end
  -- A prototype's several records in their own order, one after the other: [id, ...the record].
  local function several(src, out, id_of)
    local names = {}
    for name in pairs(src or {}) do
      local id = id_of(name)
      if id and id > 0 then
        names[#names + 1] = { id, name }
      end
    end
    table.sort(names, function(a, b) return a[1] < b[1] end)
    for _, n in ipairs(names) do
      for _, rec in ipairs(src[n[2]]) do
        local one = { n[1] }
        for _, v in ipairs(rec) do
          one[#one + 1] = v
        end
        out[#out + 1] = one
      end
    end
  end
  several(get(data, "accents"), lists.ac, registry.entity_id)
  several(get(data, "around"), lists.ap, registry.entity_id)
  several(get(data, "tile_around"), lists.at, registry.tile_id)
  local u = get(data, "u") or { 0, 0 }
  -- Split into parts under PART_BYTES, the sounds first (the names point at them), in order.
  local nv = get(data, "nv") or { 0, 0 }
  local parts, part, size = {}, { u = { u[1] or 0, u[2] or 0 }, nv = { nv[1] or 0, nv[2] or 0 } }, 0
  for _, key in ipairs({ "s", "tl", "el", "dl", "al", "tm", "af", "xl", "nl", "ac", "ap", "at" }) do
    for _, rec in ipairs(lists[key]) do
      local b = bytes_of(rec)
      if size + b > M.PART_BYTES and size > 0 then
        parts[#parts + 1] = part
        part, size = {}, 0
      end
      part[key] = part[key] or {}
      part[key][#part[key] + 1] = rec
      size = size + b
    end
  end
  parts[#parts + 1] = part
  return parts
end

-- The messages to send, new tables each time (the outbox numbers them): [] without a list.
function M.messages(registry)
  if parts_cache == nil then
    parts_cache = build(registry)
  end
  local out = {}
  for i, p in ipairs(parts_cache or {}) do
    local msg = { t = "steps", part = i, parts = #parts_cache }
    for k, v in pairs(p) do
      msg[k] = v
    end
    out[#out + 1] = msg
  end
  return out
end

return M
