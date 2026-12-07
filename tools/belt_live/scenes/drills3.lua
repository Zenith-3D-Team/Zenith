-- A drill held by a packed lane that then runs out: the near lane packed from a loader whose chest is
-- emptied (its filter cleared) 700 ticks after the build; when does the held item come, and how does the
-- cycle go on?
for dx = -1, 1 do for dy = -1, 1 do S.create_entity({name = "iron-ore", position = {5 + dx + 0.5, 1 + dy + 0.5}, amount = 1000000}) end end
put("electric-mining-drill", 5.5, 1.5, "s", {centre = true, name = "held"})
local _, c = source(0, 3, "e", "copper-ore")
E.src = c
run(1, 3, 11, "e") sink(12, 3, "e")
put("substation", 9, 0.5, "e", {centre = true}) put("electric-energy-interface", 13, 0.5, "e", {centre = true})
V.names = {"held"}
V.dfile = P.dfile or "drills3.txt"
helpers.write_file(V.dfile, "", false)
every(1, [[local e = E.held helpers.write_file(V.dfile, string.format("%d held %.17g %.17g %d\n", game.tick, e.mining_progress, e.bonus_mining_progress, e.status), true)]])
at(game.tick + 700, "E.src.infinity_container_filters = {} E.src.remove_unfiltered_items = true")
local e = E.held
return {{"held", e.unit_number, e.drop_position.x, e.drop_position.y, 0, "", "", e.prototype.mining_speed, e.speed_bonus, e.productivity_bonus}}
