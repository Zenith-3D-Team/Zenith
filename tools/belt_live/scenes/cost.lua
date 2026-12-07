-- Costs of the reads (LuaProfiler, 20,000 calls each) on a full yellow belt, a splitter's lanes and a loaded
-- lane of 1, 4 and 8 items; returns a table of microseconds a call.
local m = run(0, 80, 12, "e", nil, "cm")
put("splitter", 12.5, 81, "e", {centre = true, name = "csp"})
run(0, 81, 12, "e")
run(13, 80, 4, "e") run(13, 81, 4, "e")
local full = E.cm.get_transport_line(1)
for k = 0, 3 do full.insert_at(0.1 + k * 0.25, {name = "iron-plate", count = 1}) end
local one = S.find_entity("transport-belt", {1.5, 80.5}).get_transport_line(1)
one.insert_at(0.5, {name = "iron-plate", count = 1})
local eight = S.find_entity("transport-belt", {2.5, 80.5})
local sp = E.csp
for i = 1, 8 do local l = sp.get_transport_line(i) l.insert_at(0.1, {name = "iron-plate", count = 1}) if i > 4 then l.insert_at(0.4, {name = "iron-plate", count = 1}) end end
local N = 20000
local out = {}
local function time(name, f)
  local p = helpers.create_profiler()
  for i = 1, N do f() end
  p.stop()
  p.divide(N)
  out[#out + 1] = {"", name, ": ", p, "\n"}
end
local l1, l5 = sp.get_transport_line(1), sp.get_transport_line(5)
time("empty loop", function() end)
time("get_detailed_contents, belt lane of 4 items", function() return full.get_detailed_contents() end)
time("get_detailed_contents, belt lane of 1 item", function() return one.get_detailed_contents() end)
time("get_detailed_contents, splitter output lane of 2 items", function() return l5.get_detailed_contents() end)
time("get_detailed_contents, splitter input lane of 1 item", function() return l1.get_detailed_contents() end)
time("get_contents, belt lane of 4 items", function() return full.get_contents() end)
time("get_item_count (no name), lane of 4", function() return full.get_item_count() end)
time("#line, lane of 4", function() return #full end)
time("line[1] (first stack), lane of 4", function() return full[1] end)
time("get_line_item_position(0.5)", function() return full.get_line_item_position(0.5) end)
time("can_insert_at_back", function() return full.can_insert_at_back() end)
time("can_insert_at(0.5)", function() return full.can_insert_at(0.5) end)
time("total_segment_length", function() return full.total_segment_length end)
time("entity.get_transport_line(5)", function() return sp.get_transport_line(5) end)
time("splitter: get_transport_line + get_detailed_contents on its 4 outputs", function() local x for i = 5, 8 do x = sp.get_transport_line(i).get_detailed_contents() end return x end)
time("splitter: #line on its 4 outputs (lines kept)", function() return #l5 end)
time("two calls: #line and line[#line] position-free", function() local n = #full return n > 0 and full[n].valid_for_read end)
local msg = {""}
for _, o in ipairs(out) do msg[#msg + 1] = o end
rcon.print(msg)
return "done"
