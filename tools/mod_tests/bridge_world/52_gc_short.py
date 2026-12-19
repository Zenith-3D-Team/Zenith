# --- gc_short (/f3d-perf, on by default, with gc_pace): shorter collector cycles -----------------------------------
# Two steps of each Lua 5.2 cycle can't be paced: the atomic one (it marks every object to be finalized at once) and the
# one that ends the cycle (every finalizer still pending runs in it). Both grow with the objects with a finalizer the
# cycle finds dead; the bridge drops game objects by the thousand (a belt's items are LuaItemStacks), so they were
# 55-87 ms each at -62,-26 (the laptop UPS round). gc_short starts a cycle at 1.25 times the live heap, not twice.
# Lupa's Lua is 5.2, so this runs the real collector: objects with a finalizer made and dropped every tick, beside live
# data; the finalizers each cycle runs (what its two spikes grow with) are counted.

_gcs = lua.eval(r"""function(short)
  local gp = package.loaded["scripts.gc_pace"]
  local was = gp.short
  gp.stop()
  collectgarbage("collect")
  gp.short = short
  local count = 0
  local mt = { __gc = function() count = count + 1 end }
  local live = {}  -- (live data, as the bridge's storage)
  for i = 1, 400000 do
    live[i] = { i }
  end
  collectgarbage("collect")
  gp.tick(true)  -- (the collector stopped: paced from here)
  local cycles0 = gp.counts.cycles
  local per, last = {}, 0
  for t = 1, 12000 do
    for i = 1, 300 do
      setmetatable({}, mt)
    end
    local c = gp.counts.cycles
    gp.tick(true)
    if gp.counts.cycles ~= c then
      per[#per + 1] = count - last
      last = count
    end
  end
  local cycles = gp.counts.cycles - cycles0
  gp.stop()
  gp.short = was
  collectgarbage("collect")
  local most = 0
  for i = 2, #per do  -- (the first: before the pace settles)
    if per[i] > most then
      most = per[i]
    end
  end
  return { most, cycles }
end""")

_gcs_off = _gcs(False)
_gcs_on = _gcs(True)
check(lua.eval('package.loaded["scripts.perf"]').OPTIONS.gc_short is True, "gc_short defaults to on")
check(int(_gcs_off[2]) >= 3 and int(_gcs_on[2]) > int(_gcs_off[2]),
      f"gc_short: more, shorter cycles (off {int(_gcs_off[2])}, on {int(_gcs_on[2])})")
check(int(_gcs_off[1]) > 0 and int(_gcs_on[1]) * 10 <= int(_gcs_off[1]) * 6,
      f"gc_short: the most objects a cycle finalizes (what its two spikes grow with) falls "
      f"(off {int(_gcs_off[1])}, on {int(_gcs_on[1])})")
print(f"  gc_short: most finalized a cycle off {int(_gcs_off[1])} on {int(_gcs_on[1])}; "
      f"cycles {int(_gcs_off[2])} / {int(_gcs_on[2])}")
