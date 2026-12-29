-- The level script of tools/saves_in_place_check.py's test worlds: free play as it is, and beside it what fills a player
-- and writes down what a save holds. Only ever in saves that check makes itself.
local KINDS = { "character_main", "character_guns", "character_ammo", "character_armor", "character_trash" }

local function try(f)
  local ok, v = pcall(f)
  return ok and v or nil
end

local function things(p)
  local out = { items = {}, slots = {}, filters = {}, grid = {} }
  for _, kind in pairs(KINDS) do
    local inv = try(function() return p.get_inventory(defines.inventory[kind]) end)
      or try(function() return p.character.get_inventory(defines.inventory[kind]) end) -- (a player in a hub shows none of their own)
    for i = 1, inv and #inv or 0 do
      local s = inv[i]
      if s.valid_for_read then
        local key = kind:gsub("character_", "") .. ":" .. s.name
        out.items[key] = (out.items[key] or 0) + s.count
        if s.is_blueprint then out.items["label:" .. tostring(s.label)] = s.get_blueprint_entity_count() end
        if s.type == "ammo" then out.items["ammo left"] = s.ammo end
        for _, e in pairs(s.is_armor and s.grid and s.grid.equipment or {}) do
          out.grid[#out.grid + 1] = e.name .. "@" .. e.position.x .. "," .. e.position.y
        end
      end
      local f = kind == "character_main" and inv.get_filter(i)
      if f then out.filters[#out.filters + 1] = i .. "=" .. f.name end
    end
  end
  out.requests = try(function()
    local l = {}
    for _, s in pairs(p.get_requester_point().sections) do
      for _, f in pairs(s.filters) do
        if f.value then l[#l + 1] = s.group .. ":" .. f.value.name .. ">=" .. f.min end
      end
    end
    return l
  end)
  out.running = try(function() return p.character_running_speed_modifier end)
  return out
end

local function dump(tag)
  local o = { tick = game.tick, speed = game.speed, mods = script.active_mods, players = {}, characters = {}, seated = {}, robots = 0 }
  for _, p in pairs(game.players) do
    local r = things(p)
    r.name, r.surface, r.x, r.y = p.name, p.physical_surface.name, p.physical_position.x, p.physical_position.y
    r.controller = p.controller_type == defines.controllers.character and "character" or tostring(p.controller_type)
    r.health = try(function() return p.character.health end)
    r.vehicle = try(function() return p.vehicle.name end)
    r.hub = try(function() return p.hub ~= nil end)
    r.quick = {}
    for page = 1, 2 do
      for s = 1, 10 do
        local q = try(function() return p.get_quick_bar_slot(page, s) end)
        if q then r.quick[#r.quick + 1] = page .. ":" .. s .. "=" .. tostring(try(function() return q.filter.name.name or q.filter.name end)) end
      end
    end
    o.players[#o.players + 1] = r
  end
  for _, s in pairs(game.surfaces) do
    for _, c in pairs(s.find_entities_filtered({ type = "character" })) do
      local r = things(c)
      r.surface, r.x, r.y, r.owned = s.name, c.position.x, c.position.y, c.player ~= nil or c.associated_player ~= nil
      o.characters[#o.characters + 1] = r
    end
    for _, v in pairs(s.find_entities_filtered({ type = { "car", "spider-vehicle", "locomotive" } })) do
      local d = v.get_driver()
      if d then o.seated[#o.seated + 1] = v.name .. (d.object_name == "LuaEntity" and not d.player and " (nobody's)" or "") end
    end
    o.robots = o.robots + s.count_entities_filtered({ type = { "construction-robot", "logistic-robot" } })
  end
  helpers.write_file("dump-" .. tag .. ".json", helpers.table_to_json(o))
end

local function fill(p, c)
  c.clear_items_inside()
  local armor = c.get_inventory(defines.inventory.character_armor)[1]
  armor.set_stack({ name = "modular-armor" })
  for _, e in pairs({ "battery-equipment", "night-vision-equipment", "solar-panel-equipment" }) do armor.grid.put({ name = e }) end
  c.get_inventory(defines.inventory.character_guns)[1].set_stack({ name = "submachine-gun" })
  c.get_inventory(defines.inventory.character_ammo)[1].set_stack({ name = "firearm-magazine", count = 17, ammo = 4 })
  local m = c.get_inventory(defines.inventory.character_main)
  m[1].set_stack({ name = "iron-plate", count = 77 })
  m[5].set_stack({ name = "transport-belt", count = 50 })
  m[7].set_stack({ name = "blueprint" })
  m[7].set_blueprint_entities({ { entity_number = 1, name = "assembling-machine-1", position = { 0, 0 } }, { entity_number = 2, name = "inserter", position = { 2, 0 } } })
  m[7].label = "Mein Entwurf"
  m[#m].set_stack({ name = "coal", count = 33 })
  m.set_filter(12, "stone")
  p.force.technologies["logistic-robotics"].researched = true
  p.force.character_logistic_requests = true
  p.force.character_trash_slot_count = 20
  c.get_inventory(defines.inventory.character_trash)[1].set_stack({ name = "wood", count = 5 })
  local s = c.get_requester_point().add_section("Baustelle")
  s.filters = { { value = { type = "item", name = "inserter", quality = "normal", comparator = "=" }, min = 10 } }
  p.set_quick_bar_slot(1, 1, "iron-plate")
  p.set_quick_bar_slot(2, 3, "submachine-gun")
  c.character_running_speed_modifier = 0.25
  p.set_controller({ type = defines.controllers.character, character = c })
end

-- --test-save ... --test-arg read:<tag>: opened in Factorio alone, by its own player. play:<tag>: and played a little
-- (55 coal, some steps to the side), then saved as _autosave-<tag>.zip.
script.on_nth_tick(1, function()
  local what, tag = (not game.is_multiplayer() and script.test_arg or ""):match("^(%w+):(.*)$")
  if what ~= "read" and what ~= "play" then return end
  if storage.read_tag ~= tag then
    storage.read_tag, storage.read_at = tag, game.tick
  end
  local n = game.tick - storage.read_at
  if n == 0 then dump(tag .. "-0") end
  if n == 30 and what == "play" then
    for _, p in pairs(game.players) do
      if p.connected then
        p.insert({ name = "coal", count = 55 })
        p.teleport(p.physical_surface.find_non_colliding_position("character", { p.physical_position.x + 20, p.physical_position.y }, 60, 0.5))
      end
    end
  end
  if n == 60 then
    dump(tag)
    if what == "play" then game.auto_save(tag) end
  end
  if n == 90 then script.finish_test(true) end
end)

remote.add_interface("saves-in-place", {
  -- The save's player (a menu scene's, with no character) as someone who has played: `x`, `y` where they stand.
  fill = function(x, y)
    local p, f = game.get_player(1), game.surfaces[1]
    p.set_controller({ type = defines.controllers.god })
    game.tick_paused = false
    for _, c in pairs(f.find_entities_filtered({ type = "character" })) do c.destroy() end
    fill(p, f.create_entity({ name = "character", position = f.find_non_colliding_position("character", { x, y }, 60, 0.5), force = "player" }))
  end,
  dump = dump,
})
