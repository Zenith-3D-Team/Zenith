-- Every prototype's graphics as file names and numbers, for Zenith to read from the mods' own files
-- (scripts/gfx_extract.lua, docs/MOD-GRAPHICS-PLAN.md). Runs after every mod's data and updates;
-- a mod that changes graphics in its own data-final-fixes after this one is missed. A failure here
-- only costs the list (the client falls back to its own indexes), never the game.
local ok, result = pcall(function()
  return require("scripts.gfx_extract").prototype(data.raw)
end)
if ok then
  data:extend({ result })
  log(string.format("[factorio-3d-bridge] graphics list: %d parts, %d bytes, fingerprint %s",
    result.data.n, result.data.b, result.data.fp))
else
  log("[factorio-3d-bridge] graphics list not made: " .. tostring(result))
end

-- The planets whose prototype has lightning (Fulgora), which the runtime API can't tell: planets.lua
-- looks for lightning every 12 ticks only on those (the 0.2.1 hotfix: elsewhere it was a 3.4 ms search
-- of the focus square every 12 ticks for nothing). Without this list every surface is looked at as before.
-- With them each planet's colour table by the time of day (day_night_cycle_color_lookup, or the game's own
-- daytime_color_lookup where a planet has none), which the runtime API can't tell either ("returns an empty
-- table at runtime"): `luts` name -> { { daytime in thousandths, "mod/path" or "" for the identity }, ... },
-- `lut` the game's own. planets.lua sends the surface's as `planet` `lut`. A row that isn't a time and
-- a file is left out; a planet without any row gets the game's own.
local function lut_rows(list)
  local rows = {}
  for _, row in ipairs(type(list) == "table" and list or {}) do
    local at, file = row[1], row[2]
    if type(at) == "number" and type(file) == "string" then
      local mod, path = file:match("^__(.-)__/(.+)$")
      if mod or file == "identity" then
        rows[#rows + 1] = { math.floor(at * 1000 + 0.5), mod and (mod .. "/" .. path) or "" }
      end
    end
  end
  return #rows > 0 and rows or nil
end

local ok_planets, planets = pcall(function()
  local lightning = {}
  local own
  local ok_luts, luts = pcall(function()
    local out = {}
    for _, constants in pairs(data.raw["utility-constants"] or {}) do
      own = lut_rows(constants.daytime_color_lookup) or own
    end
    for name, planet in pairs(data.raw.planet or {}) do
      local render = type(planet) == "table" and planet.surface_render_parameters
      out[name] = type(render) == "table" and lut_rows(render.day_night_cycle_color_lookup) or nil
    end
    return out
  end)
  for name, planet in pairs(data.raw.planet or {}) do
    if type(planet) == "table" and planet.lightning_properties then
      lightning[#lightning + 1] = name
    end
  end
  table.sort(lightning)
  -- The map's tint of what is marked for deconstruction (map.lua), which the runtime API doesn't give.
  local decon
  for _, constants in pairs(data.raw["utility-constants"] or {}) do
    decon = constants.chart and constants.chart.chart_deconstruct_tint or decon
  end
  return { type = "mod-data", name = "zenith-planets", data_type = "zenith-planets",
    data = { lightning = lightning, luts = ok_luts and luts or {}, lut = own, decon_tint = decon } }
end)
if ok_planets then
  data:extend({ planets })
else
  log("[factorio-3d-bridge] planet list not made: " .. tostring(planets))
end

-- The electric energy interfaces whose window Factorio opens ({name = gui_mode "all" or "admins"}; without one it opens
-- for nobody), which the runtime API doesn't give for this type: entity_ui.lua gui_mode.
local ok_modes, modes = pcall(function()
  local eei = {}
  for name, proto in pairs(data.raw["electric-energy-interface"] or {}) do
    if type(proto) == "table" and (proto.gui_mode == "all" or proto.gui_mode == "admins") then
      eei[name] = proto.gui_mode
    end
  end
  return { type = "mod-data", name = "zenith-gui-modes", data_type = "zenith-gui-modes", data = { eei = eei } }
end)
if ok_modes then
  data:extend({ modes })
else
  log("[factorio-3d-bridge] window list not made: " .. tostring(modes))
end

-- Each minable entity's own mining_sound (J11), which the runtime API doesn't give: the sound Factorio
-- plays at each swing of the character's hand mining it. Kept as the file its first variation plays
-- with "__mod__/" made "mod/" and a variation's "-1.ogg" taken off ("base/sound/axe-mining-stone"), the
-- way the client finds a sound's variations in the player's install; ui_actions.lua sends it in
-- `eprops` (`ms`). Entities without one play Factorio's default: wood for trees, the ore sound else.
-- With them each entity's repair_sound (K13, `eprops` `rsd`), what a repair pack mending it plays.
local ok_mining, mining = pcall(function()
  return require("scripts.mining_sounds").prototype(data.raw)
end)
if ok_mining then
  data:extend({ mining })
else
  log("[factorio-3d-bridge] mining sound list not made: " .. tostring(mining))
end

-- The character's steps from the prototypes (step 5 task 3a): each tile's, rail's, resource's and
-- decorative's walking_sound, the belts' and heat pipes' utility sounds and armours' step sounds, which
-- the runtime API doesn't give. session.lua sends them as `steps` (scripts/step_sounds.lua). Its own
-- pcall: a fault here leaves the client's own table, and the other lists as they are.
local ok_steps, steps = pcall(function()
  return require("scripts.step_sounds").prototype(data.raw)
end)
if ok_steps then
  data:extend({ steps })
else
  log("[factorio-3d-bridge] step sound list not made: " .. tostring(steps))
end

-- Machines' smoke sources and the standing effects of oil fields, geysers, chimneys and lava fires
-- (scripts/smoke_data.lua), which session.lua sends as `smk`. Its own pcall, as above.
local ok_smoke, smoke = pcall(function()
  return require("scripts.smoke_data").prototype(data.raw)
end)
if ok_smoke then
  data:extend({ smoke })
else
  log("[factorio-3d-bridge] smoke list not made: " .. tostring(smoke))
end

-- Blasts that change the ground (tiles, cliffs, grass) raise no event, so each such trigger, any mod's too, gets a
-- `script` effect that only says where it goes off (scripts/blasts.lua). Nothing in the game changes by it.
-- Startup setting f3d-blast-marks (on): off leaves every prototype as the other mods made it, for a mod that trips over the
-- new first effect (one that finds a grenade's damage by its place in the list).
local blast_marks = settings and settings.startup and settings.startup["f3d-blast-marks"]
local ok_blasts, blasts = pcall(function()
  if blast_marks and blast_marks.value == false then
    return "none (f3d-blast-marks is off)"
  end
  return require("scripts.blasts").mark(data.raw)
end)
if ok_blasts then
  log("[factorio-3d-bridge] ground-changing triggers marked: " .. tostring(blasts))
else
  log("[factorio-3d-bridge] ground-changing triggers not marked: " .. tostring(blasts))
end

-- The fullscreen flash (camera effects) raises no event either: a `script` effect says where one goes off, so that a
-- far bomb's is seen too (scripts/flashes.lua). Nothing in the game changes by it, and the same setting leaves it out
-- (the client then shows only those near by, from its own data).
local ok_flashes, flashes = pcall(function()
  if blast_marks and blast_marks.value == false then
    return "none (f3d-blast-marks is off)"
  end
  return require("scripts.flashes").mark(data.raw)
end)
log("[factorio-3d-bridge] fullscreen flashes " .. (ok_flashes and "marked: " or "not marked: ") .. tostring(flashes))

-- What each programmable speaker plays, note by note, which the runtime API names without its sounds
-- (scripts/speaker_notes.lua). Its own pcall: a fault here leaves speakers silent, and the rest as it is.
local ok_speakers, speakers = pcall(function()
  return require("scripts.speaker_notes").prototype(data.raw)
end)
if ok_speakers then
  data:extend({ speakers })
else
  log("[factorio-3d-bridge] speaker note list not made: " .. tostring(speakers))
end

-- How fast each crafting machine's animation may run (perceived_performance), which the runtime API doesn't give:
-- machine_state.lua keeps the speed it sends within it (scripts/machine_looks.lua).
local ok_looks, looks = pcall(function()
  return require("scripts.machine_looks").prototype(data.raw)
end)
if ok_looks then
  data:extend({ looks })
else
  log("[factorio-3d-bridge] machine looks list not made: " .. tostring(looks))
end

-- Opt-in recipe craft completion events (`on_crafted_event`): off by default so baseline runs
-- perform zero mutations to `data.raw.recipe`. When enabled, sets `raise_on_crafted = true` only
-- for allowlisted recipes (comma-separated names, or "*" for all recipes during testing) while
-- preserving any other mod's existing `raise_on_crafted = true` untouched.
local craft_events = settings and settings.startup and settings.startup["f3d-craft-events"]
if craft_events and craft_events.value == true then
  local ok_craft, craft_err = pcall(function()
    local allow = settings.startup["f3d-craft-events-allowlist"]
    local spec = (allow and type(allow.value) == "string") and allow.value or ""
    spec = spec:match("^%s*(.-)%s*$")
    if spec == "" then
      log("[factorio-3d-bridge] craft events enabled for 0 recipe(s) (empty allowlist)")
      return
    end
    local recipes = data and data.raw and data.raw.recipe
    if type(recipes) ~= "table" then
      log("[factorio-3d-bridge] craft events enabled for 0 recipe(s) (no recipe prototypes)")
      return
    end
    local enabled, preserved = 0, 0
    if spec == "*" then
      for _, recipe in pairs(recipes) do
        if type(recipe) == "table" then
          if recipe.raise_on_crafted == true then
            preserved = preserved + 1
          else
            recipe.raise_on_crafted = true
            enabled = enabled + 1
          end
        end
      end
      log(string.format("[factorio-3d-bridge] craft events enabled for %d recipe(s) (allowlist='*', preserved=%d)",
        enabled, preserved))
      return
    end
    local allow_names, seen_names, missing = {}, {}, 0
    for token in spec:gmatch("[^,]+") do
      local name = token:match("^%s*(.-)%s*$")
      if name ~= "" and not seen_names[name] then
        seen_names[name] = true
        allow_names[#allow_names + 1] = name
      end
    end
    if #allow_names == 0 then
      log("[factorio-3d-bridge] craft events enabled for 0 recipe(s) (empty allowlist)")
      return
    end
    for i = 1, #allow_names do
      local recipe = recipes[allow_names[i]]
      if type(recipe) == "table" then
        if recipe.raise_on_crafted == true then
          preserved = preserved + 1
        else
          recipe.raise_on_crafted = true
          enabled = enabled + 1
        end
      else
        missing = missing + 1
      end
    end
    log(string.format("[factorio-3d-bridge] craft events enabled for %d recipe(s) (allowlisted=%d, preserved=%d, missing=%d)",
      enabled, #allow_names, preserved, missing))
  end)
  if not ok_craft then
    log("[factorio-3d-bridge] craft events setup failed: " .. tostring(craft_err))
  end
end
