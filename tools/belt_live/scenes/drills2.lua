-- Drills whose spot on the belt is taken: "stop" drops onto a three-belt dead end that fills and is cleared by
-- a script every 700 ticks; "gaps" onto a lane fed an item every P.every ticks by a script (gaps of P.every * 8).
local function ore(x, y)
  for dx = -1, 1 do for dy = -1, 1 do
    S.create_entity({name = "iron-ore", position = {x + dx + 0.5, y + dy + 0.5}, amount = 1000000})
  end end
end
local function drill(name, x, y, dir)
  ore(x, y)
  return put("electric-mining-drill", x + 0.5, y + 0.5, dir, {centre = true, name = name})
end
game.forces.player.mining_drill_productivity_bonus = P.prod or 0
drill("stop", 5, 1, "s") run(4, 3, 3, "e", nil, "sb")
drill("gaps", 5, 11, "s") run(0, 13, 12, "e", nil, "gb") sink(12, 13, "e")
put("substation", 9, 0.5, "e", {centre = true}) put("substation", 9, 11, "e", {centre = true})
put("electric-energy-interface", 13, 0.5, "e", {centre = true})
V.names = {"stop", "gaps"}
V.dfile = P.dfile or "drills.txt"
V.gap = P.every or 10
helpers.write_file(V.dfile, "", false)
every(1, [[local out = {} for _, n in ipairs(V.names) do local e = E[n] out[#out + 1] = string.format("%d %s %.17g %.17g %d", game.tick, n, e.mining_progress, e.bonus_mining_progress, e.status) end helpers.write_file(V.dfile, table.concat(out, "\n") .. "\n", true)]])
every(700, [[for x = 4, 6 do local b = S.find_entity("transport-belt", {x + 0.5, 3.5}) for i = 1, 2 do b.get_transport_line(i).clear() end end]], nil, nil, game.tick + 650)
every(1, "if (game.tick % V.gap) == 0 then feed(E.gb, 1, 'copper-ore') end")
local info = {}
for _, n in ipairs(V.names) do local e = E[n] info[#info + 1] = {n, e.unit_number, e.drop_position.x, e.drop_position.y, 0, "", "", e.prototype.mining_speed, e.speed_bonus, e.productivity_bonus} end
return info
