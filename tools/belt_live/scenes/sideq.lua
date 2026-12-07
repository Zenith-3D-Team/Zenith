-- A side belt onto a main belt that backs up from its end: the main belt ends 3 belts past the junction in a
-- loader and a one-slot chest (10 steam engines fill it) that a snippet empties at random; sparse random
-- feeds on the main belt's near lane and on both side lanes.
local m = run(0, 40, 10, "e", nil, "m")
local l, c = sink(10, 40, "e", "chest", nil, "box")
c.get_inventory(defines.inventory.chest).set_bar(2)
run(6, 34, 6, "s", nil, "sd")
every(1, "if rnd('a', 100) < 5 then feed(E.m, 1, 'steam-engine') end if rnd('b', 100) < 4 then feed(E.sd, 1, 'steam-engine') end if rnd('c', 100) < 4 then feed(E.sd, 2, 'steam-engine') end")
every(20, "if rnd('d', 8) == 0 then E.box.get_inventory(defines.inventory.chest).clear() end")
