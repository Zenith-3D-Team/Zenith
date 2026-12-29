# Bridge test slice 94_pace.py
# The jobs that watch the world for what no event tells (rate.lua: trees, sk, ld, mk, look) and the speakers: which ticks
# they run on for one to eight clients, that they pay the work budget, and that the client's and the governor's word slows them.
PC_JOBS = ("trees", "sk", "ld", "mk", "look")
PC_HELLO = {"t": "hello", "v": 1, "w": 1, "sk": 1, "skn": 1, "smk": 1, "cx": 1, "tv": 1}


def pc_world(n):
    """A new game with n clients, each its own slot; from here on every run of a job and what it pays is noted."""
    fresh_world()
    F.multiplayer = n > 1
    if n > 1:
        g.storage.f3d_extra = lua.table()
    for w in (0, 1):
        for i in range(n):
            send({**PC_HELLO, "sid": f"pc-{i}", "w": w}, port=CLIENT_PORT + 20 * i)
        tick(6)
    for i in range(n):
        send({"t": "focus", "x": fixed(16), "y": fixed(16), "r": 48}, port=CLIENT_PORT + 20 * i)
        send({"t": "sub", "c": [[0, 0]]}, port=CLIENT_PORT + 20 * i)
    tick(120)
    lua.execute("""
P_ran, P_paid = {}, {}
local rate, budget = package.loaded["scripts.rate"], package.loaded["scripts.budget"]
local due, spend = rate.due, budget.spend
rate.due = function(name, ...)
  local yes = due(name, ...)
  if yes then P_ran[#P_ran + 1] = { name, game.tick, storage.f3d.mp_slot or 0 } end
  return yes
end
budget.spend = function(units, job)
  if job then P_paid[job] = (P_paid[job] or 0) + units end
  return spend(units, job)
end""")


def pc_run(n, ticks):
    """[(job, tick, slot), ...] of the watching jobs over so many ticks."""
    lua.execute("P_ran = {}")
    for _ in range(ticks):
        if int(g.game.tick) % 200 == 0:
            for i in range(n):
                send({**PC_HELLO, "sid": f"pc-{i}"}, port=CLIENT_PORT + 20 * i)
        tick(1)
    F.take_sent()
    return [(r[1], int(r[2]), int(r[3])) for r in g.P_ran.values() if r[1] in PC_JOBS]


def pc_together(ran):
    """The ticks more than one of them ran on, and those divisible by 60 any ran on."""
    by = {}
    for job, t, slot in ran:
        by.setdefault(t, []).append((job, slot))
    return {t: v for t, v in by.items() if len(v) > 1}, {t: v for t, v in by.items() if t % 60 == 0}


for pc_n in (2, 3, 8):
    pc_world(pc_n)
    pc_ran = pc_run(pc_n, 960)
    check({(job, slot) for job, _, slot in pc_ran} == {(job, slot) for job in PC_JOBS for slot in range(pc_n)}, f"{pc_n} clients: every job runs for every one")
    pc_same, pc_sixty = pc_together(pc_ran)
    check(not pc_same and not pc_sixty, f"{pc_n} clients: no two on one tick, none on one divisible by 60: {dict(list(pc_same.items())[:3])} {dict(list(pc_sixty.items())[:3])}")

pc_world(1)
F.spawn("steam-engine", 6.5, 6.5, lua.table_from({"force": "player"}))
spawn("small-scorchmark-tintable", 10.5, 10.5)
pc_counts = []
for pc_level in range(4):
    F.commands["f3d-rate"](lua.table_from({"name": "f3d-rate", "parameter": f"{pc_level} hold"}))
    lua.execute("P_paid = {}")
    pc_ran = pc_run(1, 960)
    pc_same, pc_sixty = pc_together(pc_ran)
    check(not pc_same and not pc_sixty, f"one client, rate level {pc_level}: no two of its own on one tick: {dict(list(pc_same.items())[:3])}")
    pc_counts.append({job: sum(1 for r in pc_ran if r[0] == job) for job in PC_JOBS})
    check(all((g.P_paid[job] or 0) > 0 for job in ("stickers", "marks", "smoke", "looks")), f"level {pc_level}: each pays the budget: {to_py(g.P_paid)}")
F.commands["f3d-rate"](lua.table_from({"name": "f3d-rate", "parameter": "free"}))
check(all(pc_counts[3][job] < pc_counts[1][job] for job in ("trees", "sk", "ld", "mk")) and pc_counts[3]["look"] == pc_counts[0]["look"] == 16,
      f"level 3 has them run less often, the looks (which ask the budget) not: {pc_counts}")
check(all(pc_counts[0][job] == pc_counts[1][job] for job in PC_JOBS), "level 1 leaves them")

# The speakers go by the load, not by mp.lua's floor (four players, or one who stands still and listens).
lua.execute("""
function P_speakers(rate_level, floor, gov)
  local rate, n = package.loaded["scripts.rate"], 0
  local s, tick = storage.f3d, game.tick
  local was = { s.rate, s.mp_floor, s.gov_level }
  s.rate, s.mp_floor, s.gov_level = rate_level, floor, gov
  for i = 1, 60 do
    game.tick = tick + i
    if rate.due("spk", 1) then n = n + 1 end
  end
  game.tick = tick
  s.rate, s.mp_floor, s.gov_level = was[1], was[2], was[3]
  return n
end""")
pc_got = [int(g.P_speakers(*a)) for a in ((None, None, None), (None, 3, None), (2, 3, 2), (3, None, None), (None, None, 3))]
check(pc_got == [60, 60, 60, 30, 30], f"speakers: every tick, also with a floor; every second one at the client's or the governor's level 3: {pc_got}")
F.multiplayer = False

# How often a job runs is asked some twenty times a tick. At level 0 no job is slowed, and then the switches that say from
# which level and how far one slows are not looked up; what comes out is the same at every level.
fresh_world()
pc_periods = to_py(lua.eval("""(function()
  local rate, perf = package.loaded["scripts.rate"], package.loaded["scripts.perf"]
  local on, asked, looks, out = perf.on, 0, {}, {}
  local s, was = storage.f3d, storage.f3d.rate
  perf.on = function(name) asked = asked + 1 return on(name) end
  for level = 0, 3 do
    s.rate, asked = level, 0
    local row = {}
    for _, job in ipairs({ "bs", "mv", "st", "fp", "pol", "rb", "gi", "spk" }) do
      row[#row + 1] = rate.period(job, 6)
    end
    row[#row + 1] = rate.factor("al")
    looks["l" .. level] = asked
    row[#row + 1] = rate.period("bi", 6, true)
    row[#row + 1] = rate.period("bs", 6, false, 6)
    out["l" .. level] = row
  end
  perf.on, s.rate = on, was
  return { looks = looks, out = out }
end)()"""))
check(pc_periods["looks"]["l0"] == 0 and pc_periods["looks"]["l3"] > 0,
      f"at rate level 0 a job's period needs no switch looked up: {pc_periods['looks']}")
check(pc_periods["out"] == {"l0": [6, 6, 6, 6, 6, 6, 6, 6, 1, 12, 6], "l1": [6, 12, 6, 6, 6, 6, 6, 6, 1, 24, 6],
                             "l2": [12, 16, 12, 12, 12, 12, 12, 6, 2, 48, 6], "l3": [24, 16, 24, 24, 24, 24, 24, 6, 4, 48, 6]},
      f"every job's period as before at each level: {pc_periods['out']}")
