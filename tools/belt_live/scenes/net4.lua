-- Four belts through six splitters (rows 0-1 and 2-3, then 1-2, then 0-1 and 2-3, then 1-2), two belts between
-- stages; random feeds in bursts on all eight input lanes (P.rate % a tick), four output belts ending in loaders
-- and one-slot chests emptied at random (P.clear fifths every 15 ticks), so the network backs up and frees.
local belt, spl = P.belt or "transport-belt", P.splitter or "splitter"
local stages = {{0, 2}, {1}, {0, 2}, {1}}
local x = 4
for y = 0, 3 do run(0, y, 4, "e", belt, "in" .. y) end
for _, rows in ipairs(stages) do
  local used = {}
  for _, y in ipairs(rows) do
    put(spl, x + 0.5, y + 1, "e", {centre = true})
    used[y] = true used[y + 1] = true
  end
  for y = 0, 3 do if not used[y] then put(belt, x, y, "e") end end
  for y = 0, 3 do run(x + 1, y, 2, "e", belt) end
  x = x + 3
end
for y = 0, 3 do
  local _, c = sink(x, y, "e", "chest", nil, "box" .. y)
  c.get_inventory(defines.inventory.chest).set_bar(2)
end
V.on = {1, 1, 1, 1, 1, 1, 1, 1}
V.rate = P.rate or 30
V.clear = P.clear or 2
V.kinds = P.kinds or {"steam-engine"}
every(1, "for k = 1, 8 do if V.on[k] == 1 and rnd('f' .. k, 100) < V.rate then local l = E['in' .. math.floor((k - 1) / 2)].get_transport_line((k - 1) % 2 + 1) if l.can_insert_at_back() then l.insert_at_back({name = V.kinds[rnd('k', #V.kinds) + 1], count = 1}) end end end")
every(90, "for k = 1, 8 do if rnd('o', 4) == 0 then V.on[k] = 1 - V.on[k] end end")
every(15, "for y = 0, 3 do if rnd('d', 5) < V.clear then E['box' .. y].get_inventory(defines.inventory.chest).clear() end end")
