-- Data stage only (data-final-fixes.lua): lists every prototype's graphics as file names and
-- numbers, for the client to read from the mods' own files (docs/MOD-GRAPHICS-PLAN.md). The runtime
-- API gives no icon or sprite paths, so this is the only place the bridge can learn them.
--
-- The list goes into a `mod-data` prototype ("zenith-graphics"), already written as JSON text in
-- parts of at most PART_BYTES, so the runtime only sends them (transport.send_text):
--   data.fp   fingerprint of the whole list and its format (two 32-bit polynomial hashes, hex):
--             the client keeps a copy per fingerprint, so a new FORMAT makes it fetch the list again
--   data.n    how many parts
--   data.b    bytes in all
--   data.p<i> part i: a JSON object {"icons": {kind: {name: layers}}, "tiles": {name: rec},
--             "decor": {name: rec}, "ents": {name: rec}, "looks": {kind: {name: value}}}; every name is in
--             one part only
--
-- Formats (docs/PROTOCOL.md, `gfx`):
--   icon layers  [[file, icon_size, tint or null, scale or null, shift or null], ...] as
--                res://data/icons.json, file as "__mod__/path"
--   tile         {"main": [[file, count, size, x, y, line_length, probability, weights or null, scale]],
--                 "mat": [file, count, scale], "layer": n, "group": layer_group, "water": 0/1,
--                 "map": [r, g, b] (0-1), "fx": the tile effect's picture when it is a
--                 wetland-water shader, "tint": [r, g, b] (0-1) over its pictures, "liq": how the game's
--                 water shader colours it, [r, g, b, a (0-1), dark threshold], "bank": its edge at water,
--                 [the transition's picture, 1 when it slopes into the water ("short" sides), else 0]}
--   decorative   {"layer": render_layer, "box": [x1, y1, x2, y2], "pics": [[file, x, y, w, h,
--                 scale, shift x, shift y, tint?], ...], "more": [the same, ...]} as
--                 res://data/decoratives.json: tint [r, g, b, a, 1 blended as an overlay or 0
--                 multiplied]; "more" the pictures after the first MAX_PICS, always there (a client
--                 before it puts all of "pics" side by side in one texture)
--   sprite       [[file, x, y, w, h, scale, shift x, shift y], ...]: a `sprite` prototype's layers,
--                bottom first (mods' GUI pictures: SpritePath "se-..." on a button)
--   looks        facts for drawing that are no pictures (M.looks)
--
-- Nothing here runs at runtime, and it reads only data.raw: the same on every peer.

local M = {}

-- 2: sprites; 3: entities' integration patches, always-drawn visualisations, folded turrets, glow layers; 4: entities' wire
-- points, status lamps and combinator symbols, `looks`, shortcuts' icons
M.FORMAT = 4
M.NAME = "zenith-graphics"
local PART_BYTES = 30000
local MAX_PICS = 8
local MAX_ALL_PICS = 64  -- a decorative's pictures, "more" included
local NULL = setmetatable({}, { __tostring = function() return "null" end })
M.NULL = NULL

---------------------------------------------------------------------------------------------
-- JSON, with sorted keys so the text (and the fingerprint) is the same whatever pairs() does.

local function is_array(t)
  if t == NULL then
    return false
  end
  local n = #t
  if n == 0 then
    return rawget(t, "__array") ~= nil  -- (the mark itself is a key, so next(t) is never nil)
  end
  for k in pairs(t) do
    if type(k) ~= "number" or k < 1 or k > n or k % 1 ~= 0 then
      return false
    end
  end
  return true
end

local function num(v)
  if v ~= v or v == math.huge or v == -math.huge then
    return "0"
  end
  if v % 1 == 0 and math.abs(v) < 1e15 then
    return string.format("%d", v)
  end
  local s = string.format("%.5g", v)
  if s == "-0" then
    return "0"
  end
  return s
end

local ESCAPES = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function str(s)
  return '"' .. s:gsub('[%c"\\]', function(c)
    return ESCAPES[c] or string.format("\\u%04x", c:byte())
  end) .. '"'
end

local encode

local function sorted_keys(t)
  local keys = {}
  for k in pairs(t) do
    keys[#keys + 1] = tostring(k)
  end
  table.sort(keys)
  return keys
end

encode = function(v)
  local tv = type(v)
  if v == NULL or v == nil then
    return "null"
  elseif tv == "number" then
    return num(v)
  elseif tv == "string" then
    return str(v)
  elseif tv == "boolean" then
    return v and "true" or "false"
  elseif tv == "table" then
    if is_array(v) then
      local out = {}
      for i = 1, #v do
        out[i] = encode(v[i])
      end
      return "[" .. table.concat(out, ",") .. "]"
    end
    local out = {}
    for _, k in ipairs(sorted_keys(v)) do
      if k ~= "__array" then
        out[#out + 1] = str(k) .. ":" .. encode(v[k])
      end
    end
    return "{" .. table.concat(out, ",") .. "}"
  end
  return "null"
end
M.encode = encode

-- Two polynomial hashes mod 2^32 (exact in doubles: h * 131 + 255 < 2^53), over every byte.
-- From FORMAT 2 on the format is hashed in first (FORMAT 1's fingerprints stay as they were).
local function fingerprint(texts, format)
  local a, b = 7, 11
  if format and format > 1 then
    texts = { "zenith-graphics format " .. format, table.unpack(texts) }
  end
  for _, s in ipairs(texts) do
    local n = #s
    for i = 1, n, 64 do
      local bytes = { s:byte(i, math.min(i + 63, n)) }
      for j = 1, #bytes do
        local c = bytes[j]
        a = (a * 131 + c) % 4294967296
        b = (b * 257 + c) % 4294967291
      end
    end
  end
  return string.format("%08x%08x", a, b)
end
M.fingerprint = fingerprint

---------------------------------------------------------------------------------------------
-- Reading prototypes

local function file_of(path)
  return type(path) == "string" and path or nil
end

-- Colours as 0-1 [r, g, b, a] (Factorio takes 0-255 when any of r, g, b is above 1).
local function tint_of(t)
  if type(t) ~= "table" then
    return NULL
  end
  local r = t.r or t[1] or 0
  local g = t.g or t[2] or 0
  local b = t.b or t[3] or 0
  local a = t.a or t[4] or 1
  if r > 1 or g > 1 or b > 1 then
    r, g, b = r / 255, g / 255, b / 255
    if a > 1 then
      a = a / 255
    end
  end
  return { r, g, b, a }
end

local function vec(s)
  if type(s) ~= "table" then
    return nil
  end
  return { s.x or s[1] or 0, s.y or s[2] or 0 }
end

-- An icon's layers, or nil.
function M.icon_layers(proto)
  if type(proto.icons) == "table" and #proto.icons > 0 then
    local out = {}
    for _, l in ipairs(proto.icons) do
      if file_of(l.icon) then
        out[#out + 1] = { l.icon, l.icon_size or 64, l.tint and tint_of(l.tint) or NULL, l.scale or NULL,
          vec(l.shift) or NULL }
      end
    end
    return #out > 0 and out or nil
  end
  if file_of(proto.icon) then
    return { { proto.icon, proto.icon_size or 64, NULL, NULL, NULL } }
  end
  return nil
end

local function same_layers(a, b)
  return a and b and encode(a) == encode(b)
end

-- Which icon kind a prototype type is: "item" for every item type (anything with a stack size),
-- the plan's other kinds by type, "entity" for the rest that can be placed in the world.
local KIND_OF_TYPE = {
  fluid = "fluid", ["virtual-signal"] = "virtual-signal", technology = "technology", recipe = "recipe",
  tile = "tile", ["item-group"] = "item-group", ["item-subgroup"] = false, quality = "quality",
  planet = "space-location", ["space-location"] = "space-location", ["asteroid-chunk"] = "asteroid-chunk",
  ["optimized-decorative"] = false, achievement = false, ["tips-and-tricks-item"] = false,
  shortcut = "shortcut", ["custom-input"] = false, ["mod-data"] = false, ["ammo-category"] = false,
  ["damage-type"] = false, ["recipe-category"] = false, ["fuel-category"] = false,
  ["resource-category"] = false, ["module-category"] = false, ["equipment-category"] = false,
  ["equipment-grid"] = false, ["trigger-target-type"] = false, ["noise-expression"] = false,
  ["noise-function"] = false, ["autoplace-control"] = false, ["map-settings"] = false,
  ["map-gen-presets"] = false, ["utility-constants"] = false, ["utility-sounds"] = false,
  ["utility-sprites"] = false, ["gui-style"] = false, font = false, sprite = false,
  ["mouse-cursor"] = false, sound = false, ["ambient-sound"] = false, ["tile-effect"] = false,
  ["particle"] = false, ["impact-category"] = false, ["space-connection"] = "space-connection",
  ["surface-property"] = false, surface = false, ["collision-layer"] = false, ["airborne-pollutant"] = false,
  ["burner-usage"] = false, ["procession"] = false, ["procession-layer-inheritance-group"] = false,
  ["deliver-category"] = false, ["deliver-impact-combination"] = false,
}

local function is_item_type(protos)
  for _, p in pairs(protos) do
    return type(p) == "table" and p.stack_size ~= nil
  end
  return false
end

local function kind_of(type_name, protos)
  local k = KIND_OF_TYPE[type_name]
  if k ~= nil then
    return k or nil
  end
  if type_name:sub(-10) == "-equipment" then
    return "equipment"
  end
  if is_item_type(protos) then
    return "item"
  end
  return "entity"
end

local function sorted_names(t)
  local names = {}
  for name in pairs(t) do
    if type(name) == "string" then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  return names
end

-- {kind: {name: layers}}. Entities only when no item has their name (icons.json does the same);
-- recipes only when their icon isn't their item's or fluid's, and without an icon of their own
-- their main product's.
function M.icons(raw)
  local out = {}
  local function put(kind, name, layers)
    out[kind] = out[kind] or {}
    out[kind][name] = layers
  end
  local entity_types = {}
  for _, type_name in ipairs(sorted_names(raw)) do
    local protos = raw[type_name]
    local kind = type(protos) == "table" and kind_of(type_name, protos)
    if kind == "entity" then
      entity_types[#entity_types + 1] = type_name
    elseif kind and kind ~= "recipe" then
      for _, name in ipairs(sorted_names(protos)) do
        local layers = M.icon_layers(protos[name])
        if layers and not (out[kind] and out[kind][name]) then
          put(kind, name, layers)
        end
      end
    end
  end
  local items = out.item or {}
  for _, type_name in ipairs(entity_types) do
    for _, name in ipairs(sorted_names(raw[type_name])) do
      if not items[name] then
        local layers = M.icon_layers(raw[type_name][name])
        if layers and not (out.entity and out.entity[name]) then
          put("entity", name, layers)
        end
      end
    end
  end
  local fluids = out.fluid or {}
  for _, name in ipairs(sorted_names(raw.recipe or {})) do
    local r = raw.recipe[name]
    local own = M.icon_layers(r)
    if not own then
      local results = type(r.results) == "table" and r.results or {}
      local main = r.main_product
      if (not main or main == "") and #results == 1 and type(results[1]) == "table" then
        main = results[1].name
      end
      if main and main ~= name then
        own = items[main] or fluids[main]
      end
    end
    if own and not same_layers(own, items[name]) and not same_layers(own, fluids[name]) then
      put("recipe", name, own)
    end
  end
  return out
end

-- Tiles: what terrain_textures.gd needs to repack a tile's pictures.
local function rgb(c)
  local t = tint_of(c)
  if t == NULL then
    return nil
  end
  return { t[1], t[2], t[3] }
end

-- A ground's own edge at water: the picture of its transition to the tile "water", when it is laid out as the game's
-- (its row of sides at 1152, the overlay at the left), which is where the client reads the bank's colour.
local function bank_of(t)
  for _, tr in ipairs(type(t.transitions) == "table" and t.transitions or {}) do
    if type(tr) == "table" and type(tr.to_tiles) == "table" and file_of(tr.spritesheet) and type(tr.layout) == "table"
        and tr.layout.side_y == 1152 then
      for _, name in ipairs(tr.to_tiles) do
        if name == "water" then
          return { tr.spritesheet, (tr.layout.side_tile_height or 1) > 1 and 0 or 1 }
        end
      end
    end
  end
  return nil
end

function M.tile(t, effects)
  local v = type(t.variants) == "table" and t.variants or {}
  local rec = {}
  if type(v.main) == "table" then
    local main = {}
    for _, e in ipairs(v.main) do
      if type(e) == "table" and file_of(e.picture) then
        local weights = NULL
        if type(e.weights) == "table" and #e.weights > 0 then
          weights = e.weights
        end
        main[#main + 1] = { e.picture, e.count or 1, e.size or 1, e.x or 0, e.y or 0, e.line_length or e.count or 1,
          e.probability or 1, weights, e.scale or 1 }
      end
    end
    if #main > 0 then
      rec.main = main
    end
  end
  local mat = v.material_background
  if type(mat) == "table" and file_of(mat.picture) then
    rec.mat = { mat.picture, mat.count or 1, mat.scale or 1 }
  end
  if not rec.main and not rec.mat then
    return nil
  end
  rec.layer = t.layer or 0
  rec.group = t.layer_group or "ground-natural"
  local layers = type(t.collision_mask) == "table" and t.collision_mask.layers or {}
  -- Water by its collision mask, but empty space, out-of-map and lava carry `water_tile` too
  -- (Space Age's empty-space round every platform, tile_collision_masks.out_of_map and .lava):
  -- none of those is drawn as water.
  local water = layers.water_tile and not (layers.empty_space or layers.out_of_map or layers.lava_tile)
  rec.water = water and 1 or 0
  rec.map = rgb(t.map_color)
  if not water then
    rec.bank = bank_of(t)
  end
  rec.tint = rgb(t.tint)
  local fx = t.effect and effects and effects[t.effect]
  if type(fx) == "table" and type(fx.water) == "table" then
    local kind = fx.water.shader_variation or "water"
    local c = tint_of(t.effect_color)
    if (kind == "water" or kind == "wetland-water") and c ~= NULL then
      local dark = fx.water.dark_threshold
      rec.liq = { c[1], c[2], c[3], c[4], type(dark) == "table" and tonumber(dark[1]) or 0 }
    end
  end
  if type(fx) == "table" and type(fx.water) == "table" and fx.water.shader_variation == "wetland-water" then
    local tex = fx.water.image_textures
    if type(tex) == "table" and type(tex[1]) == "table" and file_of(tex[1].filename) then
      rec.fx = tex[1].filename
    end
  end
  return rec
end

-- Decoratives: a SpriteVariations as plain sprites (decor_index.py's sprites()).
local function sprites(pictures, out)
  out = out or {}
  if type(pictures) ~= "table" or #out >= MAX_ALL_PICS then
    return out
  end
  if pictures.sheet then
    return sprites(pictures.sheet, out)
  end
  if pictures.layers then
    return sprites(pictures.layers[1], out)
  end
  local files = type(pictures.filenames) == "table" and pictures.filenames or nil
  if pictures.filename or files then
    local count = pictures.variation_count or 1
    if count > 1 then
      local per_row = pictures.line_length or count
      if per_row == 0 then
        per_row = count
      end
      local w = pictures.width or pictures.size
      local h = pictures.height or pictures.size
      if type(w) == "table" then
        w, h = w[1], w[2]
      end
      local per_file = files and (pictures.lines_per_file or 1) or count
      for i = 0, math.min(count, MAX_ALL_PICS) - 1 do
        local s = {}
        local row = math.floor(i / per_row)
        for k, val in pairs(pictures) do
          s[k] = val
        end
        s.x = (pictures.x or 0) + (i % per_row) * (w or 0)
        if files then
          s.filename = files[math.floor(row / per_file) + 1]
          row = row % per_file
        end
        s.y = (pictures.y or 0) + row * (h or 0)
        s.variation_count = nil
        out[#out + 1] = s
      end
      return out
    end
    out[#out + 1] = pictures
    return out
  end
  for _, p in ipairs(pictures) do
    sprites(p, out)
  end
  return out
end

local function size_of(s)
  local w, h = s.width, s.height
  if not (w and h) then
    local size = s.size
    if type(size) == "table" then
      w, h = size[1] or size.x, size[2] or size.y
    elseif size then
      w, h = size, size
    end
  end
  return w, h
end

local function pic(s)
  local w, h = size_of(s)
  if not (file_of(s.filename) and w and h) then
    return nil
  end
  local shift = vec(s.shift) or { 0, 0 }
  local at = vec(s.position) or { s.x or 0, s.y or 0 }
  return { s.filename, at[1], at[2], w, h, s.scale or 1, shift[1], shift[2] }
end

-- A `sprite` prototype as its layers (bottom first), or nil when it has no picture this can read.
function M.sprite(proto)
  local out = {}
  for _, l in ipairs(type(proto.layers) == "table" and proto.layers or { proto }) do
    local p = type(l) == "table" and pic(l)
    if p then
      out[#out + 1] = p
    end
  end
  return #out > 0 and out or nil
end

local function box_of(b)
  if type(b) ~= "table" then
    return { -0.5, -0.5, 0.5, 0.5 }
  end
  local a, z = vec(b[1] or b.left_top) or { -0.5, -0.5 }, vec(b[2] or b.right_bottom) or { 0.5, 0.5 }
  return { a[1], a[2], z[1], z[2] }
end
M.box_of = box_of

function M.decorative(d)
  local pics, more = {}, {}
  for _, s in ipairs(sprites(d.pictures)) do
    local p = pic(s)
    if p then
      local t = tint_of(s.tint)
      if t ~= NULL and (t[1] ~= 1 or t[2] ~= 1 or t[3] ~= 1 or t[4] ~= 1) then
        -- (The game multiplies on the "decals" layer whatever tint_as_overlay says: tools/decor_index.py.)
        t[5] = s.tint_as_overlay and d.render_layer ~= "decals" and 1 or 0
        p[9] = t
      end
      local list = #pics < MAX_PICS and pics or more
      list[#list + 1] = p
    end
  end
  if #pics == 0 then
    return nil
  end
  return { layer = d.render_layer or "decorative", box = box_of(d.collision_box), pics = pics,
    more = #more > 0 and more or { __array = true } }
end

---------------------------------------------------------------------------------------------
-- Entities' pictures, for buildings Zenith has no model of: per direction (n, e, s, w) the first
-- frame of what Factorio draws at rest, as layers [file, x, y, w, h, scale, shift x, shift y,
-- tint or null, anim?] (anim: how the layer's frames run, M.anim_of), and what a machine adds while
-- working (kn, ke, ks, kw); shadows, lights and additive layers left out (glow layers are drawn as
-- pictures too, so they stay). At rest, in Factorio's order: the integration patch under it, the
-- picture, the working visualisations it draws always (`always_draw`: the electric drill's frame and
-- front), and a turret's folded head over its base. e, s and w only when they differ from n.

-- Types never drawn as a building (effects, flying things, things carried by others).
local SKIP_TYPES = {
  explosion = true, particle = true, ["optimized-particle"] = true, projectile = true, ["artillery-projectile"] = true,
  beam = true, smoke = true, ["smoke-with-trigger"] = true, ["trivial-smoke"] = true, stream = true, fire = true,
  sticker = true, ["flying-text"] = true, ["speech-bubble"] = true, ["highlight-box"] = true, ["item-entity"] = true,
  ["item-request-proxy"] = true, ["entity-ghost"] = true, ["tile-ghost"] = true, ["deconstructible-tile-proxy"] = true,
  ["artillery-flare"] = true, ["arrow"] = true, ["character-corpse"] = true, ["particle-source"] = true,
  ["leaf-particle"] = true, ["combat-robot"] = true, ["construction-robot"] = true, ["logistic-robot"] = true,
  ["capture-robot"] = true, ["cargo-pod"] = true, ["rocket-silo-rocket"] = true, ["rocket-silo-rocket-shadow"] = true,
  ["spider-leg"] = true, ["segment"] = true, ["lightning"] = true, ["temporary-container"] = true,
}

-- Where each kind of entity keeps its picture at rest, tried in order; then any sprite-like table.
-- (pictures.picture before pictures: a storage tank keeps its tank there beside its fluid flow's
-- sprites, which come first by name; base_animation after base: some mods' base is a blank pixel.)
local PICTURE_KEYS = {
  "picture", "pictures.picture", "pictures", "graphics_set.animation", "graphics_set.idle_animation", "structure", "animation",
  "animations", "base", "base_animation", "platform_picture", "off_animation", "on_animation", "chargable_graphics.picture",
  "picture_off", "graphics_set.base_visualisation.animation", "folded_animation", "run_animation",
  "graphics_set.animations", "variations", "base_picture", "sprite", "sprites", "idle_animation",
  "horizontal_animation", "power_on_animation", "connection_sprites", "graphics_set.picture",
}
local SKIP_WORDS = { "shadow", "light", "glow", "frozen", "patch", "icon", "reflection", "remnant", "corpse",
  "sound", "visualisation", "visualization", "working", "circuit", "radius", "integration", "overlay", "flipped" }
local DIRS = { "n", "e", "s", "w" }
local DIR_NAMES = { "north", "east", "south", "west" }

local function skip_key(k)
  k = tostring(k)
  for _, w in ipairs(SKIP_WORDS) do
    if k:find(w, 1, true) then
      return true
    end
  end
  return false
end

-- One sprite's layer for direction index d (0-3) of a rotated sprite or animation.
local function one_layer(spec, d)
  if spec.draw_as_shadow or spec.draw_as_light or (spec.blend_mode ~= nil and spec.blend_mode ~= "normal") then
    return nil
  end
  local file = spec.filename
  local x, y = spec.x or 0, spec.y or 0
  if not file and type(spec.filenames) == "table" then
    file = spec.filenames[1]
    x, y = 0, 0
  end
  if not file and type(spec.stripes) == "table" and type(spec.stripes[1]) == "table" then
    file = spec.stripes[1].filename
    x, y = spec.stripes[1].x or 0, spec.stripes[1].y or 0
  end
  local w, h = size_of(spec)
  -- (A 1x1 or 2x2 picture is a blank placeholder: aai signal transmission's `base`.)
  if type(file) ~= "string" or not w or not h or (w <= 2 and h <= 2) then
    return nil
  end
  local count = spec.direction_count
  if count and count > 1 and d > 0 and file == spec.filename then
    local frames = math.max(1, spec.frame_count or 1)
    local index = math.floor(count * d / 4) * frames
    local line = spec.line_length
    if not line or line <= 0 then
      line = count * frames
    end
    x = x + (index % line) * w
    y = y + math.floor(index / line) * h
  end
  local shift = vec(spec.shift) or { 0, 0 }
  -- (A mask Factorio tints with the force's colour at runtime: tinted with the default player colour.)
  local tint = spec.tint and tint_of(spec.tint) or (spec.apply_runtime_tint and { 0.869, 0.5, 0.13, 1 }) or NULL
  local layer = { file, x, y, w, h, spec.scale or 1, shift[1], shift[2], tint }
  local anim = M.anim_of(spec, d)
  if anim then
    layer[10] = anim
  end
  return layer
end

-- How a layer animates, for the client to step through its frames (sprite_standins.gd), or nil
-- for a still one: {f = frame count, l = frames a line (0: all on one), s = frames a tick, o = the
-- first frame's index (a rotated animation's direction), x, y = the sheet's corner, q = the frame
-- order (1-based, Factorio's frame_sequence), m = run mode, r = repeat count, fs = the files of a
-- `filenames` sheet with p = lines a file, st = stripes [[file, frames across, frames down, x, y]]}.
function M.anim_of(spec, d)
  local frames = spec.frame_count or 1
  local seq = type(spec.frame_sequence) == "table" and #spec.frame_sequence > 1 and spec.frame_sequence or nil
  if frames <= 1 and not seq then
    return nil
  end
  local a = { f = frames, l = spec.line_length or 0, s = spec.animation_speed or 1, x = spec.x or 0, y = spec.y or 0 }
  local count = spec.direction_count
  if count and count > 1 and d > 0 then
    a.o = math.floor(count * d / 4) * frames
  end
  if seq then
    a.q = seq
  end
  if spec.run_mode and spec.run_mode ~= "forward" then
    a.m = spec.run_mode
  end
  if spec.repeat_count and spec.repeat_count > 1 then
    a.r = spec.repeat_count
  end
  if not spec.filename and type(spec.filenames) == "table" then
    a.fs = spec.filenames
    a.p = spec.lines_per_file or 1
  elseif not spec.filename and type(spec.stripes) == "table" then
    local st = {}
    for _, stripe in ipairs(spec.stripes) do
      if type(stripe) == "table" and type(stripe.filename) == "string" then
        st[#st + 1] = { stripe.filename, stripe.width_in_frames or 1, stripe.height_in_frames or 1, stripe.x or 0, stripe.y or 0 }
      end
    end
    a.st = st
  end
  return a
end

-- The layers of a picture spec for direction index d, or nil.
local function layers_of(spec, d, depth)
  depth = (depth or 0) + 1
  if type(spec) ~= "table" or depth > 6 then
    return nil
  end
  if spec.north ~= nil then
    return layers_of(spec[DIR_NAMES[d + 1]] or spec.north, d, depth)
  end
  if spec.trunk ~= nil then  -- a tree's variation: trunk and leaves
    local out = layers_of(spec.trunk, d, depth) or {}
    for _, l in ipairs(layers_of(spec.leaves, d, depth) or {}) do
      out[#out + 1] = l
    end
    return #out > 0 and out or nil
  end
  if spec.sheet ~= nil or spec.sheets ~= nil then  -- Sprite4Way: a frame per direction
    local sheets = spec.sheets or { spec.sheet }
    local out = {}
    for _, sh in ipairs(sheets) do
      local l = one_layer(sh, 0)
      if l then
        if (sh.frames or 4) >= 4 then
          l[2] = l[2] + d * l[4]
        end
        out[#out + 1] = l
      end
    end
    return #out > 0 and out or nil
  end
  if spec.layers ~= nil then
    local out = {}
    for _, layer in ipairs(spec.layers) do
      for _, l in ipairs(layers_of(layer, d, depth) or {}) do
        out[#out + 1] = l
      end
    end
    return #out > 0 and out or nil
  end
  if spec.filename ~= nil or spec.filenames ~= nil or spec.stripes ~= nil then
    local l = one_layer(spec, d)
    return l and { l } or nil
  end
  if spec[1] ~= nil then  -- variations: the first
    return layers_of(spec[1], d, depth)
  end
  local names = {}
  for k, v in pairs(spec) do
    if type(k) == "string" and type(v) == "table" and not skip_key(k) then
      names[#names + 1] = k
    end
  end
  table.sort(names)
  for _, k in ipairs(names) do
    local out = layers_of(spec[k], d, depth)
    if out then
      return out
    end
  end
  return nil
end
M.layers_of = layers_of

local function at_path(proto, path)
  local v = proto
  for part in path:gmatch("[^.]+") do
    if type(v) ~= "table" then
      return nil
    end
    v = v[part]
  end
  return v
end

-- {n, e?, s?, w?} for one entity, or nil.
function M.entity_pictures(proto)
  local spec
  for _, key in ipairs(PICTURE_KEYS) do
    local v = at_path(proto, key)
    if type(v) == "table" and layers_of(v, 0) then
      spec = v
      break
    end
  end
  if not spec then
    local names = {}
    for k, v in pairs(proto) do
      if type(k) == "string" and type(v) == "table" and not skip_key(k) then
        names[#names + 1] = k
      end
    end
    table.sort(names)
    for _, k in ipairs(names) do
      if layers_of(proto[k], 0) then
        spec = proto[k]
        break
      end
    end
  end
  local wv = type(proto.graphics_set) == "table" and proto.graphics_set.working_visualisations
  local function vis_layers(vis, d)
    if type(vis) ~= "table" or vis.draw_as_light or vis.light then
      return {}
    end
    return layers_of(vis[DIR_NAMES[d + 1] .. "_animation"] or vis.animation, d) or {}
  end
  local out, first = {}, nil
  for d = 0, 3 do
    local layers = layers_of(spec, d)
    if layers then
      local patch = type(proto.integration_patch) == "table" and layers_of(proto.integration_patch, d) or nil
      if patch then
        for _, l in ipairs(layers) do
          patch[#patch + 1] = l
        end
        layers = patch
      end
      if type(wv) == "table" then
        for _, vis in ipairs(wv) do
          -- (A status lamp's colour is the machine's state: not drawn at rest.)
          if type(vis) == "table" and vis.always_draw and vis.apply_tint ~= "status" then
            for _, l in ipairs(vis_layers(vis, d)) do
              layers[#layers + 1] = l
            end
          end
        end
      end
      if spec ~= proto.folded_animation and type(proto.folded_animation) == "table" then
        for _, l in ipairs(layers_of(proto.folded_animation, d) or {}) do
          layers[#layers + 1] = l
        end
      end

      local text = encode(layers)
      if d == 0 then
        out.n, first = layers, text
      elseif text ~= first then
        out[DIRS[d + 1]] = layers
      end
    end
  end
  if not out.n then
    return nil
  end
  -- What a machine adds while it works (graphics_set.working_visualisations): kn, ke, ks, kw.
  if type(wv) == "table" then
    local firstk
    for d = 0, 3 do
      local layers = {}
      for _, vis in ipairs(wv) do
        if type(vis) == "table" and not vis.always_draw then
          for _, l in ipairs(vis_layers(vis, d)) do
            layers[#layers + 1] = l
          end
        end
      end
      if #layers > 0 then
        local text = encode(layers)
        if d == 0 then
          out.kn, firstk = layers, text
        elseif text ~= firstk then
          out["k" .. DIRS[d + 1]] = layers
        end
      end
    end
  end
  return out
end

---------------------------------------------------------------------------------------------
-- Beside its pictures, an entity's record says where wires meet it (cp, cp2, cpf), what its status lamp looks like
-- (st) and which pictures a combinator's display shows (sy, sp). Places are in 1/64 tile, whole numbers, as on
-- the picture: x to the right, y down, from the entity's middle.

local function at64(v)
  return math.floor(v * 64 + 0.5)
end

-- A wire connection point as [copper x, y, red x, y, green x, y], without the first two when it takes no copper;
-- null for a colour without a place, nil without any.
local function wire_row(point, circuit)
  local wire = type(point) == "table" and point.wire
  local copper = vec(type(wire) == "table" and wire.copper)
  circuit = type(circuit) == "table" and circuit.wire or wire
  if type(circuit) ~= "table" then
    return nil
  end
  local red, green = vec(circuit.red), vec(circuit.green)
  if not (copper or red or green) then
    return nil
  end
  local row = copper and { at64(copper[1]), at64(copper[2]) } or {}
  for _, p in ipairs({ red or false, green or false }) do
    row[#row + 1] = p and at64(p[1]) or NULL
    row[#row + 1] = p and at64(p[2]) or NULL
  end
  return row
end

-- The rows of a list of connection points, in Factorio's order (docs/PROTOCOL.md): one when all are the same, null for
-- one without a place.
local function wire_rows(points)
  if type(points) ~= "table" then
    return nil
  end
  local rows, same, any = {}, true, false
  for i, point in ipairs(points) do
    local row = wire_row(point)
    rows[i], any = row or NULL, any or row ~= nil
    same = same and encode(rows[i]) == encode(rows[1])
  end
  return any and (same and { rows[1] } or rows) or nil
end

-- The rows of a circuit_connector: one CircuitConnectorDefinition or a list of them.
local function connector_rows(connector)
  local points = {}
  for i, c in ipairs(connector.points and { connector } or connector) do
    points[i] = type(c) == "table" and c.points or {}
  end
  return wire_rows(points)
end

-- The rows for the entity's first wire connector, for its second (a combinator's output, a switch's right), and for the
-- first of one that stands flipped, where they are others (circuit_connector_flipped: the recycler's). A rail signal's
-- are those on the ground: on elevated rails its places go by another order (elevated_picture_set).
function M.wire_points(proto)
  local switch = proto.circuit_wire_connection_point
  if type(proto.left_wire_connection_point) == "table" then
    local left, right = wire_row(proto.left_wire_connection_point, switch), wire_row(proto.right_wire_connection_point, switch)
    return left and { left }, right and { right }
  end
  if proto.input_connection_points then
    return wire_rows(proto.input_connection_points), wire_rows(proto.output_connection_points)
  end
  local points = proto.connection_points or proto.circuit_wire_connection_points
  local connector = proto.circuit_connector or type(proto.ground_picture_set) == "table" and proto.ground_picture_set.circuit_connector
  if points or type(connector) ~= "table" then
    return wire_rows(points)
  end
  local rows = connector_rows(connector)
  local flipped = type(proto.circuit_connector_flipped) == "table" and connector_rows(proto.circuit_connector_flipped)
  return rows, nil, flipped and encode(flipped) ~= encode(rows or {}) and flipped or nil
end

-- A sprite or animation as a plain one: layers_of leaves out what is added onto the picture.
local function plain(spec)
  if type(spec) ~= "table" then
    return nil
  end
  local out = {}
  for k, v in pairs(spec) do
    out[k] = v
  end
  out.blend_mode, out.draw_as_light = nil, nil
  if type(spec.layers) == "table" then
    out.layers = {}
    for i, l in ipairs(spec.layers) do
      out.layers[i] = plain(l)
    end
  end
  return out
end

-- The lamp that shows a machine's status (its visualisations with apply_tint "status"), or nil: {c = its colours,
-- n, e?, s?, w? = its picture by direction as an entity's, p? = where its light is, x, y for north, east, south and
-- west}. The colours in STATUS' order, with Factorio's defaults filled in; null for none.
local STATUS = { "idle", "no_minable_resources", "full_output", "insufficient_input", "disabled", "no_power", "working", "low_power" }
function M.status_lamp(proto)
  local g = type(proto.graphics_set) == "table" and proto.graphics_set or {}
  local out = {}
  for _, vis in ipairs(type(g.working_visualisations) == "table" and g.working_visualisations or {}) do
    if type(vis) == "table" and vis.apply_tint == "status" then
      for d = 0, 3 do
        local layers = layers_of(plain(vis[DIR_NAMES[d + 1] .. "_animation"] or vis.animation), d)
        if layers and not out[DIRS[d + 1]] then
          out[DIRS[d + 1]] = layers
        end
      end
      if vis.light and not out.p then
        local p = {}
        for d = 1, 4 do
          local at = vec(vis[DIR_NAMES[d] .. "_position"]) or { 0, 0 }
          p[#p + 1], p[#p + 2] = at64(at[1]), at64(at[2])
        end
        out.p = p
      end
    end
  end
  if not (out.n or out.p) then
    return nil
  end
  for d = 2, 4 do
    if same_layers(out[DIRS[d]], out.n) then
      out[DIRS[d]] = nil
    end
  end
  local colors = type(g.status_colors) == "table" and g.status_colors or {}
  local idle, working = colors.idle or { 1, 1, 1, 1 }, colors.working or { 1, 1, 1, 1 }
  out.c = {}
  for i, name in ipairs(STATUS) do
    out.c[i] = tint_of(colors[name] or name == "working" and working or name == "low_power" and working
      or name ~= "no_power" and idle)
  end
  return out
end

-- The pictures of a combinator's display, in the order of a record's `op` (circuits.lua OPERATION), as they are for
-- north: [file, x, y, width, height], or only [x, y] with the rest as the one before, null for none; and their scale
-- with their middle by direction: [scale, x, y for north, east, south and west].
local SYMBOLS = {
  ["arithmetic-combinator"] = { "plus_symbol", "minus_symbol", "multiply_symbol", "divide_symbol", "modulo_symbol", "power_symbol",
    "left_shift_symbol", "right_shift_symbol", "and_symbol", "or_symbol", "xor_symbol" },
  ["decider-combinator"] = { "equal_symbol", "greater_symbol", "less_symbol", "not_equal_symbol", "greater_or_equal_symbol",
    "less_or_equal_symbol" },
  ["selector-combinator"] = { "max_symbol", "min_symbol", "count_symbol", "random_symbol", "stack_size", "rocket_capacity",
    "quality_symbol", "time_symbol" },
}
function M.symbols(type_name, proto)
  local list, places, last = {}, nil, nil
  for i, key in ipairs(SYMBOLS[type_name] or {}) do
    local spec = proto[key .. "_sprites"]
    local s = type(spec) == "table" and pic(spec.north or spec.sheet or spec)
    if s then
      local text = encode({ s[1], s[4], s[5] })
      list[i] = text == last and { s[2], s[3] } or { s[1], s[2], s[3], s[4], s[5] }
      last = text
      if not places then
        places = { s[6] }
        for d = 1, 4 do
          local turned = type(spec[DIR_NAMES[d]]) == "table" and pic(spec[DIR_NAMES[d]]) or s
          places[#places + 1], places[#places + 2] = at64(turned[7]), at64(turned[8])
        end
      end
    else
      list[i] = NULL
    end
  end
  if places then
    return list, places
  end
end

local function add_facts(type_name, proto, rec)
  local ok, first, second, flipped = pcall(M.wire_points, proto)
  if ok then
    rec.cp, rec.cp2, rec.cpf = first or nil, second or nil, flipped or nil
  end
  local ok_lamp, lamp = pcall(M.status_lamp, proto)
  if ok_lamp then
    rec.st = lamp
  end
  local ok_symbols, list, places = pcall(M.symbols, type_name, proto)
  if ok_symbols then
    rec.sy, rec.sp = list, places
  end
end

-- The types of the entities that can stand in the world.
local function entity_types(raw)
  local kinds = {}
  for _, type_name in ipairs(sorted_names(raw)) do
    local protos = raw[type_name]
    if type(protos) == "table" and not SKIP_TYPES[type_name] and kind_of(type_name, protos) == "entity" then
      kinds[#kinds + 1] = type_name
    end
  end
  return kinds
end

function M.entity_entries(raw, entries)
  local seen = {}
  local list = {}
  for _, type_name in ipairs(entity_types(raw)) do
    for _, name in ipairs(sorted_names(raw[type_name])) do
      local proto = raw[type_name][name]
      if not seen[name] and type(proto) == "table" and proto.collision_box ~= nil then
        seen[name] = true
        local ok, rec = pcall(M.entity_pictures, proto)
        if ok and rec then
          add_facts(type_name, proto, rec)
          list[#list + 1] = { name, rec }
        end
      end
    end
  end
  table.sort(list, function(a, b) return a[1] < b[1] end)
  for _, e in ipairs(list) do
    entries[#entries + 1] = { "ents", "", e[1], e[2] }
  end
end

---------------------------------------------------------------------------------------------
-- `looks`: facts for drawing that belong to no picture, by kind (docs/PROTOCOL.md):
--   rt {recipe: n}, tl {n: four colours}: the tints a machine shows while making it (most recipes share theirs)
--   vt {entity: [[file, which of the four, 1 if drawn at rest too], ...]}: the pictures that take a recipe's tint
--   rs {resource: stage counts}, richest first; none for one with a single stage (oil)
--   bt {module: four colours}: what it gives a beacon's lights; bn {beacon: colour} without a module
--   nw {entity: 1 copper, 2 circuit, 3 both}: wires Factorio doesn't draw at it
-- Colours are "rrggbbaa"; four of them a list with null for one that isn't set. Each prototype is read on its
-- own, so an odd one costs only itself.

local TINTS = { "primary", "secondary", "tertiary", "quaternary" }

local function hex(color)
  local c = tint_of(color)
  if c == NULL then
    return NULL
  end
  local out = {}
  for i = 1, 4 do
    out[i] = string.format("%02x", math.floor(math.max(0, math.min(1, c[i])) * 255 + 0.5))
  end
  return table.concat(out)
end

local function tints(t)
  if type(t) ~= "table" then
    return nil
  end
  local out, any = {}, false
  for i, key in ipairs(TINTS) do
    out[i] = hex(t[key])
    any = any or out[i] ~= NULL
  end
  return any and out or nil
end

local function tinted_pictures(proto)
  local g = proto.graphics_set
  local out = {}
  for _, vis in ipairs(type(g) == "table" and type(g.working_visualisations) == "table" and g.working_visualisations or {}) do
    if type(vis) == "table" and vis.apply_recipe_tint then
      local listed = {}
      for d = 0, 3 do
        for _, layer in ipairs(layers_of(plain(vis[DIR_NAMES[d + 1] .. "_animation"] or vis.animation), d) or {}) do
          for slot, key in ipairs(TINTS) do
            if vis.apply_recipe_tint == key and not listed[layer[1]] then
              listed[layer[1]] = true
              out[#out + 1] = { layer[1], slot, vis.always_draw and 1 or 0 }
            end
          end
        end
      end
    end
  end
  return #out > 0 and out or nil
end

function M.looks(raw, entries)
  local function each(kind, types, read)
    for _, type_name in ipairs(types) do
      for _, name in ipairs(sorted_names(type(raw[type_name]) == "table" and raw[type_name] or {})) do
        local ok, value = pcall(read, raw[type_name][name])
        if ok and value ~= nil then
          entries[#entries + 1] = { "looks", kind, name, value }
        end
      end
    end
  end
  local numbers, palette = {}, {}
  each("rt", { "recipe" }, function(r)
    local four = tints(r.crafting_machine_tint)
    if not four then
      return nil
    end
    local text = encode(four)
    if not numbers[text] then
      palette[#palette + 1] = four
      numbers[text] = #palette
    end
    return numbers[text]
  end)
  for i, four in ipairs(palette) do
    entries[#entries + 1] = { "looks", "tl", tostring(i), four }
  end
  local entities = entity_types(raw)
  each("vt", entities, tinted_pictures)
  each("rs", { "resource" }, function(r)
    local counts = {}
    for i, n in ipairs(r.stage_counts) do
      counts[i] = n + 0
    end
    return #counts > 1 and counts or nil
  end)
  each("bt", { "module" }, function(m) return tints(m.beacon_tint) end)
  each("bn", { "beacon" }, function(b)
    local c = hex(b.graphics_set.no_modules_tint)
    return c ~= NULL and c or nil
  end)
  each("nw", entities, function(e)
    local hidden = (e.draw_copper_wires == false and 1 or 0) + (e.draw_circuit_wires == false and 2 or 0)
    return hidden > 0 and hidden or nil
  end)
end

---------------------------------------------------------------------------------------------
-- The whole list in parts

-- Every entry as [section, kind or "", name, value], in a fixed order.
function M.entries(raw)
  local entries = {}
  local icons = M.icons(raw)
  for _, kind in ipairs(sorted_names(icons)) do
    for _, name in ipairs(sorted_names(icons[kind])) do
      entries[#entries + 1] = { "icons", kind, name, icons[kind][name] }
    end
  end
  local effects = raw["tile-effect"] or {}
  for _, name in ipairs(sorted_names(raw.tile or {})) do
    local rec = M.tile(raw.tile[name], effects)
    if rec then
      entries[#entries + 1] = { "tiles", "", name, rec }
    end
  end
  for _, name in ipairs(sorted_names(raw["optimized-decorative"] or {})) do
    local rec = M.decorative(raw["optimized-decorative"][name])
    if rec then
      entries[#entries + 1] = { "decor", "", name, rec }
    end
  end
  for _, name in ipairs(sorted_names(raw.sprite or {})) do
    local rec = M.sprite(raw.sprite[name])
    if rec then
      entries[#entries + 1] = { "sprites", "", name, rec }
    end
  end
  if M.entity_entries then
    M.entity_entries(raw, entries)
  end
  M.looks(raw, entries)
  return entries
end

-- Groups the entries' JSON into parts of at most PART_BYTES (one entry bigger than that is a part
-- on its own).
function M.parts(entries, limit)
  limit = limit or PART_BYTES
  local parts = {}
  local current, bytes = {}, 0
  local function flush()
    if bytes == 0 then
      return
    end
    -- {section: {kind: {name: value}}} or {section: {name: value}}
    local out = {}
    local sections = {}
    for _, e in ipairs(current) do
      local sec = e[1]
      if not sections[sec] then
        sections[sec] = { order = {}, kinds = {} }
        out[#out + 1] = sec
      end
      local k = e[2]
      local s = sections[sec]
      if not s.kinds[k] then
        s.kinds[k] = {}
        s.order[#s.order + 1] = k
      end
      local list = s.kinds[k]
      list[#list + 1] = e[5]
    end
    local text = {}
    for _, sec in ipairs(out) do
      local s = sections[sec]
      local body
      if #s.order == 1 and s.order[1] == "" then
        body = "{" .. table.concat(s.kinds[""], ",") .. "}"
      else
        local kinds = {}
        for _, k in ipairs(s.order) do
          kinds[#kinds + 1] = str(k) .. ":{" .. table.concat(s.kinds[k], ",") .. "}"
        end
        body = "{" .. table.concat(kinds, ",") .. "}"
      end
      text[#text + 1] = str(sec) .. ":" .. body
    end
    parts[#parts + 1] = "{" .. table.concat(text, ",") .. "}"
    current, bytes = {}, 0
  end
  for _, e in ipairs(entries) do
    local item = str(e[3]) .. ":" .. encode(e[4])
    if bytes > 0 and bytes + #item + 40 > limit then
      flush()
    end
    current[#current + 1] = { e[1], e[2], e[3], e[4], item }
    bytes = bytes + #item + 40
  end
  flush()
  return parts
end

-- The mod-data prototype for data:extend.
function M.prototype(raw)
  local parts = M.parts(M.entries(raw))
  local data = { fp = fingerprint(parts, M.FORMAT), n = #parts }
  local total = 0
  for i, p in ipairs(parts) do
    data["p" .. i] = p
    total = total + #p
  end
  data.b = total
  return { type = "mod-data", name = M.NAME, data_type = "zenith-graphics", data = data }
end

return M
