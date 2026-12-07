-- One splitter, by parameters (globals set before it: P.belt, P.splitter, P.loader (a 1x2 loader of the tier, or
-- nil for the yellow 1x1), P.rate (feed chance a tick, %), P.stack, P.inprio, P.outprio, P.filter, P.kinds, P.slots,
-- P.clear (chance in 5ths every 15 ticks an output's chest is emptied), P.inputs (1 or 2 input belts fed)).
local belt, spl = P.belt or "transport-belt", P.splitter or "splitter"
run(0, -1, 10, "e", belt, "ia")
run(0, 0, 10, "e", belt, "ib")
local sp = put(spl, 10.5, 0, "e", {centre = true, name = "sp"})
if P.inprio then sp.splitter_input_priority = P.inprio end
if P.outprio then sp.splitter_output_priority = P.outprio end
if P.filter then sp.splitter_filter = {name = P.filter} end
run(11, -1, 4, "e", belt)
run(11, 0, 4, "e", belt)
local function drain(y, name)
  local c
  if P.loader then
    put(P.loader, 16, y + 0.5, "e", {centre = true, type = "input"})
    c = put("steel-chest", 17, y, "e", {name = name})
  else
    local _
    _, c = sink(15, y, "e", "chest", nil, name)
  end
  c.get_inventory(defines.inventory.chest).set_bar((P.slots or 1) + 1)
end
drain(-1, "box1")
drain(0, "box2")
V.on = {1, 1, 1, 1}
V.rate = P.rate or 12
V.stack = P.stack or 1
V.kinds = P.kinds or {"steam-engine"}
V.nin = (P.inputs or 2) * 2
every(1, "for k = 1, V.nin do if V.on[k] == 1 and rnd('f' .. k, 100) < V.rate then local l = (k <= 2 and E.ia or E.ib).get_transport_line((k - 1) % 2 + 1) if l.can_insert_at_back() then l.insert_at_back({name = V.kinds[rnd('k', #V.kinds) + 1], count = V.stack}, V.stack) end end end")
every(60, "for k = 1, 4 do if rnd('o', 4) == 0 then V.on[k] = 1 - V.on[k] end end")
V.clear = P.clear or 1
every(15, "if rnd('d', 5) < V.clear then E.box1.get_inventory(defines.inventory.chest).clear() end if rnd('d', 5) < V.clear then E.box2.get_inventory(defines.inventory.chest).clear() end")
