-- Inserters and belts, one swing at a time (belt/hand-puts, tools/belt_live/hand.py): rows of one inserter each.
-- Put rows: an infinity chest north of the hand, a belt at its drop tile in every shape; take rows: a belt north of
-- the hand, a chest that deletes south of it. scenes/hand_rec.lua records the hands. Set ticks after the build: a
-- brownout (V.t_low, 400 ticks) and the capacity bonuses (V.t_cap).
local f = game.forces.player
local Q = script.active_mods["quality"] ~= nil
local SA = script.active_mods["space-age"] ~= nil
V.rows = {}
local function chest(x, y, item)
  local c = put("infinity-chest", x, y, "n")
  if item then
    c.infinity_container_filters = {{index = 1, name = item, count = 100, mode = "exactly"}}
  else
    c.remove_unfiltered_items = true
  end
  return c
end
local function ins(name, kind, x, y, quality, dir)
  local e = S.create_entity({name = kind, position = {x + 0.5, y + 0.5}, direction = dir or defines.direction.north, force = f,
    quality = quality, create_build_effect_smoke = false})
  if kind == "burner-inserter" then e.get_fuel_inventory().insert({name = "coal", count = 5}) end
  E[name] = e
  V.rows[#V.rows + 1] = {name, e.unit_number}
  return e
end
-- A put row at y: chest (5, y), hand (5, y + 1) (a long hand: chest (5, y - 1), drop (5, y + 3)), belt at the drop tile.
local function put_row(name, y, kind, layout, o)
  o = o or {}
  local long = kind == "long-handed-inserter"
  local by = y + (long and 3 or 2)
  if o.source == "ground" then
    every(o.every or 50, "S.spill_item_stack({position = {5.5, " .. (y + 0.5) .. "}, stack = {name = 'iron-plate', count = 1}})")
  elseif o.source == "belt" then
    source(0, y, "e", "iron-plate")
    run(1, y, 11, "e")
    sink(12, y, "e")
  else
    chest(5, long and y - 1 or y, o.item or "iron-plate")
  end
  local belt = o.belt or "transport-belt"
  if layout == "e" then
    run(0, by, 12, "e", belt) sink(12, by, "e")
  elseif layout == "w" then
    run(12, by, 13, "w", belt) sink(-1, by, "w")
  elseif layout == "s" then
    run(5, by, 6, "s", belt) sink(5, by + 6, "s")
  elseif layout == "curve" then
    run(0, by, 5, "e", belt) run(5, by, 6, "s", belt) sink(5, by + 6, "s")
  elseif layout == "ug_in" then
    run(0, by, 5, "e", belt) put("underground-belt", 5, by, "e", {type = "input"}) put("underground-belt", 8, by, "e", {type = "output"})
    run(9, by, 3, "e", belt) sink(12, by, "e")
  elseif layout == "ug_out" then
    run(0, by, 2, "e", belt) put("underground-belt", 2, by, "e", {type = "input"}) put("underground-belt", 5, by, "e", {type = "output"})
    run(6, by, 6, "e", belt) sink(12, by, "e")
  elseif layout == "split" then
    run(0, by, 5, "e", belt) run(0, by + 1, 5, "e", belt)
    put("splitter", 5.5, by + 1, "e", {centre = true})
    run(6, by, 6, "e", belt) run(6, by + 1, 6, "e", belt) sink(12, by, "e") sink(12, by + 1, "e")
  end
  -- traffic on the drop belt from its start: "sparse" an item now and then on both lanes, "dense" nearly packed
  if o.busy then
    local first = S.find_entities_filtered({position = {layout == "w" and 12.5 or 0.5, by + 0.5}, type = "transport-belt"})[1]
    E[name .. "_b"] = first
    if o.busy == "sparse" then
      every(1, "if rnd('" .. name .. "', 24) == 0 then feed(E." .. name .. "_b, 1, 'copper-plate') end if rnd('" .. name .. "x', 24) == 0 then feed(E."
        .. name .. "_b, 2, 'copper-plate') end")
    else
      every(1, "if rnd('" .. name .. "', 9) ~= 0 then feed(E." .. name .. "_b, 1, 'copper-plate') end if rnd('" .. name .. "x', 9) ~= 0 then feed(E."
        .. name .. "_b, 2, 'copper-plate') end")
    end
  end
  return ins(name, kind, 5, y + 1, o.quality)
end
-- A take row at y: belt (0..12, y) east, hand (5, y + 1), deleting chest (5, y + 2) (a long hand: belt at y - 1, chest y + 3).
local function take_row(name, y, kind, density, o)
  o = o or {}
  local long = kind == "long-handed-inserter"
  local by = long and y - 1 or y
  local l = run(0, by, 12, "e", o.belt)
  sink(12, by, "e")
  E[name .. "_b"] = l[1]
  if density == "packed" then
    every(1, "feed(E." .. name .. "_b, 1, 'iron-plate') feed(E." .. name .. "_b, 2, 'iron-plate')")
  else
    every(1, "if rnd('" .. name .. "', 30) == 0 then feed(E." .. name .. "_b, 1, 'iron-plate') end if rnd('" .. name .. "x', 30) == 0 then feed(E."
      .. name .. "_b, 2, 'iron-plate') end")
  end
  chest(5, long and y + 3 or y + 2, nil)
  return ins(name, kind, 5, y + 1, o.quality)
end

local y = 0
local function nxt() y = y + 12 return y end
put_row("p_burner", nxt(), "burner-inserter", "e")
put_row("p_basic", nxt(), "inserter", "e")
put_row("p_long", nxt(), "long-handed-inserter", "e")
put_row("p_fast", nxt(), "fast-inserter", "e")
put_row("p_bulk", nxt(), "bulk-inserter", "e")
if SA then put_row("p_stack", nxt(), "stack-inserter", "e") end
if Q then put_row("p_fast_rare", nxt(), "fast-inserter", "e", {quality = "rare"}) put_row("p_fast_leg", nxt(), "fast-inserter", "e", {quality = "legendary"}) end
put_row("p_w", nxt(), "fast-inserter", "w")
put_row("p_s", nxt(), "fast-inserter", "s")
put_row("p_curve", nxt(), "fast-inserter", "curve")
put_row("p_ugin", nxt(), "fast-inserter", "ug_in")
put_row("p_ugout", nxt(), "fast-inserter", "ug_out")
put_row("p_split", nxt(), "fast-inserter", "split")
put_row("p_fastbelt", nxt(), "fast-inserter", "e", {belt = "fast-transport-belt"})
put_row("p_sparse", nxt(), "fast-inserter", "e", {busy = "sparse"})
put_row("p_dense", nxt(), "fast-inserter", "e", {busy = "dense"})
put_row("p_dense_basic", nxt(), "inserter", "e", {busy = "dense"})
put_row("p_dense_w", nxt(), "fast-inserter", "w", {busy = "dense"})
put_row("p_ground", nxt(), "fast-inserter", "e", {source = "ground"})
put_row("p_belt", nxt(), "fast-inserter", "e", {source = "belt"})
-- The other three facings (a hand facing east picks east and drops west): the drawn hand's lift is always up the screen.
do
  local y1 = nxt()
  chest(6, y1 + 1, "iron-plate") run(4, y1 - 2, 8, "s") sink(4, y1 + 6, "s")
  ins("p_dir_e", "fast-inserter", 5, y1 + 1, nil, defines.direction.east)
  local y2 = nxt()
  chest(4, y2 + 1, "iron-plate") run(6, y2 - 2, 8, "s") sink(6, y2 + 6, "s")
  ins("p_dir_w", "inserter", 5, y2 + 1, nil, defines.direction.west)
  local y3 = nxt()
  chest(5, y3 + 2, "iron-plate") run(0, y3, 12, "e") sink(12, y3, "e")
  ins("p_dir_s", "bulk-inserter", 5, y3 + 1, nil, defines.direction.south)
end
take_row("t_basic", nxt(), "inserter", "packed")
take_row("t_fast", nxt(), "fast-inserter", "packed")
take_row("t_fast_sparse", nxt(), "fast-inserter", "sparse")
take_row("t_basic_sparse", nxt(), "inserter", "sparse")
take_row("t_long", nxt(), "long-handed-inserter", "packed")
take_row("t_bulk", nxt(), "bulk-inserter", "packed")
take_row("t_bulk_sparse", nxt(), "bulk-inserter", "sparse")
if SA then take_row("t_stack", nxt(), "stack-inserter", "packed") end
take_row("t_fastbelt", nxt(), "fast-inserter", "packed", {belt = "fast-transport-belt"})
V.eei = {}
local eei = put("electric-energy-interface", -6, 10, "n")
eei.power_production = 1e6
eei.electric_buffer_size = 1e9
V.eei[1] = eei
for yy = 10, y + 12, 12 do put("substation", -2, yy, "n") end
V.t0 = game.tick
V.t_low, V.t_cap = V.t0 + (P.t_low or 2400), V.t0 + (P.t_cap or 3600)
at(V.t_low, "for _, e in ipairs(V.eei) do e.power_production = (P.low or 6000) e.electric_buffer_size = (P.low or 6000) end mark('brownout')")
at(V.t_low + 400, "for _, e in ipairs(V.eei) do e.power_production = 1e6 e.electric_buffer_size = 1e9 end mark('power back')")
at(V.t_cap, "local f = game.forces.player f.inserter_stack_size_bonus = 2 f.bulk_inserter_capacity_bonus = 7 mark('capacity bonus')")
if SA then f.belt_stack_size_bonus = 3 end
return helpers.table_to_json({rows = V.rows, t0 = V.t0, t_low = V.t_low, t_cap = V.t_cap, mods = {quality = Q, space_age = SA}})
