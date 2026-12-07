-- One splitter: two input belts with random sparse feeds on each lane (in bursts), two short output belts
-- that end in loaders and one-slot chests (10 steam engines fill one) emptied at random, so each output backs
-- up to the splitter and frees again at its own times.
local belt, spl = BELT or "transport-belt", SPLITTER or "splitter"
run(0, -1, 10, "e", belt, "ia")
run(0, 0, 10, "e", belt, "ib")
put(spl, 10.5, 0, "e", {centre = true, name = "sp"})
run(11, -1, 4, "e", belt)
run(11, 0, 4, "e", belt)
local _, c1 = sink(15, -1, "e", "chest", LOADER, "box1")
local _, c2 = sink(15, 0, "e", "chest", LOADER, "box2")
c1.get_inventory(defines.inventory.chest).set_bar(2)
c2.get_inventory(defines.inventory.chest).set_bar(2)
V.on = {1, 1, 1, 1}
V.rate = RATE or 12
every(1, "for k = 1, 4 do if V.on[k] == 1 and rnd('f' .. k, 100) < V.rate then feed(k <= 2 and E.ia or E.ib, (k - 1) % 2 + 1, 'steam-engine') end end")
every(60, "for k = 1, 4 do if rnd('o', 4) == 0 then V.on[k] = 1 - V.on[k] end end")
every(15, "if rnd('d', 5) == 0 then E.box1.get_inventory(defines.inventory.chest).clear() end if rnd('d', 5) == 0 then E.box2.get_inventory(defines.inventory.chest).clear() end")
