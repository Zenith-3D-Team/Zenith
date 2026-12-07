-- As sideab.lua with a busier main lane and denser bursts, so that both side lanes often want the same gap.
local m = run(0, 40, 14, "e", nil, "m")
sink(14, 40, "e")
run(6, 36, 4, "s", nil, "sd")
V.on1, V.on2 = 1, 1
every(1, "if rnd('a', 100) < 8 then feed(E.m, 1, 'iron-plate') end if V.on1 == 1 and rnd('b', 100) < 30 then feed(E.sd, 1, 'copper-plate') end if V.on2 == 1 and rnd('c', 100) < 30 then feed(E.sd, 2, 'iron-gear-wheel') end")
every(30, "if rnd('d', 3) == 0 then V.on1 = 1 - V.on1 end if rnd('e', 3) == 0 then V.on2 = 1 - V.on2 end")
