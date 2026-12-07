-- Which item an inserter takes off a belt (belt-predict P5 client half, fix round): rows of an inserter feeding a
-- machine from a belt, one thing changed a row (belt speed, flowing / standing / sparse, the belt across the hand
-- (east or west), running towards or away from it (long-handed, straight), a curve at the pickup, the inserter's
-- kind). Station M of the belt truth track is rows "m_cable" and "m_furn" (fast belts flowing packed east, fast
-- inserters south of them). Every tick each row's hand is looked at; on the tick its count goes up (a take) the
-- last 3 ticks of its pickup belt's items (both lanes: uid, line, line position, map position) and the last 16
-- hand positions go to script-output/<V.tfile>. Published Lua API only.
local f = game.forces.player
for _, r in ipairs({"copper-cable", "iron-gear-wheel"}) do
  if f.recipes[r] then f.recipes[r].enabled = true end
end
V.rows = {}
local function machine(kind, x, y, recipe)
  local e = S.create_entity({name = kind, position = {x + 0.5, y + 0.5}, force = f, create_build_effect_smoke = false})
  if recipe and kind ~= "electric-furnace" then e.set_recipe(recipe) end
  return e
end
-- A row at y: the pickup belt on row y (or the column for "towards"/"away"), the inserter at (5, y + 1) facing north
-- (picking at (5, y), or (5, y - 1) for long-handed), the machine on (4..6, y + 2..y + 4), its output taken by an
-- output inserter at (5, y + 5) onto a belt to a sink.
local function row(name, y, o)
  local belt, item = o.belt or "fast-transport-belt", o.item or "copper-plate"
  local layout = o.layout or "e"
  -- (the pickup belt's row: y - 1 for a long-handed hand across)
  local by = y + (o.dy or 0)
  if layout == "e" then
    if o.sparse then
      run(0, by, 12, "e", belt, name .. "_feed")
      every(o.sparse, string.format("feed(E[%q], 1, %q) feed(E[%q], 2, %q)", name .. "_feed", item, name .. "_feed", item))
    else
      source(0, by, "e", item) run(1, by, 11, "e", belt)
    end
    if not o.standing then sink(12, by, "e") end
  elseif layout == "w" then
    source(12, y, "w", item) run(11, y, 11, "w", belt) sink(0, y, "w")
  elseif layout == "curve" then
    -- west to east on row y up to x 4, turning north at (5, y), north to (5, y - 5), east to a sink
    source(0, y, "e", item) run(1, y, 4, "e", belt) run(5, y, 5, "n", belt) run(5, y - 5, 6, "e", belt) sink(11, y - 5, "e")
  elseif layout == "towards" then
    -- a column going south through (5, y - 1) into (5, y), which turns east (long-handed picks at (5, y - 1))
    source(5, y - 7, "s", item) run(5, y - 6, 6, "s", belt) run(5, y, 6, "e", belt) sink(11, y, "e")
  elseif layout == "away" then
    -- row y west to east into (5, y), which turns north, through (5, y - 1) and on north, then east to a sink
    source(0, y, "e", item) run(1, y, 4, "e", belt) run(5, y, 6, "n", belt) run(5, y - 6, 6, "e", belt) sink(11, y - 6, "e")
  end
  machine(o.kind or "assembling-machine-2", 5, y + 3, o.recipe or "copper-cable")
  local h = put(o.ins or "fast-inserter", 5, y + 1, "n", {name = name})
  put("fast-inserter", 5, y + 5, "n")
  run(0, y + 6, 12, "e") sink(12, y + 6, "e")
  V.rows[#V.rows + 1] = name
  return h
end
local y = 0
local function nexty(pre) y = y + (pre or 0) local v = y y = y + 10 return v end
row("m_cable", nexty(), {})
row("m_furn", nexty(), {kind = "electric-furnace", item = "iron-ore"})
row("yellow", nexty(), {belt = "transport-belt"})
row("express", nexty(), {belt = "express-transport-belt"})
row("basic", nexty(), {ins = "inserter"})
row("bulk", nexty(), {ins = "bulk-inserter", recipe = "iron-gear-wheel", item = "iron-plate"})
row("standing", nexty(), {standing = true})
row("sparse", nexty(), {sparse = 30})
row("west", nexty(), {layout = "w"})
row("curve", nexty(7), {layout = "curve"})
row("long_across", nexty(2), {ins = "long-handed-inserter", dy = -1})
row("towards", nexty(9), {layout = "towards", ins = "long-handed-inserter"})
row("away", nexty(8), {layout = "away", ins = "long-handed-inserter"})
row("furn_yellow", nexty(), {kind = "electric-furnace", item = "iron-ore", belt = "transport-belt"})
row("furn_standing", nexty(), {kind = "electric-furnace", item = "iron-ore", standing = true})
-- (the long-handed rows' pickup is 2 tiles out: across on row y - 1 for "long_across")
-- power: one big interface and a substation every 10 rows' worth
local eei = put("electric-energy-interface", -9, 2, "e")
eei.power_production = 1e9
eei.electric_buffer_size = 1e9
for yy = -10, y + 4, 9 do put("substation", -4, yy, "e") end
V.tfile = P.tfile or "takes.txt"
helpers.write_file(V.tfile, "", false)
-- per row: the last 3 ticks' belt lines and the last 16 hand positions; written on a take
V.hist = {}
every(1, [=[local out = {}
for _, n in ipairs(V.rows) do
  local e = E[n]
  local h = e.held_stack
  local cnt = h.valid_for_read and h.count or 0
  local hp = e.held_stack_position
  local pt = e.pickup_target
  local items = {}
  if pt and pt.valid and pt.get_max_transport_line_index then
    for li = 1, pt.get_max_transport_line_index() do
      local line = pt.get_transport_line(li)
      for _, it in ipairs(line.get_detailed_contents()) do
        local mp = line.get_line_item_position(it.position)
        items[#items + 1] = string.format("%d:%d:%.5f:%.5f:%.5f", it.unique_id, li, it.position, mp.x, mp.y)
      end
    end
  end
  local hs = V.hist[n]
  if not hs then hs = {c = 0, belt = {}, hand = {}} V.hist[n] = hs end
  table.insert(hs.belt, string.format("%d %s", game.tick, table.concat(items, " ")))
  if #hs.belt > 3 then table.remove(hs.belt, 1) end
  table.insert(hs.hand, string.format("%.5f,%.5f,%d", hp.x, hp.y, e.status))
  if #hs.hand > 16 then table.remove(hs.hand, 1) end
  if cnt > hs.c then
    out[#out + 1] = string.format("T %d %s %d %d", game.tick, n, hs.c, cnt)
    for _, b in ipairs(hs.belt) do out[#out + 1] = "B " .. b end
    out[#out + 1] = "H " .. table.concat(hs.hand, " ")
  end
  hs.c = cnt
end
if #out > 0 then helpers.write_file(V.tfile, table.concat(out, "\n") .. "\n", true) end]=])
local info = {rows = {}}
for _, n in ipairs(V.rows) do
  local e = E[n]
  local pt = e.pickup_target
  info.rows[#info.rows + 1] = {n, e.name, e.pickup_position.x, e.pickup_position.y, e.position.x, e.position.y,
    pt and pt.name or "", pt and pt.type or "", pt and pt.direction or -1, pt and pt.unit_number or 0}
end
return helpers.table_to_json(info)
