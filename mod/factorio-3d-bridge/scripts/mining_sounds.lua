-- Each minable entity's own mining_sound (J11): what Factorio plays at each swing while the
-- character's hand mines it (rocks their stone, the stone patch its own, Space Age's plants and ice
-- theirs). The runtime API has no reader for it, so the data stage (data-final-fixes.lua) lists them
-- in a `mod-data` prototype ("zenith-mining-sounds") and the runtime sends them to the client in
-- `eprops` (`ms`, ui_actions.lua). Entities without one play Factorio's default, which the client
-- knows: the wood sound for trees, the ore sound for everything else.
--
-- With them each entity's own repair_sound (K13, `rsd`): what plays while a repair pack mends it (stone
-- walls and furnaces their hammering); without one the client plays Factorio's default_manual_repair.
--
-- And each entity's own open_sound and close_sound (`os`, `cs`): what Factorio plays as its window
-- opens and closes (machines, chests, inserters, belts, vehicles' doors, the ghost's own). These keep
-- their volume, `[sound, volume x 100]`. With them the UtilitySounds machine_gui_open and
-- machine_gui_close (`ou`), what the client plays for an entity with none.
--
-- And (v032-snd-w3) what building, mining out and turning one sounds like: each entity's own build_sound,
-- mined_sound and rotated_sound (`bd`, `md`, `rd`, `[sound, volume x 100]`; trees' tree-mined, fish's, Space
-- Age's plants', the ghosts'), the entity-ghost's build sounds by size (`gb`), each tile's build sounds by
-- size and mined sound (`ts`), vehicles' engine start and stop, no-fuel and brake sounds (`vs`), what
-- eating a use-on-self capsule plays (`cu`, raw fish), and UtilityConstants' size thresholds (`ua` the
-- entity area classes, `ba` a blueprint's).
--
-- A sound is kept as the file of its first variation with "__mod__/" made "mod/" and a variation's
-- number taken off ("base/sound/axe-mining-stone"), how the client finds a sound's variations in the
-- player's install. Only prototype data: the same on every peer.

local M = {}

M.NAME = "zenith-mining-sounds"

-- The first file a Sound plays: {filename}, {variations = {...}}, or a list of variations as
-- sound_variations() makes them.
local function first_file(sound, depth)
  if type(sound) == "string" then
    return sound  -- a Sound given as its file alone (Factorio takes a FileName)
  end
  if type(sound) ~= "table" or depth > 4 then
    return nil
  end
  if type(sound.filename) == "string" then
    return sound.filename
  end
  if sound.variations then
    local f = first_file(sound.variations, depth + 1)
    if f then
      return f
    end
  end
  return first_file(sound[1], depth + 1)
end

-- "__base__/sound/axe-mining-stone-1.ogg" -> "base/sound/axe-mining-stone"; nil for anything else.
function M.prefix(file)
  local mod, path = string.match(file or "", "^__([%w_%-]+)__/(.+)$")
  if not mod then
    return nil
  end
  path = path:gsub("%.%w+$", "")
  path = path:gsub("%-%d+$", "")
  return mod .. "/" .. path
end

-- The volume a Sound plays at: its own, else its first variation's; 1 without one.
local function volume_of(sound, depth)
  if type(sound) ~= "table" or depth > 4 then
    return 1
  end
  if type(sound.volume) == "number" then
    return sound.volume
  end
  if sound.variations then
    return volume_of(sound.variations, depth + 1)
  end
  return volume_of(sound[1], depth + 1)
end

M.first_file, M.volume_of = first_file, volume_of  -- (speaker_notes.lua)

-- `[sound, volume x 100]` for a window's sound, or nil.
function M.gui_sound(sound)
  local prefix = M.prefix(first_file(sound, 0))
  if not prefix then
    return nil
  end
  return { prefix, math.floor(math.max(0, volume_of(sound, 0)) * 100 + 0.5) }
end

-- Data stage: the mod-data prototype, {ms = {entity name = sound}, rs = {entity name = sound},
-- os = {entity name = [sound, volume]}, cs = {...}, ou = {[open], [close]}}.
-- `[sound, volume x 100]` of a play-sound trigger effect somewhere in `effects` (a TriggerEffect or a
-- list of them, nested in triggers' deliveries), or nil.
local function play_sound_in(t, depth)
  if type(t) ~= "table" or depth > 6 then
    return nil
  end
  if t.type == "play-sound" and t.sound then
    return M.gui_sound(t.sound)
  end
  for _, k in ipairs({ "action", "action_delivery", "target_effects", "source_effects" }) do
    local f = play_sound_in(t[k], depth + 1)
    if f then
      return f
    end
  end
  for _, v in ipairs(t) do
    local f = play_sound_in(v, depth + 1)
    if f then
      return f
    end
  end
  return nil
end

-- A vehicle's {start, stop, no fuel, brakes, brake speed x 1000} (0 for one missing), or nil without any.
local function vehicle_sounds(p)
  if p.type ~= "car" and p.type ~= "spider-vehicle" and p.type ~= "locomotive" then
    return nil
  end
  local ws = type(p.working_sound) == "table" and p.working_sound or {}
  local start, stop = M.gui_sound(ws.activate_sound), M.gui_sound(ws.deactivate_sound)
  local nofuel, brake = M.gui_sound(p.sound_no_fuel), play_sound_in(p.stop_trigger, 0)
  if not (start or stop or nofuel or brake) then
    return nil
  end
  local speed = type(p.stop_trigger_speed) == "number" and math.floor(p.stop_trigger_speed * 1000 + 0.5) or 0
  return { start or 0, stop or 0, nofuel or 0, brake or 0, speed }
end

-- A tile's {small, medium, large, mined} (0 for one missing): its build_sound is a TileBuildSound (by how
-- many tiles go down at once) or one Sound for all three. Nil without any.
local function tile_sounds(t)
  local b = t.build_sound
  local small, medium, large
  if type(b) == "table" and (b.small or b.medium or b.large) then
    small, medium, large = M.gui_sound(b.small), M.gui_sound(b.medium), M.gui_sound(b.large)
  elseif b then
    small = M.gui_sound(b)
    medium, large = small, small
  end
  local mined = M.gui_sound(t.mined_sound)
  if not (small or medium or large or mined) then
    return nil
  end
  return { small or 0, medium or 0, large or 0, mined or 0 }
end

-- UtilityConstants' area thresholds, or nil for one the data hasn't.
local function thresholds(uc, keys)
  if type(uc) ~= "table" then
    return nil
  end
  local out = {}
  for i, k in ipairs(keys) do
    if type(uc[k]) ~= "number" then
      return nil
    end
    out[i] = uc[k]
  end
  return out
end

function M.prototype(raw)
  local ms, rs, os, cs = {}, {}, {}, {}
  local bd, md, rd, vs, ts, cu = {}, {}, {}, {}, {}, {}
  for _, protos in pairs(raw) do
    if type(protos) == "table" then
      for name, p in pairs(protos) do
        if type(p) == "table" and p.minable and p.mining_sound then
          local sound = M.prefix(first_file(p.mining_sound, 0))
          if sound then
            ms[name] = sound
          end
        end
        if type(p) == "table" and p.repair_sound then
          local sound = M.prefix(first_file(p.repair_sound, 0))
          if sound then
            rs[name] = sound
          end
        end
        -- Entities only (an item's open_sound is its own window's, a blueprint's): they have a selection box, but
        -- for the entity-ghost (2.1's has none; a ghost's window plays its sounds).
        if type(p) == "table" and (p.selection_box or p.type == "entity-ghost") and (p.open_sound or p.close_sound) then
          os[name] = M.gui_sound(p.open_sound)
          cs[name] = M.gui_sound(p.close_sound)
        end
        -- Entities' own build, mined and rotated sounds (the ghosts' too: neither has a selection box in 2.1).
        if type(p) == "table" and (p.selection_box or p.type == "entity-ghost" or p.type == "tile-ghost") then
          -- (The entity-ghost's build sounds go by size, in `gb`.)
          bd[name] = p.build_sound and p.type ~= "entity-ghost" and M.gui_sound(p.build_sound) or nil
          md[name] = p.mined_sound and M.gui_sound(p.mined_sound) or nil
          rd[name] = p.rotated_sound and M.gui_sound(p.rotated_sound) or nil
          vs[name] = vehicle_sounds(p)
        end
      end
    end
  end
  local u = raw["utility-sounds"] and raw["utility-sounds"].default
  local ou = type(u) == "table" and { M.gui_sound(u.machine_gui_open) or 0, M.gui_sound(u.machine_gui_close) or 0 } or nil
  -- The entity-ghost's build sounds by size: small (its build_sound), medium, large, huge.
  local g = raw["entity-ghost"] and raw["entity-ghost"]["entity-ghost"]
  local gb = nil
  if type(g) == "table" then
    gb = { M.gui_sound(g.build_sound) or 0, M.gui_sound(g.medium_build_sound) or 0,
      M.gui_sound(g.large_build_sound) or 0, M.gui_sound(g.huge_build_sound) or 0 }
  end
  for name, t in pairs(raw.tile or {}) do
    if type(t) == "table" then
      ts[name] = tile_sounds(t)
    end
  end
  -- Use-on-self capsules (raw fish): the sound their action plays as one is eaten.
  for name, c in pairs(raw.capsule or {}) do
    local a = type(c) == "table" and c.capsule_action
    if type(a) == "table" and a.type == "use-on-self" and type(a.attack_parameters) == "table" then
      cu[name] = play_sound_in(a.attack_parameters.ammo_type, 0)
    end
  end
  local uc = raw["utility-constants"] and raw["utility-constants"].default
  local ua = thresholds(uc, { "small_area_size", "medium_area_size", "large_area_size", "huge_area_size" })
  local ba = thresholds(uc, { "small_blueprint_area_size", "medium_blueprint_area_size", "large_blueprint_area_size" })
  return { type = "mod-data", name = M.NAME, data_type = M.NAME, data = { ms = ms, rs = rs, os = os, cs = cs, ou = ou,
    bd = bd, md = md, rd = rd, vs = vs, gb = gb, ts = ts, cu = cu, ua = ua, ba = ba } }
end

-- Runtime: the entity's own mining sound, or nil (none, or no list: the client's defaults then).
-- Module-local caches made from prototype data alone.
local caches = {}

local function list(key)
  if caches[key] == nil then
    local ok, l = pcall(function() return prototypes.mod_data[M.NAME].get(key) end)
    caches[key] = (ok and type(l) == "table") and l or false
  end
  return caches[key]
end

function M.of(name)
  local l = list("ms")
  return l and l[name] or nil
end

-- Its own repair sound, or nil (Factorio's default then).
function M.repair_of(name)
  local l = list("rs")
  return l and l[name] or nil
end

-- Its own window sounds, `[sound, volume x 100]` each or nil: open, close.
function M.open_of(name)
  local o, c = list("os"), list("cs")
  return o and o[name] or nil, c and c[name] or nil
end

-- The UtilitySounds machine_gui_open / machine_gui_close as `{[open], [close]}` (0 for one missing),
-- or nil without a list.
function M.gui_defaults()
  local l = list("ou")
  return l or nil
end

-- Its own build, mined and rotated sounds, `[sound, volume x 100]` each or nil (v032-snd-w3).
function M.world_of(name)
  local b, m, r = list("bd"), list("md"), list("rd")
  return b and b[name] or nil, m and m[name] or nil, r and r[name] or nil
end

-- A vehicle's {start, stop, no fuel, brakes, brake speed x 1000}, or nil.
function M.vehicle_of(name)
  local l = list("vs")
  return l and l[name] or nil
end

-- What goes on `eprops` itself (v032-snd-w3), each nil without the list: `gb` the entity-ghost's build sounds
-- by size, `ua` / `ba` the size thresholds, `tsd` the tiles' sounds as [[tile id, small, medium, large, mined],
-- ...] for the tiles `tile_id` knows (sorted by id), `cu` {capsule name = sound}.
function M.message_extras(tile_id)
  local out = { gb = list("gb") or nil, ua = list("ua") or nil, ba = list("ba") or nil, cu = list("cu") or nil }
  local ts = list("ts")
  if ts then
    local rows = {}
    for name, v in pairs(ts) do
      local id = tile_id(name)
      if id and id > 0 then
        rows[#rows + 1] = { id, v[1], v[2], v[3], v[4] }
      end
    end
    table.sort(rows, function(a, b) return a[1] < b[1] end)
    out.tsd = rows
  end
  return out
end

-- The entity-ghost prototype's window sounds the same way (its own open sound), or nil for none.
function M.ghost_sounds()
  local o, c = M.open_of("entity-ghost")
  if not (o or c) then
    return nil
  end
  return { o or 0, c or 0 }
end

return M
