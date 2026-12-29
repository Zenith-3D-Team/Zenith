-- What a blast does to the ground, told to the client at once: an atomic bomb's burnt disc, blown-up cliffs, and
-- the grass and small plants a grenade, shell or bomb clears. Factorio raises no event for any of it.
--
-- Data stage (M.mark, from data-final-fixes.lua): every trigger that changes tiles, cliffs or decoratives (any
-- mod's too) gets a `script` effect of ours put before it, which does nothing in the game but raise
-- on_script_trigger_effect where the trigger goes off. What it changes and how far is in the effect's id:
--   zenith-blast/<t c d, those it changes>/<s: a source effect, or ->/<radius in 1/100 tile>
-- Before, not after: the handler then still sees the ground as it was, and what is there a tick later says exactly
-- what changed. So a hundredth grenade on bare ground sends nothing and costs one small search.
--
-- Runtime (M.on_effect, M.tick): the ground inside the radius is noted, and compared from on_tick, in slices under the
-- events' share of the work budget. Tiles that differ go as `tiles`; cliffs as `del`, as cliff explosives' do
-- (tracker.watch_cliffs_around); a chunk whose decoratives differ has its `dec` sent again. Each raises the chunk's
-- change count, so a client coming back, or another one, gets the ground as it is now.
-- storage.f3d.blasts: the blasts still to compare, {si, x, y, r, tk (tick), t (tile names, row by row), n (entities
-- in the square), ds (decoratives' sum)}; `t` is one table for all clients that see the same blast. Written only from the event and on_tick, so the same on every peer.
-- `/f3d-perf blast_ground off`: nothing told, as before.

local M = {}

M.PREFIX = "zenith-blast/"
local CHANGES = { ["set-tile"] = "t", ["damage-tile"] = "t", ["destroy-cliffs"] = "c", ["destroy-decoratives"] = "d" }

---------------------------------------------------------------------------------------------------
-- Data stage

-- Told by what it is, not by the field it stands in: Factorio takes these four only where an effect may stand, and
-- there one effect or a list of them alike (prototype docs, TriggerEffect). Cliff explosives' capsule_action, the one
-- other thing with such a type, has the attack_parameters an effect never has.
local function changes(e)
  return type(e) == "table" and CHANGES[e.type] ~= nil and e.attack_parameters == nil
    and (type(e.radius) == "number" or e.type == "damage-tile") and CHANGES[e.type] or nil -- (its radius is optional: one tile)
end

local function radius_of(e)
  local r = 0
  for _, k in ipairs({ "radius", "spawn_max_radius" }) do
    if type(e[k]) == "number" then
      r = math.max(r, e[k])
    end
  end
  return r
end

-- The id for a list of effects, or nil when none of them changes the ground. (`create-decorative` alone doesn't
-- count: Gleba's plants make theirs by the thousand as the map is generated, and what is built is looked at anyway.)
local function id_of(list, source)
  local what, r = {}, 0
  for _, e in pairs(list) do
    if type(e) == "table" then
      local c = changes(e)
      if c then
        what[c] = true
      end
      if c or e.type == "create-decorative" then
        r = math.max(r, radius_of(e))
      end
    end
  end
  if next(what) == nil then
    return nil
  end
  return M.PREFIX .. (what.t and "t" or "") .. (what.c and "c" or "") .. (what.d and "d" or "") .. "/"
    .. (source and "s" or "-") .. "/" .. math.floor(math.max(r, 0.5) * 100 + 0.5)
end

local function is_ours(e)
  return e.type == "script" and type(e.effect_id) == "string" and e.effect_id:sub(1, #M.PREFIX) == M.PREFIX
end

local function marker(id)
  return { type = "script", effect_id = id, show_in_tooltip = false }
end

-- Every table under `t` once (`seen`: prototypes share tables, and some point back at themselves). What is to be marked
-- goes in `found` ({table, key, id}) and is changed after the walk, no table while it is being gone through.
local function walk(t, seen, found)
  if seen[t] then
    return
  end
  seen[t] = true
  for k, v in pairs(t) do
    if type(v) == "table" then
      walk(v, seen, found)
      if type(k) == "string" then
        local id
        if changes(v) then
          id = id_of({ v }, k == "source_effects")
        elseif type(v[1]) == "table" then
          id = id_of(v, k == "source_effects")
        end
        if id then
          found[#found + 1] = { t, k, id }
        end
      end
    end
  end
end

-- Marks every trigger in data.raw that changes the ground; how many.
function M.mark(raw)
  local found, n = {}, 0
  walk(raw, raw["mod-data"] and { [raw["mod-data"]] = true } or {}, found) -- (other mods' own notes stay as they are)
  for _, f in ipairs(found) do
    local v = f[1][f[2]]
    if changes(v) then
      f[1][f[2]] = { marker(f[3]), v }
      n = n + 1
    elseif not is_ours(v[1]) then -- (a list two prototypes share is found twice)
      table.insert(v, 1, marker(f[3]))
      n = n + 1
    end
  end
  return n
end

---------------------------------------------------------------------------------------------------
-- Runtime (the modules are handed over by M.init: the data stage has none of them)

local world, budget, perf, registry, profile, watch_cliffs

function M.init(deps)
  world, budget, perf, registry, profile = deps.world, deps.budget, deps.perf, deps.registry, deps.profile
  watch_cliffs = deps.watch_cliffs
end

local CHUNK = 32
local MARGIN = 1            -- tiles beyond the radius looked at: changed tiles correct their neighbours
local MAX_NOTED = 24        -- a bigger radius isn't noted tile by tile: its chunks are sent again whole
local MAX_WAITING = 48      -- so are the chunks of a blast that comes while this many wait
local NOTES_A_TICK = 24     -- and of one after this many notes, or
local TILES_A_TICK = 4000   -- this many tiles noted, in one tick
local TILES_PER_UNIT = 16   -- budget.lua's price for tiles read
local SHARE = 0.5

local specs = {}  -- effect id -> {t, c, d, s, r} or false; from the id alone
local function spec_of(id)
  local spec = specs[id]
  if spec == nil then
    local what, side, r = string.match(id, "^zenith%-blast/([tcd]+)/([s%-])/(%d+)$")
    spec = what and { t = what:find("t", 1, true) ~= nil, c = what:find("c", 1, true) ~= nil,
      d = what:find("d", 1, true) ~= nil, s = side == "s", r = tonumber(r) / 100 } or false
    specs[id] = spec
  end
  return spec
end

local function place_of(event, spec)
  local function of(position, entity)
    if position then
      return position
    end
    return entity and entity.valid and entity.position or nil
  end
  local target = of(event.target_position, event.target_entity)
  local source = of(event.source_position, event.source_entity)
  if spec.s then
    return source or target
  end
  return target or source
end

local function square(x, y, r)
  return math.floor(x - r), math.floor(y - r), math.ceil(x + r), math.ceil(y + r)
end

-- The square's tile names, row by row (names are kept once in Lua, so comparing them is cheap).
local function tiles_in(surface, x1, y1, x2, y2)
  local out, n = {}, 0
  local get = surface.get_tile
  for y = y1, y2 - 1 do
    for x = x1, x2 - 1 do
      n = n + 1
      local tile = get(x, y)
      out[n] = tile.valid and tile.name or "" -- (none where no chunk is: at the map's edge, or deleted)
    end
  end
  return out
end

-- One number for the decoratives in the square: which, where and how many.
local function decoratives_sum(surface, x1, y1, x2, y2)
  local ok, found = pcall(surface.find_decoratives_filtered, { area = { { x1, y1 }, { x2, y2 } } })
  local sum = 0
  for _, d in pairs(ok and found or {}) do
    local p = d.position
    sum = (sum + (registry.decorative_id(d.decorative.name) * 7919 + (p.x - x1) * 613 + (p.y - y1) * 97 + 1) * d.amount) % 2147483647
  end
  return sum
end

local function entities_in(surface, x1, y1, x2, y2)
  return surface.count_entities_filtered({ area = { { x1, y1 }, { x2, y2 } }, type = registry.excluded_types(), invert = true })
end

local function each_chunk(x1, y1, x2, y2, fn)
  for cy = math.floor(y1 / CHUNK), math.floor((y2 - 1) / CHUNK) do
    for cx = math.floor(x1 / CHUNK), math.floor((x2 - 1) / CHUNK) do
      fn(cx, cy)
    end
  end
end

-- The chunks of a square are out of date: counted, and those the client has sent again whole.
local function whole(surface, x1, y1, x2, y2)
  each_chunk(x1, y1, x2, y2, function(cx, cy)
    world.bump(surface.index, { x = cx * CHUNK + 16, y = cy * CHUNK + 16 }, nil, true)
    world.resend_chunk(surface, cx, cy)
  end)
end

local function watched(surface, x1, y1, x2, y2)
  local any = false
  each_chunk(x1, y1, x2, y2, function(cx, cy)
    any = any or world.is_subscribed(surface, { x = cx * CHUNK + 16, y = cy * CHUNK + 16 })
  end)
  return any
end

-- The ground of one event, read once however many clients it is served to (one after another, in the event itself): the
-- decoratives' sum, and with `tiles` the names and the entities' count. Kept for that event alone, and filled from the game
-- in it, so a peer that has just joined has the same.
local noted = {}
local function note_of(event, surface, x1, y1, x2, y2, tiles)
  if noted.event ~= event then
    noted = { event = event, ds = decoratives_sum(surface, x1, y1, x2, y2) }
  end
  if tiles and not noted.t then
    noted.t, noted.n = tiles_in(surface, x1, y1, x2, y2), entities_in(surface, x1, y1, x2, y2)
  end
  return noted
end

function M.waiting()
  local q = storage.f3d and storage.f3d.blasts
  return q and #q or 0
end

-- on_script_trigger_effect: a marked trigger is about to do its work.
function M.on_effect(event)
  local id = event.effect_id
  local spec = type(id) == "string" and spec_of(id)
  if not spec or not perf.on("blast_ground") then
    return
  end
  local s = storage.f3d
  local surface = s and game.get_surface(event.surface_index)
  local at = surface and place_of(event, spec)
  if not at then
    return
  end
  local x, y = at.x or at[1], at.y or at[2]
  local r = spec.r
  if spec.c or spec.t then
    -- (Tiles laid over a cliff take it away too.)
    -- As far beyond as cliff explosives are looked at, and a little: a crater's cliff reaches 5.5 tiles from its place.
    watch_cliffs(surface, { x = x, y = y }, r + 6)
  end
  if not (spec.t or spec.d) then
    return
  end
  local x1, y1, x2, y2 = square(x, y, r + MARGIN)
  if not (s.client and watched(surface, x1, y1, x2, y2)) then
    -- Nobody looks: the chunks a kept copy may be of are out of date, where there was anything to change.
    local found = spec.t
    if not found then
      local ok, l = pcall(surface.find_decoratives_filtered, { area = { { x1, y1 }, { x2, y2 } } })
      found = ok and #l > 0
    end
    if found then
      each_chunk(x1, y1, x2, y2, function(cx, cy)
        world.bump(surface.index, { x = cx * CHUNK + 16, y = cy * CHUNK + 16 }, nil, true)
      end)
      if spec.t then
        local chunks = {}
        each_chunk(x1, y1, x2, y2, function(cx, cy)
          chunks[#chunks + 1] = { cx, cy }
        end)
        world.shores.chunks(surface, chunks, event) -- (the client asks for them anew once the blast is over)
      end
    end
    return
  end
  local q = s.blasts
  if not q then
    q = {}
    s.blasts = q
  end
  local tick = game.tick
  if s.blast_tick ~= tick then
    s.blast_tick, s.blast_notes, s.blast_tiles = tick, 0, 0
  end
  local size = spec.t and (x2 - x1) * (y2 - y1) or 0
  if r > MAX_NOTED or #q >= MAX_WAITING or s.blast_notes >= NOTES_A_TICK or s.blast_tiles + size > TILES_A_TICK then
    -- (Next tick, once it is done: a chunk already read this tick would be the one before the blast.)
    s.blast_whole = s.blast_whole or {}
    each_chunk(x1, y1, x2, y2, function(cx, cy)
      local k = surface.index .. ":" .. cx .. "," .. cy
      local was = s.blast_whole[k]
      s.blast_whole[k] = { surface.index, cx, cy, tick, spec.t or was and was[5] or nil }
    end)
    return
  end
  s.blast_notes, s.blast_tiles = s.blast_notes + 1, s.blast_tiles + size
  local note = note_of(event, surface, x1, y1, x2, y2, spec.t)
  if not spec.t and note.ds == 0 then
    return -- nothing grows there: nothing to clear
  end
  q[#q + 1] = { si = surface.index, x1 = x1, y1 = y1, x2 = x2, y2 = y2, tk = tick, ds = note.ds, t = note.t, n = note.n }
end

local function price(b)
  local tiles = (b.x2 - b.x1) * (b.y2 - b.y1)
  return 2 + math.ceil((b.t and tiles * 2 or tiles / 4) / TILES_PER_UNIT)
end

local function compare(b)
  local surface = game.get_surface(b.si)
  if not (surface and surface.valid) then
    return
  end
  if b.t then
    local now = tiles_in(surface, b.x1, b.y1, b.x2, b.y2)
    local w, changed, ground = b.x2 - b.x1, {}, {}
    for i, name in ipairs(now) do
      if name ~= b.t[i] and name ~= "" and b.t[i] ~= "" then -- (a chunk made meanwhile is sent whole)
        -- (`old`: so a platform's chunk isn't sent whole as well, world.lua s.hull.)
        local p = { x = b.x1 + (i - 1) % w, y = b.y1 + math.floor((i - 1) / w), old = b.t[i] }
        changed[#changed + 1] = p
        ground[#ground + 1] = { p.x, p.y, b.t[i], name }
      end
    end
    if #changed > 0 then
      world.tiles_changed(surface, changed)
      world.shores.tiles(surface, ground)
      -- What stood there went with its ground (lava, water): no event tells of that either.
      if entities_in(surface, b.x1, b.y1, b.x2, b.y2) ~= b.n then
        whole(surface, b.x1, b.y1, b.x2, b.y2)
        return
      end
    end
  end
  if decoratives_sum(surface, b.x1, b.y1, b.x2, b.y2) ~= b.ds then
    each_chunk(b.x1, b.y1, b.x2, b.y2, function(cx, cy)
      local at = { x = cx * CHUNK + 16, y = cy * CHUNK + 16 }
      world.bump(b.si, at, nil, true)
      world.decoratives_changed(surface, at)
    end)
  end
end

-- From tracker.tick, before anything reads this tick's deltas.
function M.tick()
  local s = storage.f3d
  local tick = game.tick
  if s.blast_whole then
    local rest
    local remade = {} -- surface index -> the chunks whose tiles may be others
    local list = s.blast_whole
    s.blast_whole = nil
    for k, c in pairs(list) do
      if c[4] < tick then
        local surface = game.get_surface(c[1])
        if surface and surface.valid then
          world.bump(c[1], { x = c[2] * CHUNK + 16, y = c[3] * CHUNK + 16 }, nil, true)
          world.resend_chunk(surface, c[2], c[3])
          if c[5] then
            remade[c[1]] = remade[c[1]] or {}
            table.insert(remade[c[1]], { c[2], c[3] })
          end
        end
      else
        rest = rest or {}
        rest[k] = c
      end
    end
    s.blast_whole = rest
    for si, chunks in pairs(remade) do
      world.shores.chunks(game.get_surface(si), chunks)
    end
  end
  local q = s.blasts
  if not q or #q == 0 then
    return
  end
  local tp = profile.start()
  -- Taken off the list before any is compared: one that failed would come again every tick, and stop the rest with it.
  local now, rest = {}, {}
  for i, b in ipairs(q) do
    if #rest == 0 and b.tk < tick and (i == 1 or budget.can(price(b), "events", SHARE)) then
      budget.spend(price(b), "events")
      now[#now + 1] = b
    else
      rest[#rest + 1] = b
    end
  end
  s.blasts = rest
  for _, b in ipairs(now) do
    compare(b)
  end
  profile.stop("tracker.blasts", tp)
end

return M
