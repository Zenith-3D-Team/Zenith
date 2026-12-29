-- Factorio's fullscreen flash (the `camera-effect` trigger effect: the atomic bomb, Fulgora's lightning), told to the
-- client however far away it goes off: a bomb's is seen up to 800 tiles off, shots.lua looks 48 round the focus.
-- Factorio raises no event for it, so, as blasts.lua does for what changes the ground:
--
-- Data stage (M.mark, from data-final-fixes.lua): every list of effects with a camera effect in it (any mod's too) gets
-- a `script` effect of ours put before it, which does nothing in the game but raise on_script_trigger_effect where it
-- goes off. The camera effect's numbers are in the effect's id, as whole numbers:
--   zenith-flash/<strength in 1/1000>/<duration>/<ease in>/<ease out>/<delay>/<full strength up to>/<ends at>
--
-- Runtime (M.on_effect): one inside its distance of the focus goes at once as `lt.f`, unless it is on ground the client's
-- force has not explored or, with other teams, doesn't see (map_teams.lua). Nothing is stored.

local M = {}

M.PREFIX = "zenith-flash/"
local NUMBERS = { "duration", "ease_in_duration", "ease_out_duration", "delay", "full_strength_max_distance", "max_distance" }
-- The prototypes whose triggers go off by themselves. (Not every table of data.raw: walking all of it takes its time.)
local TYPES = { "projectile", "artillery-projectile", "explosion", "lightning", "fire", "smoke-with-trigger", "stream", "beam",
  "land-mine", "segment", "segmented-unit", "asteroid", "reactor", "fusion-reactor", "ammo", "capsule" }

local function id_of(list)
  for _, e in pairs(list) do
    if type(e) == "table" and e.type == "camera-effect" and type(e.strength) == "number" then
      local id = M.PREFIX .. math.floor(e.strength * 1000 + 0.5)
      for _, k in ipairs(NUMBERS) do
        id = id .. "/" .. math.floor(type(e[k]) == "number" and e[k] or 0)
      end
      return id
    end
  end
  return nil
end

local function marked(list)
  for _, e in pairs(list) do
    if type(e) == "table" and e.type == "script" and type(e.effect_id) == "string" and e.effect_id:sub(1, #M.PREFIX) == M.PREFIX then
      return true
    end
  end
  return false
end

-- Each table once (prototypes share some); what is to be marked is changed after the walk.
local function walk(t, seen, found)
  if seen[t] then
    return
  end
  seen[t] = true
  for k, v in pairs(t) do
    if type(v) == "table" then
      walk(v, seen, found)
      if type(k) == "string" and (v.type == "camera-effect" or type(v[1]) == "table") then
        found[#found + 1] = { t, k, id_of(v.type and { v } or v) }
      end
    end
  end
end

-- Marks every camera effect in data.raw; how many.
function M.mark(raw)
  local found, seen, n = {}, {}, 0
  for _, kind in ipairs(TYPES) do
    if type(raw[kind]) == "table" then
      walk(raw[kind], seen, found)
    end
  end
  for _, f in ipairs(found) do
    local v, marker = f[1][f[2]], { type = "script", effect_id = f[3], show_in_tooltip = false }
    if f[3] and v.type then
      f[1][f[2]] = { marker, v }
      n = n + 1
    elseif f[3] and not marked(v) then -- (a list two prototypes share is found twice)
      table.insert(v, 1, marker)
      n = n + 1
    end
  end
  return n
end

-- Runtime. The modules are handed over by M.register: the data stage has none of them.
local world, transport, teams

local NEAR = 48 -- tiles: shots.lua's MAX_RADIUS
local specs = {} -- effect id -> its seven numbers or false; from the id alone
local function spec_of(id)
  local spec = specs[id]
  if spec == nil then
    spec = false
    if id:sub(1, #M.PREFIX) == M.PREFIX then
      local l = {}
      for v in id:sub(#M.PREFIX + 1):gmatch("%d+") do
        l[#l + 1] = tonumber(v)
      end
      spec = #l == 7 and l or false
      if spec and math.max(spec[6], spec[7]) == 0 then
        -- (Neither distance given, both default to 0. What Factorio does then isn't written anywhere; a flash nobody could
        -- see would be no use to its mod, so it is told as far as other blasts are looked for.)
        spec[6], spec[7] = NEAR, NEAR
      end
    end
    specs[id] = spec
  end
  return spec
end

local function position(at, entity)
  return at or (entity and entity.valid and entity.position) or nil
end

function M.on_effect(event)
  local spec = type(event.effect_id) == "string" and spec_of(event.effect_id)
  local s = storage.f3d
  if not (spec and s and s.client and s.focus) then
    return
  end
  local surface = world.surface()
  if not (surface and surface.index == event.surface_index) then
    return
  end
  local at = position(event.target_position, event.target_entity) or position(event.source_position, event.source_entity)
  if not at then
    return
  end
  local x, y = at.x or at[1], at.y or at[2]
  local dx, dy, far = x - s.focus.x, y - s.focus.y, math.max(spec[6], spec[7])
  if dx * dx + dy * dy > far * far or teams.dark(surface, at) then
    return
  end
  local f = { world.fixed(x), world.fixed(y) }
  for i, v in ipairs(spec) do
    f[i + 2] = v
  end
  transport.send_now({ t = "lt", l = {}, f = f })
end

-- on_script_trigger_effect has one handler a mod: whatever is there already (blasts.lua's) goes on being called.
function M.register(deps)
  world, transport, teams = deps.world, deps.transport, deps.teams
  local id = defines.events.on_script_trigger_effect
  if not id then
    return
  end
  local before = script.get_event_handler(id)
  script.on_event(id, function(event)
    if before then
      before(event)
    end
    deps.guard("flashes", M.on_effect, event)
  end)
end

return M
