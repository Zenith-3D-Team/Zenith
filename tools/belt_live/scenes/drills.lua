-- Mining drills putting onto belts, for the bridge's drill schedule (belt/p1-sched): one electric drill a row
-- on ore of its own, each dropping onto a different kind of belt piece; every tick each drill's progress,
-- productivity progress and status go to script-output/<V.dfile> (the recorder has the lanes).
-- P.prod: the force's mining productivity bonus; P.modules: speed modules in drill "mod".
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
local rows = {}
-- side: the drill faces south onto an east-going belt (the usual way)
drill("side", 5, 1, "s") run(0, 3, 12, "e") sink(12, 3, "e")
-- head: it faces east onto a belt going east, away from it
drill("head", 1, 11, "e") run(3, 11, 9, "e") sink(12, 11, "e")
-- against: it faces east onto the end of a belt coming west towards it... a belt going north past its mouth
drill("across", 1, 21, "e") run(3, 24, 8, "n") sink(3, 16, "n")
-- curve: it faces south onto a curve (east then south)
drill("curve", 5, 31, "s") run(0, 33, 5, "e") run(5, 33, 6, "s") sink(5, 39, "s")
-- under: it faces south onto an underground entrance
drill("under", 5, 45, "s") run(0, 47, 5, "e") put("underground-belt", 5, 47, "e", {type = "input"})
put("underground-belt", 8, 47, "e", {type = "output"}) run(9, 47, 3, "e") sink(12, 47, "e")
-- split: it faces south onto a splitter's left half
drill("split", 5, 55, "s") run(0, 57, 5, "e") run(0, 58, 5, "e") put("splitter", 5.5, 58, "e", {centre = true})
run(6, 57, 6, "e") run(6, 58, 6, "e") sink(12, 57, "e") sink(12, 58, "e")
-- mod: as side, with speed modules (a rate no power of two divides)
local dm = drill("mod", 5, 65, "s") run(0, 67, 12, "e") sink(12, 67, "e")
for i = 1, (P.modules or 1) do dm.get_module_inventory().insert({name = "speed-module", count = 1}) end
-- block: as side, onto a belt that ends in a one-slot chest (50 ore fills it... a 10-item bar) emptied now and then
drill("block", 5, 75, "s") run(3, 77, 4, "e")
local _, c = sink(7, 77, "e", "chest", nil, "dbox")
c.get_inventory(defines.inventory.chest).set_bar(2)
c.insert({name = "iron-ore", count = 46})
-- busy: as side, the belt's near lane fed packed from a loader, so the spot is often taken for a moment
drill("busy", 5, 85, "s") source(0, 87, "e", "copper-ore") run(1, 87, 11, "e") sink(12, 87, "e")
for _, y in ipairs({0, 20, 40, 60, 80}) do
  put("substation", 9, y + 0.5, "e", {centre = true})
  put("electric-energy-interface", 15, y + 0.5, "e", {centre = true})
  put("substation", 13, y + 0.5, "e", {centre = true})
end
for _, y in ipairs({10, 30, 50, 70, 90}) do put("substation", 9, y + 1, "e", {centre = true}) end
V.names = {"side", "head", "across", "curve", "under", "split", "mod", "block", "busy"}
V.dfile = P.dfile or "drills.txt"
helpers.write_file(V.dfile, "", false)
every(1, [[local out = {} for _, n in ipairs(V.names) do local e = E[n] out[#out + 1] = string.format("%d %s %.17g %.17g %d", game.tick, n, e.mining_progress, e.bonus_mining_progress, e.status) end helpers.write_file(V.dfile, table.concat(out, "\n") .. "\n", true)]])
every(900, "E.dbox.get_inventory(defines.inventory.chest).clear()", nil, nil, game.tick + 450)
local info = {}
for _, n in ipairs(V.names) do
  local e = E[n]
  local dt = e.drop_target
  info[#info + 1] = {n, e.unit_number, e.drop_position.x, e.drop_position.y, dt and dt.unit_number or 0, dt and dt.name or "", dt and dt.type == "transport-belt" and dt.belt_shape or "", e.prototype.mining_speed, e.speed_bonus, e.productivity_bonus}
end
return info
