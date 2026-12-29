-- Smoke from Factorio's own prototypes: where a machine's smoke comes out, how often, its colour, size, life
-- and rise (the energy source's or generator's `smoke` and the trivial-smoke it names), and the standing effects
-- of things that don't work at all (`stateless_visualisation`: the pool and smoke of an oil field, a geyser's
-- gas, a chimney's smoke, the little fires beside lava). The runtime API has readers for a part of the first and
-- none for the second, so the data stage (data-final-fixes.lua) lists them in a `mod-data` prototype,
-- "zenith-smoke". The handshake sends it as `smk` (session.lua, after `steps`) to a client whose hello says
-- `smk` 1, in parts; and every two seconds the load of the generators near the player, which their smoke
-- follows, and the wind, when they changed.
--
-- Every number is a whole one: tiles, scales and colours x 1000, speeds (tiles a tick) x 100000. An odd shape in a
-- mod's prototype costs that prototype, never the list.

-- scripts/transport.lua and world.lua, given by session.lua: this file is read by the data stage too, which has neither.
local transport, world, rate, budget, teams

local M = {}

M.NAME = "zenith-smoke"

function M.use(transport_module, world_module, rate_module, budget_module, teams_module)
  transport, world, rate, budget, teams = transport_module, world_module, rate_module, budget_module, teams_module
end

-- Entries a part holds at most, counted by the bytes they take (about): under the smallest f3d-bytes-per-tick (4096).
M.PART_BYTES = 3000
-- Generators whose load is read at a time, and how often.
M.LOAD_LIMIT = 48
M.LOAD_TICKS = 120
M.LOAD_RADIUS = 64
M.LOADS_PER_UNIT = 6 -- generators read for one work unit
-- Whether decoratives are sent whose effect is their whole picture, neither smoke nor glow: Aquilo's floating icebergs.
-- The client has no way to draw those yet: they lie in the water, up to 2.4 tiles of them south of their place, so they
-- need cards that lie flat (`g` 1) at the water's height, and their eleven pictures are 78 MB in video memory.
M.DECORATIVE_PICTURES = false

local floor = math.floor

local function whole(v, by)
  return type(v) == "number" and v == v and v < 1e9 and v > -1e9 and floor(v * by + 0.5) or 0
end

local function k(v, default)
  return whole(type(v) == "number" and v or default or 0, 1000)
end

local function vec(v)
  if type(v) ~= "table" then
    return nil
  end
  local x, y = v.x or v[1], v.y or v[2]
  if type(x) == "number" and type(y) == "number" then
    return x, y
  end
  return nil
end

-- A colour as {r, g, b, a} x 1000; values over 1 are out of 255 (as Factorio reads them).
local function color(c, r, g, b, a)
  if type(c) ~= "table" then
    return r, g, b, a
  end
  local cr, cg, cb, ca = c.r or c[1] or 0, c.g or c[2] or 0, c.b or c[3] or 0, c.a or c[4]
  local by = 1000
  if cr > 1 or cg > 1 or cb > 1 or (ca or 0) > 1 then
    by, ca = 1000 / 255, ca or 255
  end
  return whole(cr, by), whole(cg, by), whole(cb, by), whole(ca or 1, by)
end

-- "__base__/graphics/x.png" -> "base/graphics/x.png", nil for anything else.
local function path_of(file)
  if type(file) ~= "string" then
    return nil
  end
  local mod, path = string.match(file, "^__([^/]+)__/(.+)$") -- (a mod's name may have spaces)
  return mod and (mod .. "/" .. path) or nil
end

-- One layer of an animation: {file, width, height, frames, frames a line, frames a tick x 1000, scale, shift x and y,
-- r, g, b, a, 1 when it is drawn as a glow, x, y in the file}; nil for a shadow or a shape not read here (stripes,
-- several files).
local function layer(a)
  local file = path_of(a.filename)
  if not file or a.draw_as_shadow then
    return nil
  end
  local size = a.size
  local w = a.width or (type(size) == "table" and size[1] or size)
  local h = a.height or (type(size) == "table" and size[2] or size)
  if type(w) ~= "number" or type(h) ~= "number" or w < 1 or h < 1 then
    return nil
  end
  local frames = type(a.frame_count) == "number" and a.frame_count or 1
  local line = type(a.line_length) == "number" and a.line_length > 0 and a.line_length or frames
  local sx, sy = vec(a.shift)
  local r, g, b, al = color(a.tint, 1000, 1000, 1000, 1000)
  return { file, w, h, frames, line, k(a.animation_speed, 1), k(a.scale, 1), k(sx), k(sy), r, g, b, al,
    a.draw_as_glow and 1 or 0, floor(a.x or 0), floor(a.y or 0) }
end

local function add_layers(a, out, add, depth)
  if type(a) ~= "table" or depth > 4 then
    return out
  end
  if type(a.layers) == "table" then
    for _, l in ipairs(a.layers) do
      add_layers(l, out, add, depth + 1)
    end
  elseif a.filename then
    local rec = layer(a)
    if rec then
      out[#out + 1] = add(rec)
    end
  end
  return out
end

-- An AnimationVariations as a list of variations, each a list of layers' places in the list.
local function variations(anim, add)
  local out = {}
  if type(anim) ~= "table" then
    return out
  end
  local function one(a)
    local got = add_layers(a, {}, add, 0)
    if #got > 0 then
      out[#out + 1] = got
    end
  end
  if type(anim.sheet) == "table" then
    one(anim.sheet)
  elseif anim.filename or anim.layers then
    one(anim)
  else
    for _, a in ipairs(anim) do
      one(a)
    end
  end
  return out
end

-- A RangedValue: a number or {from, to}.
local function range(v, by, from, to)
  if type(v) == "number" then
    return whole(v, by), whole(v, by)
  end
  if type(v) == "table" then
    local a = type(v[1]) == "number" and v[1] or 0
    return whole(a, by), whole(type(v[2]) == "number" and v[2] or a, by)
  end
  return whole(from or 0, by), whole(to or from or 0, by)
end

local function any(...)
  for i = 1, select("#", ...) do
    if select(i, ...) ~= 0 then
      return true
    end
  end
  return false
end

-- One StatelessVisualisation: only what differs from the defaults is written (docs/PROTOCOL.md `smk`). nil when it
-- shows nothing that moves (a picture that is part of the building).
local function visual(v, add, depth)
  if type(v) ~= "table" or depth > 3 then
    return nil
  end
  local out = {}
  local vs = variations(v.animation, add)
  if #vs > 0 then
    out.a = vs
  end
  local lo = v.count or v.min_count or 1
  local hi = v.count or v.max_count or lo
  if lo ~= 1 or hi ~= 1 then
    out.n = { floor(lo), floor(hi) }
  end
  local x0, x1 = range(v.offset_x, 1000)
  local y0, y1 = range(v.offset_y, 1000)
  local z0, z1 = range(v.offset_z, 1000)
  if any(x0, x1, y0, y1, z0, z1) then
    out.o = { x0, x1, y0, y1, z0, z1 }
  end
  local s0, s1 = range(v.scale, 1000, 1)
  if s0 ~= 1000 or s1 ~= 1000 then
    out.s = { s0, s1 }
  end
  if type(v.period) == "number" and v.period > 0 then
    out.p = floor(v.period)
    out.po = whole(v.particle_tick_offset, 1000)
  end
  if type(v.probability) == "number" and v.probability < 1 then
    out.pr = k(v.probability)
  end
  local b, e = k(v.begin_scale, 1), k(v.end_scale, 1)
  if b ~= 1000 or e ~= 1000 then
    out.be = { b, e, k(v.spread_progress_duration, 1) }
  end
  local fi, fo = k(v.fade_in_progress_duration), k(v.fade_out_progress_duration)
  if any(fi, fo) then
    out.f = { fi, fo }
  end
  local a0, a1 = range(v.speed_x, 100000)
  local b0, b1 = range(v.speed_y, 100000)
  local c0, c1 = range(v.speed_z, 100000)
  if any(a0, a1, b0, b1, c0, c1) then
    out.v = { a0, a1, b0, b1, c0, c1 }
    out.d = { k(v.movement_slowdown_factor_x, 1), k(v.movement_slowdown_factor_y, 1), k(v.movement_slowdown_factor_z, 1) }
  end
  if v.affected_by_wind then
    out.w = 1
  end
  -- Lies on the ground, under what stands on it.
  local rl = v.render_layer
  if rl == "decorative" or rl == "decals" or rl == "floor" or rl == "resource" or (type(rl) == "string" and rl:find("^ground")) then
    out.g = 1
  end
  if type(v.positions) == "table" then
    local ps = {}
    for _, p in ipairs(v.positions) do
      local x, y = vec(p)
      if x then
        ps[#ps + 1], ps[#ps + 2] = k(x), k(y)
      end
    end
    if #ps > 0 then
      out.ps = ps
    end
  end
  local nested = v.nested_visualisations
  if type(nested) == "table" then
    local list = nested[1] and nested or { nested }
    for _, n in ipairs(list) do
      local got = visual(n, add, depth + 1)
      if got then
        out.u = out.u or {}
        out.u[#out.u + 1] = got
      end
    end
  end
  if not out.a and not out.u then
    return nil
  end
  return out
end

-- Whether a visualisation shows anything that moves; a still picture (Fulgora's ruined lightning rod) is part of
-- the thing's own picture, which the client has as a model.
local function moves(v, anims)
  if v.v or v.p then
    return true
  end
  for _, layers in ipairs(v.a or {}) do
    for _, i in ipairs(layers) do
      if anims[i][4] > 1 then
        return true
      end
    end
  end
  for _, n in ipairs(v.u or {}) do
    if moves(n, anims) then
      return true
    end
  end
  return false
end

-- Whether a visualisation is smoke or fire, not a thing's own picture.
local function smoke_or_glow(v)
  if v.render_layer == "smoke" or v.nested_visualisations then
    return true
  end
  local function glows(t, depth)
    if type(t) ~= "table" or depth > 4 then
      return false
    end
    if t.draw_as_glow then
      return true
    end
    for _, x in pairs(t) do
      if glows(x, depth + 1) then
        return true
      end
    end
    return false
  end
  return glows(v.animation, 0)
end

-- A SmokeSource's place for a direction (0 north to 3 west), as its prototype says: its own, else `position` turned.
local function place(src, dir, two_ways)
  local own = ({ "north_position", "east_position", "south_position", "west_position" })[dir + 1]
  local x, y = vec(src[own])
  if x then
    return x, y
  end
  if two_ways and dir >= 2 then
    return place(src, dir - 2) -- a generator is drawn the same both ways along
  end
  x, y = vec(src.position)
  if not x then
    return 0, 0
  end
  if dir == 1 then
    return -y, x
  elseif dir == 2 then
    return -x, -y
  elseif dir == 3 then
    return y, -x
  end
  return x, y
end

-- The SmokeSources of an entity's prototype: a generator's own, else its energy source's (or burner's).
local function sources_of(p)
  for _, s in ipairs({ p.smoke or false, type(p.burner) == "table" and p.burner.smoke or false,
    type(p.energy_source) == "table" and p.energy_source.smoke or false }) do
    if type(s) == "table" then
      return s[1] and s or { s }
    end
  end
  return nil
end

-- Vehicles and what flies or burns smoke in ways of their own (exhaust, projectiles, fires).
local NOT_MACHINES = { car = true, ["spider-vehicle"] = true, locomotive = true, character = true, projectile = true, fire = true,
  explosion = true, ["trivial-smoke"] = true, ["particle-source"] = true, ["artillery-projectile"] = true, stream = true,
  ["construction-robot"] = true, ["logistic-robot"] = true, ["combat-robot"] = true, corpse = true, ["segment"] = true,
  ["segmented-unit"] = true, unit = true }

-- Machines whose smoke is a picture of their own (a working_visualisation: the chemical plant's), not a source.
local function smoke_picture(p)
  local set = p.graphics_set
  local list = type(set) == "table" and set.working_visualisations or p.working_visualisations
  if type(list) ~= "table" then
    return false
  end
  local function look(t, depth)
    if type(t) ~= "table" or depth > 5 then
      return false
    end
    if type(t.filename) == "string" then
      return t.filename:find("smoke", 1, true) ~= nil
    end
    for _, v in pairs(t) do
      if look(v, depth + 1) then
        return true
      end
    end
    return false
  end
  return look(list, 0)
end

-- Factorio's own data mods: what their machines show at work the client draws in ways of its own.
local OWN = { base = true, core = true, ["space-age"] = true, quality = true, ["elevated-rails"] = true,
  recycler = true }

-- A mod machine's working picture without what isn't fire or smoke: the layers that glow or whose file says smoke, of
-- a mod's own files, moving. Its light layers and shadows are left out. nil without any.
local function fire_or_smoke(a, smoke_layer, depth)
  if type(a) ~= "table" or depth > 4 then
    return nil
  end
  if type(a.layers) == "table" then
    local out = {}
    for _, l in ipairs(a.layers) do
      local got = fire_or_smoke(l, smoke_layer, depth + 1)
      if got then
        out[#out + 1] = got
      end
    end
    return #out > 0 and { layers = out } or nil
  end
  local file = a.filename
  if type(file) ~= "string" or a.draw_as_light or a.draw_as_shadow or OWN[file:match("^__([^/]+)__/") or ""] then
    return nil
  end
  if not (a.draw_as_glow or smoke_layer or file:lower():match("smoke[^/]*$")) then
    return nil
  end
  return (type(a.frame_count) == "number" and a.frame_count > 1) and a or nil
end

-- The fire and smoke a machine of a mod shows while it works (graphics_set.working_visualisations): one
-- visualisation each, as `standing` has them, only its place in the list. A flare stack's flame and smoke. Not what
-- is always drawn (part of the picture) or takes the recipe's or status's colour.
local function working_of(p)
  local set = p.graphics_set
  local list = type(set) == "table" and set.working_visualisations or p.working_visualisations
  local out = {}
  for _, v in ipairs(type(list) == "table" and list or {}) do
    if type(v) == "table" and not (v.always_draw or v.apply_tint or v.apply_recipe_tint or v.draw_as_light) then
      local anim = fire_or_smoke(v.north_animation or v.animation, v.render_layer == "smoke", 0)
      if anim then
        out[#out + 1] = { animation = anim }
      end
    end
  end
  return out
end

-- The data stage's mod-data prototype.
function M.prototype(raw)
  local anims, by_key = {}, {}
  local function add(rec)
    local key = table.concat(rec, "|")
    if not by_key[key] then
      anims[#anims + 1] = rec
      by_key[key] = #anims
    end
    return by_key[key]
  end

  local smokes, smoke_at = {}, {}
  local function smoke_of(name)
    local p = type(name) == "string" and (raw["trivial-smoke"] or {})[name]
    if not p then
      return nil
    end
    if not smoke_at[name] then
      local layers = add_layers(p.animation, {}, add, 0)
      local r, g, b, a = color(p.color, 375, 375, 375, 375)
      smokes[#smokes + 1] = { floor(p.duration or 0), floor(p.fade_in_duration or 0), floor(p.fade_away_duration or 0),
        floor(p.spread_duration or 0), k(p.start_scale, 1), k(p.end_scale, 1), r, g, b, a,
        p.affected_by_wind == false and 0 or 1, k(p.movement_slow_down_factor, 0.995), layers[1] or 0, p.glow_animation and 1 or 0 }
      smoke_at[name] = #smokes
    end
    return smoke_at[name]
  end

  local entities, pictures, standing, decor, working = {}, {}, {}, {}, {}
  local visuals, vis_at = {}, {}
  -- A stateless_visualisation(s) or one variation of them: the places in `visuals` of what moves.
  local function visuals_of(sv, own_pictures)
    local out = {}
    if type(sv) ~= "table" then
      return out
    end
    if vis_at[sv] then
      return vis_at[sv]
    end
    for _, v in ipairs(sv[1] and sv or { sv }) do
      local got = type(v) == "table" and (own_pictures or smoke_or_glow(v)) and visual(v, add, 0)
      if got and moves(got, anims) then
        visuals[#visuals + 1] = got
        out[#out + 1] = #visuals
      end
    end
    vis_at[sv] = out
    return out
  end
  local function standing_of(p, own_pictures)
    local list = {}
    if type(p.stateless_visualisation_variations) == "table" then
      for i, sv in ipairs(p.stateless_visualisation_variations) do
        list[i] = visuals_of(sv, own_pictures)
      end
    elseif type(p.stateless_visualisation) == "table" then
      list[1] = visuals_of(p.stateless_visualisation, own_pictures)
    end
    for _, l in ipairs(list) do
      if #l > 0 then
        return list
      end
    end
    return nil
  end

  local types = {}
  for t, protos in pairs(raw) do
    if type(protos) == "table" and not NOT_MACHINES[t] then
      types[#types + 1] = t
    end
  end
  table.sort(types)
  for _, t in ipairs(types) do
    local names = {}
    for name in pairs(raw[t]) do
      names[#names + 1] = name
    end
    table.sort(names)
    for _, name in ipairs(names) do
      local p = raw[t][name]
      pcall(function()
        if type(p) ~= "table" or type(p.type) ~= "string" then
          return
        end
        if t == "optimized-decorative" then
          decor[name] = standing_of(p, M.DECORATIVE_PICTURES)
          return
        end
        if not (p.collision_box or p.selection_box or p.energy_source or p.burner) then
          return
        end
        local srcs = sources_of(p)
        if srcs then
          local list = {}
          for _, src in ipairs(srcs) do
            local s = type(src) == "table" and smoke_of(src.name)
            if s and type(src.frequency) == "number" and src.frequency > 0 then
              local rec = { s, k(src.frequency) }
              for dir = 0, 3 do
                local x, y = place(src, dir, t == "generator" or t == "burner-generator")
                rec[#rec + 1], rec[#rec + 2] = k(x), k(y)
              end
              local dx, dy = vec(src.deviation)
              rec[11], rec[12], rec[13] = k(dx), k(dy), k(src.height)
              rec[14], rec[15] = whole(src.starting_vertical_speed, 100000), whole(src.starting_vertical_speed_deviation, 100000)
              rec[16] = k(src.vertical_speed_slowdown, 0.965)
              list[#list + 1] = rec
            end
          end
          if #list > 0 then
            entities[name] = list
          end
        end
        if smoke_picture(p) then
          pictures[name] = 1
        end
        local at_work = {}
        for _, v in ipairs(working_of(p)) do
          local got = visual(v, add, 0)
          if got then
            visuals[#visuals + 1] = got
            at_work[#at_work + 1] = #visuals
          end
        end
        if #at_work > 0 then
          working[name] = at_work
        end
        local st = standing_of(p, true)
        if st then
          standing[name] = { st, p.draw_stateless_visualisation_under_building == false and 1 or 0 }
        end
      end)
    end
  end
  return { type = "mod-data", name = M.NAME, data_type = M.NAME, data = {
    an = anims, sm = smokes, vs = visuals, entity = entities, picture = pictures, standing = standing, decor = decor,
    working = working } }
end

-- About how many bytes a value takes as JSON.
local function bytes_of(v)
  local t = type(v)
  if t == "table" then
    local n = 2
    for key, x in pairs(v) do
      n = n + bytes_of(x) + 1 + (type(key) == "string" and #key + 3 or 0)
    end
    return n
  elseif t == "string" then
    return #v + 2
  end
  return #tostring(v)
end

local function by_id(src, id_of, make)
  local out = {}
  for name, v in pairs(src or {}) do
    local id = id_of(name)
    if id and id > 0 then
      out[#out + 1] = make(id, v)
    end
  end
  table.sort(out, function(a, b) return a[1] < b[1] end)
  return out
end

-- The list's parts, once a load; false without a list (its data stage failed). A cache of prototype data only.
local parts_cache

local function build(registry)
  local ok, data = pcall(function() return prototypes.mod_data[M.NAME] end)
  if not ok or not data then
    return false
  end
  local function get(key)
    local good, v = pcall(function() return data.get(key) end)
    return good and v or nil
  end
  local lists = { an = get("an"), sm = get("sm"), vs = get("vs") }
  if not lists.an or not lists.sm then
    return false
  end
  lists.e = by_id(get("entity"), registry.entity_id, function(id, v) return { id, v } end)
  lists.wp = by_id(get("picture"), registry.entity_id, function(id) return { id } end)
  lists.v = by_id(get("standing"), registry.entity_id, function(id, v) return { id, v[1], v[2] } end)
  lists.dv = by_id(get("decor"), registry.decorative_id, function(id, v) return { id, v } end)
  lists.wk = by_id(get("working"), registry.entity_id, function(id, v) return { id, v } end)
  local parts, part, size = {}, {}, 0
  for _, key in ipairs({ "an", "sm", "vs", "e", "wp", "v", "dv", "wk" }) do
    for _, rec in ipairs(lists[key] or {}) do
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

-- Makes the parts once a load, ahead of the first client (control.lua's warm-up).
function M.warm(registry)
  if parts_cache == nil then
    parts_cache = build(registry)
  end
end

-- The messages to send, new tables each time (the outbox numbers them): [] without a list.
function M.messages(registry)
  M.warm(registry)
  local out = {}
  for i, p in ipairs(parts_cache or {}) do
    local msg = { t = "smk", part = i, parts = #parts_cache }
    for key, v in pairs(p) do
      msg[key] = v
    end
    out[#out + 1] = msg
  end
  return out
end

-- The handshake: the whole list again, for a client that knows it.
function M.send(registry)
  local s = storage.f3d
  s.smk_ld, s.smk_w, s.smk_all = nil, nil, nil
  if not (s.client and s.client.smk) then
    return
  end
  for _, msg in ipairs(M.messages(registry)) do
    transport.send_reliable(msg)
  end
end

-- The client lost messages for good (session.lua's resync): with the next look every load and the wind are told, as a
-- whole list (`all`), since a lost "gone" or a wind that doesn't turn would never be told again.
function M.again()
  local s = storage.f3d
  if s and s.client and s.client.smk then
    s.smk_ld, s.smk_w, s.smk_all = nil, nil, true
  end
end

-- (Not burner generators: 2.1 tells a generator's energy only for the type `generator`. The client takes them as at full load.)
local GENERATORS = { "generator" }

-- A generator's share of its most, in hundredths.
local function load_of(e)
  local most = e.prototype.get_max_power_output(e.quality)
  if not most or most <= 0 then
    return 0
  end
  return math.max(0, math.min(100, floor(e.energy_generated_last_tick / most * 100 + 0.5)))
end

-- Every two seconds (rate.lua `ld`): the load of generators near the player whose load changed by a twentieth (or began or ended),
-- those that are gone or no longer near (-1), and the wind when it turned or changed. A generator's second byte in `mst`
-- (machine_state.lua) doesn't replace it: that one is in quarters and never under one, how fast the engine turns, and an
-- engine at a tenth of its load would smoke as at a quarter.
function M.tick()
  local s = storage.f3d
  if not (s.client and s.client.smk and s.focus) or not rate.due("ld", M.LOAD_TICKS) then
    return
  end
  local surface = world.surface()
  local r = math.max(32, math.min(M.LOAD_RADIUS, s.focus.r or 32))
  local x, y = s.focus.x, s.focus.y
  local ok, found = pcall(surface.find_entities_filtered, { type = GENERATORS, area = { { x - r, y - r }, { x + r, y + r } }, limit = M.LOAD_LIMIT })
  budget.spend(3 + (ok and math.ceil(#found / M.LOADS_PER_UNIT) or 0), "smoke")
  local had, now, l = s.smk_ld or {}, {}, {}
  if ok and found then
    -- (Not another team's out of sight, nor one on ground nobody explored. The exact answer: smk_ld is in storage.)
    for _, e in ipairs(teams.without(found, teams.filter(nil, r))) do
      local u = e.unit_number
      local good, pct = pcall(load_of, e)
      if good and u then
        local was = had[u]
        if was == nil or math.abs(was - pct) >= 5 or (was == 0) ~= (pct == 0) then
          l[#l + 1], l[#l + 2] = u, pct
          now[u] = pct
        else
          now[u] = was
        end
      end
    end
  end
  for u in pairs(had) do
    if now[u] == nil then
      l[#l + 1], l[#l + 2] = u, -1
    end
  end
  s.smk_ld = now
  local msg
  if #l > 0 or s.smk_all then
    msg = { t = "smk", ld = l, all = s.smk_all and 1 or nil }
    s.smk_all = nil
  end
  local wo, ws = whole(surface.wind_orientation, 1000) % 1000, whole(surface.wind_speed, 100000)
  local w = s.smk_w
  local turned = w and math.abs(w[1] - wo) or 1000
  if turned > 500 and w then
    turned = 1000 - turned
  end
  if not w or turned >= 10 or math.abs(w[2] - ws) >= 100 then
    s.smk_w = { wo, ws }
    msg = msg or { t = "smk" }
    msg.w = { wo, ws }
  end
  if msg then
    transport.send_reliable(msg)
  end
end

return M
