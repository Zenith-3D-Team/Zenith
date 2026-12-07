-- (belt/split-quiet, tools/bench/split_load.py) A field of splitter pairs for the load test: P.cols x P.rows cells
-- (6 x 12: 144 splitters, 288 lane sides), each two belts fed at random on all four lanes, a splitter, three tiles of
-- belt, a second splitter, three more, two sinks that delete. Cells differ: sparse or dense feeds, one kind of item or
-- two mixed, every third row fast belts. Nothing backs up (the sinks never fill).
local cols, rows = P.cols or 6, P.rows or 12
V.cells = {}
for c = 0, cols - 1 do
  for r = 0, rows - 1 do
    local ox, oy = c * 15, r * 5
    local id = c * 100 + r
    local kind = (c + r) % 4
    local fast = r % 3 == 2
    local belt, spl = fast and "fast-transport-belt" or "transport-belt", fast and "fast-splitter" or "splitter"
    run(ox, oy, 4, "e", belt, "a" .. id)
    run(ox, oy + 1, 4, "e", belt, "b" .. id)
    put(spl, ox + 4.5, oy + 1, "e", {centre = true})
    run(ox + 5, oy, 3, "e", belt)
    run(ox + 5, oy + 1, 3, "e", belt)
    put(spl, ox + 8.5, oy + 1, "e", {centre = true})
    run(ox + 9, oy, 3, "e", belt)
    run(ox + 9, oy + 1, 3, "e", belt)
    sink(ox + 12, oy, "e")
    sink(ox + 12, oy + 1, "e")
    V.cells[#V.cells + 1] = {id, (kind == 1 or kind == 3) and 70 or 12, kind >= 2}
  end
end
every(1, "for _, c in ipairs(V.cells) do for k = 1, 4 do if rnd('s' .. c[1] .. k, 100) < c[2] then local e = E[(k <= 2 and 'a' or 'b') .. c[1]] local l = e.get_transport_line((k - 1) % 2 + 1) if l.can_insert_at_back() then l.insert_at_back({name = (c[3] and rnd('m' .. c[1], 2) == 0) and 'copper-plate' or 'iron-plate', count = 1}) end end end end")
return helpers.table_to_json({cells = #V.cells, splitters = 2 * #V.cells, centre = {cols * 15 / 2, rows * 5 / 2}})
