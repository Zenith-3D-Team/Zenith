-- Costs of the drill schedule's reads (the game's profiler, 20,000 calls each) and of a due table of 5,000
-- sources kept by tick (one bucket a tick, each due source put back 120 ticks on), with and without the
-- two reads a check makes. Needs a drill named "held" (scenes/drills3.lua) on the surface.
local e = E.held
local line = e.drop_target and e.drop_target.get_transport_line(1) or S.find_entity("transport-belt", {5.5, 3.5}).get_transport_line(1)
local N = 20000
local out = {}
local function time(name, f, n)
  local p = helpers.create_profiler()
  for i = 1, n or N do f(i) end
  p.stop()
  p.divide(n or N)
  out[#out + 1] = {"", name, ": ", p, "\n"}
end
local x
time("empty loop", function() end)
time("drill.mining_progress", function() x = e.mining_progress end)
time("drill.bonus_mining_progress", function() x = e.bonus_mining_progress end)
time("drill.status", function() x = e.status end)
time("drill.valid", function() x = e.valid end)
time("drill.drop_target", function() x = e.drop_target end)
time("#line (the drop lane's count)", function() x = #line end)
time("line.get_detailed_contents() (the drop lane)", function() x = line.get_detailed_contents() end)
time("a check: progress + #line", function() x = e.mining_progress + #line end)
time("a check: progress + status + get_detailed_contents", function() x = e.mining_progress x = e.status x = line.get_detailed_contents() end)
-- the due table: 5,000 sources, a put every 120 ticks each, spread evenly: about 42 due a tick
local srq, src = {}, {}
for i = 1, 5000 do
  src[i] = {sid = i, due = (i % 120) + 1}
  local q = srq[src[i].due] if not q then q = {} srq[src[i].due] = q end
  q[#q + 1] = i
end
local t = 0
local function tick(read)
  t = t + 1
  local q = srq[t]
  if q then
    srq[t] = nil
    for k = 1, #q do
      local s = src[q[k]]
      if read then x = e.mining_progress + #line end
      local d = t + 120
      s.due = d
      local n = srq[d] if not n then n = {} srq[d] = n end
      n[#n + 1] = s.sid
    end
  end
end
time("a tick of the due table (5,000 sources, ~42 due), bookkeeping only", function() tick(false) end, 2400)
time("a tick of the due table, with a progress read and a lane count each", function() tick(true) end, 2400)
time("a tick polling all 5,000 (a progress read and a lane count each)", function() for i = 1, 5000 do x = e.mining_progress + #line end end, 200)
local msg = {""}
for _, o in ipairs(out) do msg[#msg + 1] = o end
rcon.print(msg)
return "done"
