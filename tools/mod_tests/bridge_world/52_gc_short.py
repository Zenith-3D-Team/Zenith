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

# The ceiling lets go again: an idle server's cycles leave a small base (about 1 MB), then a client's square loads
# within a few ticks and stays. The heap is then over four times the base for good; the collector is restarted once and
# the pacing takes over again (it was held off for as long as the heap stayed that big, every other tick a restart).
# Its own copy of the module: the bridge's world in this process is live data of its own.
_gcl = lua.eval(r"""function(source)
  collectgarbage("collect")
  local count = collectgarbage
  local rest = count("count")  -- (the tests' own world: not the heap this copy sees)
  local env = setmetatable({ collectgarbage = function(what, arg)
    if what == "count" then
      return math.max(1, count("count") - rest)
    end
    return count(what, arg)
  end }, { __index = _G })
  local gp = load(source, "gc_pace", "t", env)()
  gp.short = true
  local live = {}
  local function ticks(n, garbage, load_each)
    for _ = 1, n do
      for i = 1, garbage do
        local _t = { i, i }
      end
      for i = 1, load_each do
        live[#live + 1] = { i }
      end
      gp.tick(true)
    end
  end
  for i = 1, 8000 do  -- (an idle server: under 1 MB)
    live[i] = { i }
  end
  ticks(600, 200, 0)
  local idle = gp.counts.cycles
  ticks(5, 2000, 100000)
  ticks(400, 2000, 0)
  local rescues, cycles = gp.counts.rescues, gp.counts.cycles
  ticks(1200, 2000, 0)
  local r = { idle, rescues, gp.counts.rescues - rescues, gp.counts.cycles - cycles }
  gp.stop()
  live = nil
  collectgarbage("collect")
  return r
end""")((MOD / "scripts" / "gc_pace.lua").read_text(encoding="utf-8"))
_gcl = [int(_gcl[i]) for i in (1, 2, 3, 4)]
check(_gcl[0] >= 1 and _gcl[1] >= 1, f"gc_pace: the idle base is small and the load goes over the ceiling ({_gcl})")
check(_gcl[2] == 0 and _gcl[3] >= 2, f"gc_pace: after a sudden load the pacing takes over again (restarts, cycles after it: {_gcl[2:]})")
print(f"  gc_pace after a sudden load: {_gcl[1]} restarts while it loads, then {_gcl[2]} in 1200 ticks and {_gcl[3]} cycles")

# Much live data: the pacing must not lock against its ceiling (a fixed 512 MB lay under the heap a cycle starts at from
# about 410 MB live, and under the live data itself over 512 MB: a restart every other tick, no paced tick between).
# A modelled collector in KB, so hundreds of MB cost no memory: a cycle marks what is live, then sweeps the garbage;
# what is made while it sweeps waits for the next one. Restarted, it works twice what is allocated (Lua's stepmul).
_gcb = lua.eval(r"""function(source, live)
  local running, phase, marked, garbage, young = true, "idle", 0, 0, 0
  local function count() return live + garbage + young end
  local function work(w)
    if phase == "idle" then
      phase, marked = "mark", 0
    end
    if phase == "mark" then
      marked = marked + w
      if marked >= live then
        phase = "sweep"
      end
      return false
    end
    garbage = garbage - math.min(garbage, w * 8)
    if garbage > 0 then
      return false
    end
    garbage, young, phase = young, 0, "idle"
    return true
  end
  local env = setmetatable({ collectgarbage = function(what, arg)
    if what == "count" then
      return count()
    elseif what == "step" then
      return work(arg > 0 and arg or 1)
    elseif what == "stop" then
      running = false
    elseif what == "restart" then
      running = true
    end
    return 0
  end }, { __index = _G })
  local gp = load(source, "gc_pace", "t", env)()
  gp.short = true
  local alloc, peak = 1000, 0
  local function ticks(n)
    for _ = 1, n do
      if phase == "sweep" then
        young = young + alloc
      else
        garbage = garbage + alloc
      end
      if running then
        work(alloc * 2)
      end
      peak = math.max(peak, count())
      gp.tick(true)
    end
  end
  -- (A stop right after a restart, then a start: the first ceiling is the plain one, nothing left of the restart.)
  ticks(2)
  gp.stop()
  ticks(1)
  local first = gp.ceiling()
  ticks(3000)
  local rescues, cycles = gp.counts.rescues, gp.counts.cycles
  peak = 0
  ticks(3000)
  return { rescues, gp.counts.rescues - rescues, gp.counts.cycles - cycles, peak / live, first }
end""")
_gc_source = (MOD / "scripts" / "gc_pace.lua").read_text(encoding="utf-8")
for _mb in (32, 450, 700):
    _r = _gcb(_gc_source, _mb * 1024)
    _early, _late, _cyc, _peak = int(_r[1]), int(_r[2]), int(_r[3]), float(_r[4])
    check(_early <= 2 and _late == 0 and _cyc >= 2 and _peak < 3,
          f"gc_pace with {_mb} MB live: {_early} restarts while it starts, then {_late}, {_cyc} paced cycles, "
          f"heap at most {_peak:.2f} times live")
    check(int(_r[5]) == 512 * 1024, f"gc_pace with {_mb} MB live: stopped and started again, the first ceiling is {int(_r[5])} KB")
