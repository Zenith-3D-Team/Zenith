-- Machine chains for the bridge's machine schedule (belt/p5-mach, plan P5): machines whose products an inserter
-- puts on a belt (rows "ins" ... "west"), and inserters that take from a moving belt into a machine (rows "take*").
-- Every tick each machine's crafting progress, products finished, status, input and output counts, and each
-- inserter's hand (count, position, status) go to script-output/<V.mfile>; the recorder has the lanes.
-- Things that break a chain's timing happen at set ticks after the build (P.t_*): a brownout for every machine,
-- an ingredient stop, a speed module put in, a recipe change. Quality rows only with the quality mod.
local f = game.forces.player
f.belt_stack_size_bonus = 3
for _, r in ipairs({"copper-cable", "iron-gear-wheel", "iron-plate", "electronic-circuit"}) do
  if f.recipes[r] then f.recipes[r].enabled = true end
end
local Q = script.active_mods["quality"] ~= nil
local SA = script.active_mods["space-age"] ~= nil
V.mach, V.ins, V.feed = {}, {}, {}
local function machine(name, kind, x, y, recipe, quality)
  local e = S.create_entity({name = kind, position = {x + 0.5, y + 0.5}, force = f, quality = quality,
    create_build_effect_smoke = false})
  if recipe and kind ~= "electric-furnace" then e.set_recipe(recipe) end
  D.named[name] = e
  V.mach[#V.mach + 1] = name
  return e
end
local function hand(name, kind, x, y, dir)
  local e = put(kind, x, y, dir, {name = name})
  V.ins[#V.ins + 1] = name
  return e
end
-- An output row at y: the machine on tiles (4..6, y..y+2), its inserter at (5, y+3) taking from the machine
-- (north) and dropping south on (5, y+4); its ingredients put in by script (V.feed) so only the output side
-- counts. layout: "e" a belt east past the drop, "w" west, "s" south away from the hand, "curve" west to east
-- then turning south at the drop tile.
local function out_row(name, y, ins, layout, recipe, opts)
  opts = opts or {}
  local m = machine(name, opts.kind or "assembling-machine-2", 5, y + 1, recipe or "copper-cable", opts.quality)
  hand(name .. "_o", ins, 5, y + 3, "n")
  local by = y + 4
  if layout == "e" then
    if opts.busy then source(0, by, "e", "iron-ore") run(1, by, 11, "e") else run(0, by, 12, "e") end
    if opts.chest then
      local _, c = sink(12, by, "e", "chest", nil, name .. "_box")
      c.get_inventory(defines.inventory.chest).set_bar(2)
      c.insert({name = "copper-cable", count = 150})
    else
      sink(12, by, "e")
    end
  elseif layout == "w" then
    run(12, by, 12, "w") sink(0, by, "w")
  elseif layout == "s" then
    run(5, by, 4, "s") sink(5, by + 4, "s")
  elseif layout == "curve" then
    run(0, by, 5, "e") run(5, by, 4, "s") sink(5, by + 4, "s")
  end
  V.feed[#V.feed + 1] = {name, opts.items or {{"copper-plate", 10}}, opts.starve}
  return m
end
-- An input row at y: a belt going east on y carrying `item` (fed packed from a loader, or sparse by script), an
-- inserter at (5, y+1) taking from it (north) into the machine on (4..6, y+2..y+4); the machine's output taken
-- by an output inserter at (5, y+5) onto a belt to a sink.
local function in_row(name, y, ins, kind, recipe, item, sparse)
  if sparse then
    run(0, y, 12, "e", nil, name .. "_feed") sink(12, y, "e")
    every(sparse, string.format("feed(E[%q], 1, %q) feed(E[%q], 2, %q)", name .. "_feed", item, name .. "_feed", item))
  else
    source(0, y, "e", item) run(1, y, 11, "e") sink(12, y, "e")
  end
  machine(name, kind, 5, y + 3, recipe)
  hand(name .. "_i", ins, 5, y + 1, "n")
  hand(name .. "_o", "fast-inserter", 5, y + 5, "n")
  run(0, y + 6, 12, "e") sink(12, y + 6, "e")
end
out_row("ins", 0, "inserter", "e")
out_row("fast", 10, "fast-inserter", "e")
out_row("bulk", 20, "bulk-inserter", "e")
if SA then out_row("stack", 30, "stack-inserter", "e") end
out_row("busy", 40, "fast-inserter", "e", nil, {busy = true})
out_row("packed", 50, "fast-inserter", "e", nil, {chest = true})
out_row("south", 60, "fast-inserter", "s")
out_row("curve", 70, "fast-inserter", "curve")
out_row("west", 80, "fast-inserter", "w")
out_row("starve", 90, "fast-inserter", "e", nil, {starve = true})
out_row("module", 100, "fast-inserter", "e")
out_row("recipe", 110, "fast-inserter", "e", nil, {items = {{"copper-plate", 10}, {"iron-plate", 10}}})
out_row("furn", 120, "fast-inserter", "e", nil, {kind = "electric-furnace", items = {{"iron-ore", 10}}})
if Q then
  out_row("qmach", 130, "fast-inserter", "e", nil, {quality = "rare"})
  local qm = out_row("qmod", 140, "fast-inserter", "e", "iron-gear-wheel", {items = {{"iron-plate", 10}}})
  qm.get_module_inventory().insert({name = "quality-module", count = 2})
end
in_row("take", 150, "fast-inserter", "electric-furnace", nil, "iron-ore")
in_row("takeslow", 160, "inserter", "assembling-machine-2", "copper-cable", "copper-plate")
in_row("takesparse", 170, "fast-inserter", "electric-furnace", nil, "iron-ore", 45)
in_row("takebulk", 180, "bulk-inserter", "assembling-machine-2", "iron-gear-wheel", "iron-plate")
-- power: an interface and a substation every row, all one network; a brownout cuts every interface at once
V.eei = {}
for y = 0, 180, 10 do
  put("substation", 9, y + 2.5, "e", {centre = true})
  local e = put("electric-energy-interface", 15, y + 2.5, "e", {centre = true})
  e.power_production = 1e6
  e.electric_buffer_size = 1e4
  V.eei[#V.eei + 1] = e
end
-- the script feeds: every 20 ticks each output row's machine topped up to 20 of each ingredient (a starve row stops)
V.t0 = game.tick
local t_low, t_starve, t_mod, t_recipe = (P.t_low or 1800), (P.t_starve or 1200), (P.t_mod or 2400), (P.t_recipe or 3000)
V.t_low, V.t_starve, V.t_mod, V.t_recipe = V.t0 + t_low, V.t0 + t_starve, V.t0 + t_mod, V.t0 + t_recipe
every(20, [=[for _, r in ipairs(V.feed) do
  local m = E[r[1]]
  local stop = r[3] and game.tick >= V.t_starve and game.tick < V.t_starve + 400
  if m and m.valid and not stop then
    local inv = m.get_inventory(m.type == "furnace" and defines.inventory.furnace_source or defines.inventory.crafter_input)
    for _, it in ipairs(r[2]) do
      local need = 20 - inv.get_item_count(it[1])
      if need > 0 and (m.type == "furnace" or m.get_recipe()) then pcall(m.insert, {name = it[1], count = need}) end
    end
  end
end]=])
-- the brownout: every interface at 1500 J a tick (each row needs ~3,500) for 300 ticks
at(V.t_low, "for _, e in ipairs(V.eei) do e.power_production = 1500 end mark('brownout')")
at(V.t_low + 300, "for _, e in ipairs(V.eei) do e.power_production = 1e6 end mark('power back')")
at(V.t_mod, "E.module.get_module_inventory().insert({name = 'speed-module', count = 2}) mark('module in')")
at(V.t_recipe, "E.recipe.set_recipe('iron-gear-wheel') mark('recipe changed')")
V.mfile = P.mfile or "mach.txt"
helpers.write_file(V.mfile, "", false)
every(1, [=[local out = {}
local CI, CO = defines.inventory.crafter_input, defines.inventory.crafter_output
local FS, FR = defines.inventory.furnace_source, defines.inventory.furnace_result
for _, n in ipairs(V.mach) do
  local e = E[n]
  local fur = e.type == "furnace"
  local i, o = e.get_inventory(fur and FS or CI), e.get_inventory(fur and FR or CO)
  out[#out + 1] = string.format("%d m %s %.17g %d %d %d %d %d %.6g", game.tick, n, e.crafting_progress, e.products_finished, e.status,
    e.is_crafting() and 1 or 0, i and i.get_item_count() or -1, o and o.get_item_count() or -1, e.crafting_speed)
end
for _, n in ipairs(V.ins) do
  local e = E[n]
  local h = e.held_stack
  local p = e.held_stack_position
  out[#out + 1] = string.format("%d i %s %d %.5f %.5f %d", game.tick, n, h.valid_for_read and h.count or 0, p.x, p.y, e.status)
end
helpers.write_file(V.mfile, table.concat(out, "\n") .. "\n", true)]=])
local info = {mods = {quality = Q, space_age = SA}, mach = {}, ins = {}}
for _, n in ipairs(V.mach) do
  local e = E[n]
  local r = e.get_recipe and e.get_recipe()
  info.mach[#info.mach + 1] = {n, e.unit_number, e.name, r and r.name or "", r and r.energy or 0, e.crafting_speed, e.quality and e.quality.name or ""}
end
for _, n in ipairs(V.ins) do
  local e = E[n]
  local pr = e.prototype
  local q = e.quality
  info.ins[#info.ins + 1] = {n, e.unit_number, e.name, e.pickup_position.x, e.pickup_position.y, e.drop_position.x, e.drop_position.y,
    e.pickup_target and e.pickup_target.unit_number or 0, e.drop_target and e.drop_target.unit_number or 0,
    pr.get_inserter_rotation_speed(q), pr.get_inserter_extension_speed(q), 0,
    e.position.x, e.position.y}
end
local st = {}
for k, v in pairs(defines.entity_status) do st[tostring(v)] = k end
info.status = st
info.t0, info.t_low, info.t_starve, info.t_mod, info.t_recipe = V.t0, V.t_low, V.t_starve, V.t_mod, V.t_recipe
return helpers.table_to_json(info)
