-- Loaders against their belts (belt/p4-loader, plan P4): rows of loaders filling a belt from a chest (output) and
-- draining a belt into a chest (input), every tier the game has (1x2 `loader` type and `loader-1x1` alike), plus the
-- cases that break a loader's timing: an empty chest refilled, a full chest emptied, mixed items, a filter changed, a
-- second taker on the chest, stacking, quality, a backed-up belt. Every tick each named chest's item count goes to
-- script-output/<V.lfile>; the recorder has the lanes (loaders' own lanes too). All rows run east.
local f = game.forces.player
local Q = script.active_mods["quality"] ~= nil
V.chests, V.loaders, V.feed = {}, {}, {}
local BELT = {["loader"] = "transport-belt", ["fast-loader"] = "fast-transport-belt", ["express-loader"] = "express-transport-belt",
  ["turbo-loader"] = "turbo-transport-belt"}
-- every loader prototype there is, 1x2 and 1x1, with the belt of its speed
local tiers = {}
local speed_belt = {}
for name, p in pairs(prototypes.get_entity_filtered({{filter = "type", type = "transport-belt"}})) do
  speed_belt[math.floor(p.belt_speed * 256 + 0.5)] = name
end
for _, t in ipairs({"loader", "loader-1x1"}) do
  for name, p in pairs(prototypes.get_entity_filtered({{filter = "type", type = t}})) do
    local b = BELT[name] or speed_belt[math.floor(p.belt_speed * 256 + 0.5)]
    if b then tiers[#tiers + 1] = {name, t, b} end
  end
end
table.sort(tiers, function(a, b) return a[1] < b[1] end)
V.tiers = tiers
local function is1(name) return prototypes.entity[name].type == "loader-1x1" end
-- a loader whose belt end is the tile (x, y), going east: its chest end is behind (output) or in front (input)
local function loader(name, x, y, kind, lname)
  local e
  if is1(name) then
    e = S.create_entity({name = name, position = {x + 0.5, y + 0.5}, direction = DIR.e, type = kind, force = f})
  elseif kind == "output" then
    e = S.create_entity({name = name, position = {x - 1 + 1, y + 0.5}, direction = DIR.e, type = kind, force = f})
  else
    e = S.create_entity({name = name, position = {x + 1, y + 0.5}, direction = DIR.e, type = kind, force = f})
  end
  if not e then error("loader " .. name .. " at " .. x .. "," .. y) end
  e.update_connections()
  if lname then E[lname] = e V.loaders[#V.loaders + 1] = lname end
  return e
end
-- the chest a loader at x (its belt end) uses
local function chest_x(name, x, kind)
  if kind == "output" then return is1(name) and x - 1 or x - 2 end
  return is1(name) and x + 1 or x + 2
end
local function chest(kind, x, y, cname, items)
  local c = S.create_entity({name = kind, position = {x + 0.5, y + 0.5}, force = f})
  if kind == "infinity-chest" then
    if items then
      for i, it in ipairs(items) do c.set_infinity_container_filter(i, {name = it, count = 100, mode = "exactly"}) end
    else
      c.remove_unfiltered_items = true
    end
  end
  if cname then E[cname] = c V.chests[#V.chests + 1] = cname end
  return c
end
-- a fill row at y: the loader (name) out of a chest onto `n` belts from x = 4, a sink at the end (unless nosink)
local function fill(row, name, y, opts)
  opts = opts or {}
  local belt = opts.belt or BELT[name] or "express-transport-belt"
  for _, t in ipairs(tiers) do if t[1] == name then belt = opts.belt or t[3] end end
  local x0, n = 4, opts.n or 10
  local l = loader(name, x0 - 1, y, "output", row)
  -- (the loader's belt end is x0 - 1; its chest behind)
  local cx = chest_x(name, x0 - 1, "output")
  if opts.infinity then
    chest("infinity-chest", cx, y, row .. "_box", opts.items or {"iron-plate"})
  else
    chest("steel-chest", cx, y, row .. "_box")
    V.feed[#V.feed + 1] = {row .. "_box", opts.items or {{"iron-plate", 400}}, opts.once, opts.quality}
  end
  run(x0, y, n, "e", belt)
  if not opts.nosink then
    local sx = x0 + n
    loader(opts.sink or "express-loader", sx, y, "input")
    chest("infinity-chest", chest_x(opts.sink or "express-loader", sx, "input"), y, nil, nil)
  end
  return l
end
-- a drain row at y: an infinity source loader (or a script feed) onto n belts, the input loader `name` into a steel chest
-- (bar slots: fills, emptied by script at P.t_empty)
local function drain(row, name, y, opts)
  opts = opts or {}
  local belt = BELT[name] or "express-transport-belt"
  for _, t in ipairs(tiers) do if t[1] == name then belt = t[3] end end
  local x0, n = 4, opts.n or 10
  if opts.sparse then
    run(x0, y, n, "e", belt, row .. "_feed")
  else
    local src = opts.src or name
    loader(src, x0 - 1, y, "output")
    chest("infinity-chest", chest_x(src, x0 - 1, "output"), y, nil, opts.items or {"iron-plate"})
    run(x0, y, n, "e", belt)
  end
  local sx = x0 + n
  local l = loader(name, sx, y, "input", row)
  local c = chest("steel-chest", chest_x(name, sx, "input"), y, row .. "_box")
  c.get_inventory(defines.inventory.chest).set_bar(opts.bar or 3)
  return l
end
-- an inserter's power: a small pole on tile (px, py), an interface centred at (ex, ey)
local function power(px, py, ex, ey)
  put("small-electric-pole", px, py, "e")
  local e = put("electric-energy-interface", ex, ey, "e", {centre = true})
  e.power_production = 1e7 e.electric_buffer_size = 1e5
end
local y = 0
for _, t in ipairs(tiers) do
  fill("free_" .. t[1], t[1], y) y = y + 3
end
fill("infinity", "express-loader", y, {infinity = true}) y = y + 3
fill("packed", "express-loader", y, {nosink = true, n = 6}) y = y + 3
-- a backed-up lane with holes: a fast inserter takes from the last belt into an infinity chest that removes
fill("gap", "express-loader", y, {nosink = true, n = 6})
put("fast-inserter", 9, y + 1, "n", {name = "gap_ins"})
chest("infinity-chest", 9, y + 2, nil, nil)
power(10, y + 1, 12, y + 2) y = y + 4
fill("empty", "express-loader", y, {once = true, items = {{"iron-plate", 40}}}) y = y + 3
fill("mixed", "express-loader", y, {items = {{"iron-plate", 200}, {"copper-plate", 200}}}) y = y + 3
local fl = fill("filter", "express-loader", y, {items = {{"iron-plate", 200}, {"copper-plate", 200}}}) y = y + 3
local okf = pcall(function() fl.loader_filter_mode = "whitelist" end)
pcall(function() fl.set_filter(1, "iron-plate") end)
V.filter_api = okf
-- the same chest taken from by an inserter too (into a chest that removes)
fill("shared", "express-loader", y, {items = {{"iron-plate", 400}}})
put("fast-inserter", 1, y + 1, "n", {name = "shared_ins"})
chest("infinity-chest", 1, y + 2, nil, nil)
power(0, y + 1, -2, y + 2) y = y + 4
local sl = fill("stack", "express-loader", y) y = y + 3
V.stack_api = pcall(function() sl.loader_belt_stack_size_override = 4 end)
V.stack_proto = select(2, pcall(function() return sl.prototype.max_belt_stack_size end))
if Q then fill("quality", "express-loader", y, {quality = "rare"}) y = y + 3 end
-- drains
for _, t in ipairs(tiers) do
  drain("drain_" .. t[1], t[1], y) y = y + 3
end
drain("drain_sparse", "express-loader", y, {sparse = true})
every(7, "feed(E.drain_sparse_feed, 1, 'iron-plate')")
every(11, "feed(E.drain_sparse_feed, 2, 'iron-plate')") y = y + 3
local dfl = drain("drain_filter", "express-loader", y, {items = {"iron-plate", "copper-plate"}}) y = y + 3
pcall(function() dfl.loader_filter_mode = "whitelist" end)
pcall(function() dfl.set_filter(1, "iron-plate") end)
V.t0 = game.tick
local t_empty, t_refill, t_filter = (P.t_empty or 1500), (P.t_refill or 900), (P.t_filter or 1200)
V.t_empty, V.t_refill, V.t_filter = V.t0 + t_empty, V.t0 + t_refill, V.t0 + t_filter
-- the chests topped up every 20 ticks (an "once" row gets its items at the build and at t_refill)
for _, r in ipairs(V.feed) do
  local c = E[r[1]]
  for _, it in ipairs(r[2]) do c.insert({name = it[1], count = it[2], quality = r[4]}) end
end
every(20, [=[for _, r in ipairs(V.feed) do
  if not r[3] then
    local c = E[r[1]]
    for _, it in ipairs(r[2]) do
      local need = it[2] - c.get_item_count(it[1])
      if need > 0 then c.insert({name = it[1], count = need, quality = r[4]}) end
    end
  end
end]=])
-- loaders and the force's belt stack bonus (inserters' stacking): set late, to see whether any loader stacks after it
V.t_stack = V.t0 + (P.t_stack or 2200)
at(V.t_stack, "game.forces.player.belt_stack_size_bonus = 3 mark('stack bonus 3')")
at(V.t_refill, "E.empty_box.insert({name = 'iron-plate', count = 40}) mark('refill')")
at(V.t_filter, "pcall(function() E.filter.set_filter(1, 'copper-plate') end) mark('filter copper')")
at(V.t_empty, [=[for _, n in ipairs(V.chests) do if string.sub(n, 1, 6) == 'drain_' then E[n].clear_items_inside() end end mark('drains emptied')]=])
V.lfile = P.lfile or "loaders.txt"
helpers.write_file(V.lfile, "", false)
every(1, [=[local out = {game.tick}
for _, n in ipairs(V.chests) do out[#out + 1] = E[n].get_item_count() end
helpers.write_file(V.lfile, table.concat(out, " ") .. "\n", true)]=])
local info = {quality = Q, chests = V.chests, filter_api = V.filter_api, stack_api = V.stack_api, stack_proto = tostring(V.stack_proto),
  t_stack = V.t_stack, t0 = V.t0, t_empty = V.t_empty, t_refill = V.t_refill, t_filter = V.t_filter, loaders = {}}
for _, n in ipairs(V.loaders) do
  local l = E[n]
  local lines = {}
  for i = 1, l.get_max_transport_line_index() do
    local tl = l.get_transport_line(i)
    local ok, tsl = pcall(function() return tl.total_segment_length end)
    lines[#lines + 1] = {i, tl.line_length, ok and tsl or -1}
  end
  -- the belt in front of a filling loader / behind a draining one
  local nb = {}
  local ok, nbs = pcall(function() return l.belt_neighbours end)
  if ok and nbs then
    for _, side in ipairs({"inputs", "outputs"}) do
      for _, o in ipairs(nbs[side] or {}) do
        local ls = {}
        for i = 1, 2 do
          local tl = o.get_transport_line(i)
          local ok2, tsl = pcall(function() return tl.total_segment_length end)
          ls[#ls + 1] = {i, tl.line_length, ok2 and tsl or -1}
        end
        nb[#nb + 1] = {side, o.unit_number, o.name, ls}
      end
    end
  end
  info.loaders[#info.loaders + 1] = {n, l.unit_number, l.name, l.type, l.loader_type, math.floor(l.prototype.belt_speed * 256 + 0.5), lines, nb,
    l.loader_container and l.loader_container.name or ""}
end
return helpers.table_to_json(info)
