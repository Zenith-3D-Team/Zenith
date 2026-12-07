-- A side-load, by parameters: P.belt, P.main (feed chance % a tick on the main belt's lanes), P.side (on each
-- side lane), P.both (a second side belt from the south), P.block (the main belt ends in a one-slot chest
-- emptied at random, else a void chest), P.curve (the side belt comes round a curve), P.under (the main belt's
-- joined tile is an underground entrance), P.tee (no belt behind the joined tile: two side belts, north and south).
local belt = P.belt or "transport-belt"
local m
if P.tee then
  m = run(6, 40, 8, "e", belt, "m")
elseif P.under then
  run(0, 40, 6, "e", belt, "m")
  put(P.under, 6, 40, "e", {type = "input"})
  put(P.under, 9, 40, "e", {type = "output"})
  run(10, 40, 4, "e", belt)
else
  m = run(0, 40, 14, "e", belt, "m")
end
if P.block then
  local _, c = sink(14, 40, "e", "chest", nil, "box")
  c.get_inventory(defines.inventory.chest).set_bar(2)
  V.block = 1
elseif P.loader then
  put(P.loader, 15, 40.5, "e", {centre = true, type = "input"})
  put("infinity-chest", 16, 40, "e").remove_unfiltered_items = true
else
  sink(14, 40, "e")
end
if P.curve then
  run(2, 36, 4, "e", belt, "sd")
  run(6, 36, 4, "s", belt)
else
  run(6, 35, 5, "s", belt, "sd")
end
if P.both or P.tee then run(6, 45, 5, "n", belt, "sd2") end
V.main, V.side = P.main or 6, P.side or 20
V.on = {1, 1, 1, 1}
V.two = (P.both or P.tee) and 1 or 0
V.tee = P.tee and 1 or 0
every(1, "if V.tee == 0 then for l = 1, 2 do if rnd('m' .. l, 100) < V.main then feed(E.m, l, 'steam-engine') end end end for l = 1, 2 do if V.on[l] == 1 and rnd('s' .. l, 100) < V.side then feed(E.sd, l, 'steam-engine') end if V.two == 1 and V.on[l + 2] == 1 and rnd('t' .. l, 100) < V.side then feed(E.sd2, l, 'steam-engine') end end")
every(40, "for k = 1, 4 do if rnd('o', 3) == 0 then V.on[k] = 1 - V.on[k] end end")
every(20, "if V.block == 1 and rnd('d', 6) == 0 then E.box.get_inventory(defines.inventory.chest).clear() end")
