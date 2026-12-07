-- Two side lanes that each run dry and start again at their own times: bursts of feed on each lane of the
-- side belt (on for a random while, off for a random while), a main lane with random gaps.
local m = run(0, 40, 14, "e", nil, "m")
sink(14, 40, "e")
run(6, 36, 4, "s", nil, "sd")
V.on1, V.on2 = 1, 1
every(1, "if rnd('a', 100) < 6 then feed(E.m, 1, 'iron-plate') end if V.on1 == 1 and rnd('b', 100) < 9 then feed(E.sd, 1, 'copper-plate') end if V.on2 == 1 and rnd('c', 100) < 9 then feed(E.sd, 2, 'iron-gear-wheel') end")
every(40, "if rnd('d', 3) == 0 then V.on1 = 1 - V.on1 end if rnd('e', 3) == 0 then V.on2 = 1 - V.on2 end")
