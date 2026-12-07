-- A side belt (from the north, fed packed by a loader) onto an east-going main belt whose lanes get an
-- item every 16 ticks from a script feeder; the main belt ends in a loader and a void chest.
local m = run(0, 40, 14, "e", nil, "m")
sink(14, 40, "e")
run(6, 34, 6, "s", nil, "sd")
source(6, 33, "s", "copper-plate")
every(16, "feed(E.m, 1, 'iron-plate') feed(E.m, 2, 'iron-plate')")
