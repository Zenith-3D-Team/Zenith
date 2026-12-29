# Bridge test slice 68_fg_cache_resume.py
# Verifies `/f3d-perf fg_cache_resume` (map.lua, default true) & `/f3d-perf lod_cache_resume` (lod.lua, Experimental default false) in JSON and `--binary`:
#   1. Dynamic registration (`fg_cache_resume` default `true`, `lod_cache_resume` default `false`, toggleable `on|off|default`, listed in `/f3d-perf`).
#   2. `map.lua` stationary/repeat pass:
#      - hits chunk strip cache (`chart_hits > 0`) & overlay cache (`ov_hits > 0`), lower work units, 0 tile/entity reads on hit
#      - exact `on` vs `off` wire parity for both full `chart` (pal, px, ov, rc, pol, st) and `same` responses
#      - clean invalidation on entity build, mine, die, cross-chunk `bounding_box`, tile change, chunk chart, and chunk delete
#      - job resume across budget ticks, repeat `map` request, and save/load mid-strip without dropping chunks
#   3. `lod.lua`:
#      - job resume across budget ticks, repeat `lod_sub want`, and save/load mid-fine-job without dropping chunks
#      - per-chunk `overlay_cache` hit (`cache_hits > 0`), lower work units, 0 entity/tile reads on hit
#      - exact `bounding_box` build/mine/die/tile/chunk invalidation (including chunk-border straddle)
#      - exact `on` vs `off` wire parity for macro (`res >= 8`) and fine (`res < 8`) `lod` messages
#      - latency & oldest-age counters (`completed`, `last_latency`, `max_latency`, `oldest_age`, `max_oldest_age`)
#   4. Two-peer `F_flatten(storage)` determinism across warm vs cold peer mid-job and save/load migration safety.

import json as _json
import math as _math

fresh_world()

lua.execute("""
function F_clear_upval(fn, target, seen)
  seen = seen or {}
  if type(fn) ~= "function" or seen[fn] then return false end
  seen[fn] = true
  local i = 1
  while true do
    local name, val = debug.getupvalue(fn, i)
    if not name then break end
    if name == target and type(val) == "table" then
      for k in pairs(val) do val[k] = nil end
      return true
    elseif type(val) == "function" then
      if F_clear_upval(val, target, seen) then return true end
    end
    i = i + 1
  end
  return false
end
""")

perf_mod = g.package.loaded["scripts.perf"]
map_mod = g.package.loaded["scripts.map"]
lod_mod = g.package.loaded["scripts.lod"]


def perf_cmd(param=""):
    return list(F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": param})) or [])


# 1. Switch registration & on|off|default toggling.
check(bool(perf_mod.OPTIONS["fg_cache_resume"]) is True, "fg_cache_resume defaults to true in perf.OPTIONS")
check("fg_cache_resume" in list(perf_mod.ORDER.values()), "fg_cache_resume listed in perf.ORDER")
check(bool(perf_mod.on("fg_cache_resume")) is True, "perf.on('fg_cache_resume') defaults on")
perf_cmd("fg_cache_resume off")
check(bool(perf_mod.on("fg_cache_resume")) is False, "/f3d-perf fg_cache_resume off disables switch")
perf_cmd("fg_cache_resume on")
check(bool(perf_mod.on("fg_cache_resume")) is True, "/f3d-perf fg_cache_resume on enables switch")
perf_cmd("fg_cache_resume default")
check(bool(perf_mod.on("fg_cache_resume")) is True, "/f3d-perf fg_cache_resume default restores default true")
check("fg_cache_resume on" in str(perf_mod.command("")[1]), "/f3d-perf lists fg_cache_resume on")

check(perf_mod.OPTIONS["lod_cache_resume"] is False, "lod_cache_resume defaults to false in perf.OPTIONS")
check("lod_cache_resume" in list(perf_mod.ORDER.values()), "lod_cache_resume listed in perf.ORDER")
check(bool(perf_mod.on("lod_cache_resume")) is False, "perf.on('lod_cache_resume') defaults off")
perf_cmd("lod_cache_resume on")
check(bool(perf_mod.on("lod_cache_resume")) is True, "/f3d-perf lod_cache_resume on enables switch")
perf_cmd("lod_cache_resume off")
check(bool(perf_mod.on("lod_cache_resume")) is False, "/f3d-perf lod_cache_resume off disables switch")
perf_cmd("lod_cache_resume default")
check(bool(perf_mod.on("lod_cache_resume")) is False, "/f3d-perf lod_cache_resume default restores default false")
check("lod_cache_resume off" in str(perf_mod.command("")[1]), "/f3d-perf lists lod_cache_resume off")

# Setup hello with LOD + binary (if BINARY).
hello_msg = {"t": "hello", "v": 1, "sid": "fg-68", "w": 1, "lod": 1,
             **({"bin": protocol.WIRE_VERSION} if BINARY else {})}
send(hello_msg)
send({"t": "budget", "u": 600})
tick(4)
take()


def norm_chart(m):
    out = {k: v for k, v in m.items() if k != "k"}
    if "ov" in out:
        out["ov"] = sorted(out["ov"], key=lambda r: _json.dumps(r, sort_keys=True))
    return out


def norm_lod(m):
    return {k: v for k, v in m.items() if k != "k"}


# 2. map.lua stationary/repeat pass parity, work units, and invalidation.
# Use generated chunks within [-3..3] (fake_factorio.lua is_chunk_generated covers |cx|<=3, |cy|<=3).
F.charted["2,2"] = True
F.charted["3,2"] = True
F.pollution = lua.eval('{["2,2"] = 42.6}')
map_ents = [
    spawn("stone-wall", 2 * 32 + 6.5, 2 * 32 + 6.5, force="player"),
    spawn("iron-ore", 2 * 32 + 12.5, 2 * 32 + 6.5, amount=250),
    spawn("small-electric-pole", 2 * 32 + 18.5, 2 * 32 + 10.5, force="player"),
    spawn("small-electric-pole", 2 * 32 + 23.5, 2 * 32 + 10.5, force="player"),
    spawn("gun-turret", 2 * 32 + 20.5, 2 * 32 + 18.5, force="player"),
    spawn("train-stop", 2 * 32 + 14.5, 2 * 32 + 20.5, force="player", backer_name="North"),
    spawn("rail-chain-signal", 2 * 32 + 10.5, 2 * 32 + 20.5, force="player"),
    spawn("construction-robot", 2 * 32 + 8.5, 2 * 32 + 22.5, force="player"),
]
map_ents[2].get_wire_connector(5, True).connect_to(map_ents[3].get_wire_connector(5, True))


def run_map_pass(cx, cy, res, have=None):
    used_sum = 0
    cmd = {"t": "map", "cx1": cx, "cy1": cy, "cx2": cx, "cy2": cy, "res": res}
    if have is not None:
        cmd["h"] = have
    send(cmd)
    got = None
    for _ in range(25):
        tick(1)
        used_sum += int(g.storage.f3d.bud.jobs.map or 0)
        for m in of_type(take(), "chart"):
            if (m["cx"], m["cy"]) == (cx, cy):
                got = m
        if got is not None:
            break
    return got, used_sum


# Baseline OFF:
perf_cmd("fg_cache_resume off")
off_chart, off_units_1 = run_map_pass(2, 2, 4)
off_chart_repeat, off_units_2 = run_map_pass(2, 2, 4)
off_same, off_same_units = run_map_pass(2, 2, 4, [[2, 2, off_chart["st"]]])
check(off_chart and off_chart_repeat and off_same and "same" in off_same,
      f"map off baseline produced full & same charts: {bool(off_chart)}, {bool(off_same)}")

# Now ON (fresh cache):
perf_cmd("fg_cache_resume on")
g.storage.f3d_charts = None
on_chart_1, on_units_1 = run_map_pass(2, 2, 4)
check(norm_chart(on_chart_1) == norm_chart(off_chart),
      f"map full chart parity (first pass on vs off): {norm_chart(on_chart_1)} vs {norm_chart(off_chart)}")

# Repeat full pass (no `h`): must hit chart_cache, spend far fewer work units, and make 0 get_tile / find_entities_filtered calls!
lua.execute("""
local s = game.surfaces[1]
F_68_orig_find = s.find_entities_filtered
F_68_orig_tile = s.get_tile
F_68_find_calls, F_68_tile_calls = 0, 0
rawset(s, "find_entities_filtered", function(f)
  if not f or f.type == nil or type(f.type) ~= "table" or f.type[1] ~= "construction-robot" then
    F_68_find_calls = F_68_find_calls + 1
  end
  return F_68_orig_find(f)
end)
rawset(s, "get_tile", function(x, y)
  F_68_tile_calls = F_68_tile_calls + 1
  return F_68_orig_tile(x, y)
end)
""")
hits_before = int(map_mod.counts.chart_hits)
on_chart_2, on_units_2 = run_map_pass(2, 2, 4)
find_calls_2 = int(lua.eval("F_68_find_calls"))
tile_calls_2 = int(lua.eval("F_68_tile_calls"))
lua.execute('rawset(game.surfaces[1], "find_entities_filtered", F_68_orig_find); rawset(game.surfaces[1], "get_tile", F_68_orig_tile)')
check(int(map_mod.counts.chart_hits) == hits_before + 1,
      f"map stationary repeat pass hits chart_cache ({hits_before} -> {map_mod.counts.chart_hits})")
check(on_units_2 < off_units_2,
      f"map repeat pass uses lower work units ({on_units_2} < {off_units_2})")
check(find_calls_2 == 0 and tile_calls_2 == 0,
      f"map repeat pass makes 0 strip/tile reads on cache hit: find={find_calls_2}, tile={tile_calls_2}")
check(norm_chart(on_chart_2) == norm_chart(off_chart_repeat),
      "map cached repeat chart matches legacy off wire output identically")

# Repeat `same` pass: hits overlay_cache, lower work units, identical `same` message.
ov_before = int(map_mod.counts.ov_hits)
on_same, on_same_units = run_map_pass(2, 2, 4, [[2, 2, on_chart_2["st"]]])
check(int(map_mod.counts.ov_hits) == ov_before + 1,
      f"map same pass hits overlay_cache ({ov_before} -> {map_mod.counts.ov_hits})")
check(on_same_units < off_same_units,
      f"map same pass uses lower work units ({on_same_units} < {off_same_units})")
check(norm_chart(on_same) == norm_chart(off_same),
      "map cached same message matches legacy off wire output identically")

# Cross-resolution entity count sharing: res=8 reuses trusted count from res=4.
lua.execute("""
local s = game.surfaces[1]
F_68_orig_cnt = s.count_entities_filtered
F_68_cnt_calls = 0
rawset(s, "count_entities_filtered", function(f)
  F_68_cnt_calls = F_68_cnt_calls + 1
  return F_68_orig_cnt(f)
end)
""")
on_res8, _ = run_map_pass(2, 2, 8)
cnt_calls_r8 = int(lua.eval("F_68_cnt_calls"))
lua.execute('rawset(game.surfaces[1], "count_entities_filtered", F_68_orig_cnt)')
check(cnt_calls_r8 == 0 and on_res8 and on_res8["n"] == 4,
      f"map cross-resolution trusted count avoids extra count_entities_filtered (calls={cnt_calls_r8})")

# Invalidation tests for map.lua: build, cross-chunk bounding_box, mine, die, tile change, chunk charted/deleted.
inv_before = int(map_mod.counts.invalidations)
extra_wall = spawn("stone-wall", 2 * 32 + 2.5, 2 * 32 + 2.5, force="player")
F["raise"]("script_raised_built", lua.table_from({"entity": extra_wall}))
check(int(map_mod.counts.invalidations) > inv_before and g.storage.f3d_charts["1,2,2,4"] is None,
      "map cache invalidates on entity build")
on_after_build, _ = run_map_pass(2, 2, 4)
check(on_after_build["st"] != on_chart_2["st"], "map stamp updates after entity build")

# Cross-chunk bounding_box invalidation: rocket-silo (9x9, hw=4.5) at x=3*32+0.5=96.5 (in chunk 3, box left_top=92.0 -> chunk 2!).
cross_silo = spawn("rocket-silo", 3 * 32 + 0.5, 2 * 32 + 16.5, force="player")
F["raise"]("script_raised_built", lua.table_from({"entity": cross_silo}))
check(g.storage.f3d_charts["1,2,2,4"] is None,
      "map bounding_box invalidation clears neighbor chunk (2,2) when rocket-silo straddles border from (3,2)")
run_map_pass(2, 2, 4)
F["raise"]("on_player_mined_entity", lua.table_from({"entity": cross_silo}))
check(g.storage.f3d_charts["1,2,2,4"] is None, "map cache invalidates on on_player_mined_entity across border")
cross_silo.destroy()

# Entity die invalidation:
run_map_pass(2, 2, 4)
F["raise"]("on_entity_died", lua.table_from({"entity": extra_wall}))
check(g.storage.f3d_charts["1,2,2,4"] is None, "map cache invalidates on on_entity_died")
extra_wall.destroy()

# Tile change invalidation:
run_map_pass(2, 2, 4)
check(g.storage.f3d_charts["1,2,2,4"] is not None, "map chunk (2,2) cached before tile change")
F["raise"]("on_player_built_tile", lua.table_from({
    "surface_index": 1,
    "tiles": [{"position": {"x": 2 * 32 + 1, "y": 2 * 32 + 1}}],
}, recursive=True))
check(g.storage.f3d_charts["1,2,2,4"] is None, "map cache invalidates on tile change")

# Chunk charted & chunk deleted invalidation:
run_map_pass(2, 2, 4)
F["raise"]("on_chunk_charted", lua.table_from({"surface_index": 1, "position": {"x": 2, "y": 2}}, recursive=True))
check(g.storage.f3d_charts["1,2,2,4"] is None, "map cache invalidates on on_chunk_charted")
run_map_pass(2, 2, 4)
F["raise"]("on_chunk_deleted", lua.table_from({"surface_index": 1, "positions": [{"x": 2, "y": 2}]}, recursive=True))
check(g.storage.f3d_charts["1,2,2,4"] is None, "map cache invalidates on on_chunk_deleted")

# Map job resume across budget ticks + repeated `map` request + save/load mid-strip:
F.charted["-2,2"] = True
dense_map = [spawn("stone-wall", -2 * 32 + 0.5 + i % 32, 2 * 32 + 0.5 + i // 32, force="player") for i in range(800)]
send({"t": "budget", "u": 120})
tick(1)
take()
resumes_before = int(map_mod.counts.resumes)
send({"t": "map", "cx1": -2, "cy1": 2, "cx2": -2, "cy2": 2, "res": 2})
tick(2)
check(g.storage.f3d.map.job is not None and int(g.storage.f3d.map.job.step) >= 1,
      f"map busy chunk is mid-strip after 2 low-budget ticks: {g.storage.f3d.map.job}")
# Repeat `map` request covering (-2,2) must resume existing job without dropping/restarting it!
step_before_req = int(g.storage.f3d.map.job.step)
send({"t": "map", "cx1": -2, "cy1": 2, "cx2": -2, "cy2": 2, "res": 2})
check(g.storage.f3d.map.job is not None and int(g.storage.f3d.map.job.step) == step_before_req
      and int(map_mod.counts.resumes) == resumes_before + 1,
      "map repeat request resumes active job without restarting")
# Simulate save/load mid-strip by wiping module-local scratches:
check(bool(g.F_clear_upval(map_mod.tick, "scratches")), "cleared map module-local scratches")
resumed_map_chart = None
for _ in range(30):
    tick(1)
    for m in of_type(take(), "chart"):
        if (m["cx"], m["cy"]) == (-2, 2):
            resumed_map_chart = m
    if resumed_map_chart:
        break
check(resumed_map_chart and resumed_map_chart["n"] == 16 and len(resumed_map_chart["px"]) == 256
      and sum(1 for p in resumed_map_chart["px"] if resumed_map_chart["pal"][p] == [204, 217, 204]) >= 180,
      f"map mid-strip save/load resumes cleanly without dropping chunk: {bool(resumed_map_chart)}")
for e in dense_map:
    e.destroy()
for e in map_ents:
    e.destroy()
F.pollution = lua.eval("{}")
send({"t": "budget", "u": 600})
tick(1)
take()


# 3. lod.lua: job resume, overlay_cache hit, bounding_box invalidation, on vs off parity, latency/oldest counters.
F.charted["1,1"] = True
F.charted["2,1"] = True
F.pollution = lua.eval('{["1,1"] = 88.2}')
lod_ents = [
    spawn("small-lamp", 1 * 32 + 3.5, 1 * 32 + 3.5, force="player"),
    spawn("stone-furnace", 1 * 32 + 11.0, 1 * 32 + 3.0, force="player"),
    spawn("assembling-machine-1", 1 * 32 + 19.5, 1 * 32 + 11.5, force="player"),
    spawn("tree-01", 1 * 32 + 25.5, 1 * 32 + 21.5, force="neutral"),
    spawn("transport-belt", 1 * 32 + 5.5, 1 * 32 + 19.5, force="player"),
]


def run_lod_want(cx, cy, res):
    used_sum = 0
    send({"t": "lod_sub", "si": 1, "res": res, "act": "want", "c": [[cx, cy]]})
    got = None
    for _ in range(30):
        tick(1)
        used_sum += int(g.storage.f3d.bud.jobs.lod or 0)
        for m in of_type(take(), "lod"):
            if (m["cx"], m["cy"], m["res"]) == (cx, cy, res):
                got = m
        if got is not None:
            break
    return got, used_sum


# Legacy OFF baselines for macro (res=8) and fine (res=2):
perf_cmd("lod_cache_resume off")
off_lod_m, off_lod_m_units = run_lod_want(1, 1, 8)
off_lod_f, off_lod_f_units = run_lod_want(1, 1, 2)
check(off_lod_m and off_lod_f and "none" not in off_lod_m and "none" not in off_lod_f,
      f"lod off baselines produced macro & fine messages: {off_lod_m}, {off_lod_f}")

# ON mode:
perf_cmd("lod_cache_resume on")
g.storage.f3d_lod = None
on_lod_m1, on_lod_m1_units = run_lod_want(1, 1, 8)
on_lod_f1, on_lod_f1_units = run_lod_want(1, 1, 2)
check(norm_lod(on_lod_m1) == norm_lod(off_lod_m), "lod macro first pass matches off wire output")
check(norm_lod(on_lod_f1) == norm_lod(off_lod_f), "lod fine first pass matches off wire output")

# Repeat pass: hits overlay_cache for both macro and fine, spends 1-2 work units, 0 entity/tile reads inside lod!
lua.execute("""
local s = game.surfaces[1]
local lod = package.loaded["scripts.lod"]
F_68_orig_find = s.find_entities_filtered
F_68_orig_tile = s.get_tile
F_68_orig_lod_tick = lod.tick
F_68_in_lod = false
F_68_lod_finds, F_68_lod_tiles = 0, 0
lod.tick = function(...)
  F_68_in_lod = true
  local r = { F_68_orig_lod_tick(...) }
  F_68_in_lod = false
  return table.unpack(r)
end
rawset(s, "find_entities_filtered", function(f)
  if F_68_in_lod then F_68_lod_finds = F_68_lod_finds + 1 end
  return F_68_orig_find(f)
end)
rawset(s, "get_tile", function(x, y)
  if F_68_in_lod then F_68_lod_tiles = F_68_lod_tiles + 1 end
  return F_68_orig_tile(x, y)
end)
""")
lod_hits_0 = int(lod_mod.counts.cache_hits)
F.pollution = lua.eval('{["1,1"] = 120.4}')  # live pollution must still reflect on cached hit!
on_lod_m2, on_lod_m2_units = run_lod_want(1, 1, 8)
on_lod_f2, on_lod_f2_units = run_lod_want(1, 1, 2)
lod_finds_2 = int(lua.eval("F_68_lod_finds"))
lod_tiles_2 = int(lua.eval("F_68_lod_tiles"))
lua.execute('rawset(game.surfaces[1], "find_entities_filtered", F_68_orig_find); rawset(game.surfaces[1], "get_tile", F_68_orig_tile); package.loaded["scripts.lod"].tick = F_68_orig_lod_tick')
check(int(lod_mod.counts.cache_hits) == lod_hits_0 + 2,
      f"lod repeat macro+fine hit overlay_cache ({lod_hits_0} -> {lod_mod.counts.cache_hits})")
check(on_lod_m2_units < off_lod_m_units and on_lod_f2_units < off_lod_f_units,
      f"lod repeat uses lower work units: macro {on_lod_m2_units} < {off_lod_m_units}, fine {on_lod_f2_units} < {off_lod_f_units}")
check(lod_finds_2 == 0 and lod_tiles_2 == 0,
      f"lod repeat cache hit makes 0 entity/tile reads: finds={lod_finds_2}, tiles={lod_tiles_2}")
check(on_lod_m2["pol"] == 120 and on_lod_f2["pol"] == 120
      and on_lod_m2["tl"] == off_lod_m["tl"] and on_lod_m2["el"] == off_lod_m["el"]
      and on_lod_f2["tl"] == off_lod_f["tl"] and on_lod_f2["el"] == off_lod_f["el"],
      "lod cached hit preserves tl/el parity while updating live pollution")

# Exact bounding_box build/mine/die/tile/chunk invalidation on lod.lua:
# rocket-silo at x=2*32+0.5 = 64.5 (chunk 2,1) straddles border into chunk (1,1) via bounding_box!
lod_silo = spawn("rocket-silo", 2 * 32 + 0.5, 1 * 32 + 16.5, force="player")
F["raise"]("script_raised_built", lua.table_from({"entity": lod_silo}))
check(g.storage.f3d_lod["1,1,1,8"] is None and g.storage.f3d_lod["1,1,1,2"] is None
      and g.storage.f3d_lod["1,2,1,8"] is None,
      "lod bounding_box invalidation clears both (1,1) and (2,1) across all resolutions")
run_lod_want(1, 1, 8)
F["raise"]("on_player_mined_entity", lua.table_from({"entity": lod_silo}))
check(g.storage.f3d_lod["1,1,1,8"] is None, "lod cache invalidates on on_player_mined_entity")
lod_silo.destroy()

run_lod_want(1, 1, 8)
dead_lamp = spawn("small-lamp", 1 * 32 + 1.5, 1 * 32 + 1.5, force="player")
F["raise"]("script_raised_built", lua.table_from({"entity": dead_lamp}))
run_lod_want(1, 1, 8)
F["raise"]("on_entity_died", lua.table_from({"entity": dead_lamp}))
check(g.storage.f3d_lod["1,1,1,8"] is None, "lod cache invalidates on on_entity_died")
dead_lamp.destroy()

run_lod_want(1, 1, 8)
F["raise"]("script_raised_set_tiles", lua.table_from({
    "surface_index": 1,
    "tiles": [{"position": {"x": 1 * 32 + 3, "y": 1 * 32 + 3}}],
}, recursive=True))
check(g.storage.f3d_lod["1,1,1,8"] is None, "lod cache invalidates on tile change")

run_lod_want(1, 1, 8)
F["raise"]("on_chunk_charted", lua.table_from({"surface_index": 1, "position": {"x": 1, "y": 1}}, recursive=True))
check(g.storage.f3d_lod["1,1,1,8"] is None, "lod cache invalidates on on_chunk_charted")
run_lod_want(1, 1, 8)
F["raise"]("on_chunk_deleted", lua.table_from({"surface_index": 1, "positions": [{"x": 1, "y": 1}]}, recursive=True))
check(g.storage.f3d_lod["1,1,1,8"] is None, "lod cache invalidates on on_chunk_deleted")

# LOD fine job resume across budget ticks, repeated want, save/load mid-job, and latency/oldest counters:
F.charted["-2,-2"] = True
dense_lod = [spawn("stone-wall", -2 * 32 + 0.5 + (i % 20) * 1.5, -2 * 32 + 0.5 + (i // 20) * 1.5, force="player") for i in range(300)]
send({"t": "budget", "u": 50})
tick(1)
take()
lod_res_before = int(lod_mod.counts.resumes)
send({"t": "lod_sub", "si": 1, "res": 2, "act": "want", "c": [[-2, -2], [1, 1]]})
tick(1)
# This chunk has a shore: read first, a few lines a tick (far_shore.lua), and no slice before that is done.
lod_shore_ticks = 1
while g.storage.f3d.lod.shore is not None and g.storage.f3d.lod.shore.w is not None and lod_shore_ticks < 10:
    check(int(g.storage.f3d.lod.job.step) < 0, "no slice of a fine chunk while its shore is being read")
    tick(1)
    lod_shore_ticks += 1
check(1 < lod_shore_ticks < 6, f"the shore of a chunk in cells of 2 takes a few ticks of a small budget: {lod_shore_ticks}")
# Budget 50 is call_pace pressure 2 (budget.pressure()): lod.tick runs one fine slice a tick, so the first tick
# only sets the job up (step 0) and the first strip comes on the next tick.
lod_step_t1 = int(g.storage.f3d.lod.job.step) if g.storage.f3d.lod.job is not None else -99
check(g.storage.f3d.lod.job is not None and lod_step_t1 >= 0,
      f"lod fine job slices across budget ticks: step {lod_step_t1} after one tick")
tick(1)
check(g.storage.f3d.lod.job is not None and int(g.storage.f3d.lod.job.step) > lod_step_t1,
      f"lod fine job advances a slice on the next budget tick: {lod_step_t1} -> {g.storage.f3d.lod.job and g.storage.f3d.lod.job.step}")
check(g.storage.f3d.lod.job is not None and int(lod_mod.counts.oldest_age) > 0
      and int(lod_mod.counts.max_oldest_age) >= int(lod_mod.counts.oldest_age),
      f"lod oldest_age tracks pending queue age: oldest={lod_mod.counts.oldest_age}, max={lod_mod.counts.max_oldest_age}")
lod_step_before = int(g.storage.f3d.lod.job.step)
send({"t": "lod_sub", "si": 1, "res": 2, "act": "want", "c": [[-2, -2], [1, 1]]})
check(g.storage.f3d.lod.job is not None and int(g.storage.f3d.lod.job.step) == lod_step_before
      and int(lod_mod.counts.resumes) == lod_res_before + 1,
      "lod repeat want resumes active fine job without dropping/restarting")
# Simulate save/load mid-job by clearing module-local fine_scratches:
check(bool(g.F_clear_upval(lod_mod.tick, "fine_scratches")), "cleared lod module-local fine_scratches")
got_n2 = None
for _ in range(30):
    tick(1)
    for m in of_type(take(), "lod"):
        if (m["cx"], m["cy"], m["res"]) == (-2, -2, 2):
            got_n2 = m
    if got_n2 and g.storage.f3d.lod.job is None and g.storage.f3d.lod.queue is None:
        break
check(got_n2 and sum(got_n2["el"][2::3]) == 256,
      f"lod mid-job save/load resumes cleanly without dropping chunk: {bool(got_n2)}")
check(int(lod_mod.counts.completed) > 0 and int(lod_mod.counts.max_latency) >= int(lod_mod.counts.last_latency)
      and int(lod_mod.counts.oldest_age) == 0,
      f"lod latency & idle oldest_age counters valid: completed={lod_mod.counts.completed}, last_lat={lod_mod.counts.last_latency}, max_lat={lod_mod.counts.max_latency}, oldest={lod_mod.counts.oldest_age}")

# Verify parity of resumed fine chunk vs off:
perf_cmd("lod_cache_resume off")
off_n2, _ = run_lod_want(-2, -2, 2)
perf_cmd("lod_cache_resume on")
check(norm_lod(got_n2) == norm_lod(off_n2), "lod resumed fine chunk matches legacy off output identically")
perf_cmd("lod_cache_resume default")

for e in dense_lod:
    e.destroy()
for e in lod_ents:
    e.destroy()
F.pollution = lua.eval("{}")
send({"t": "budget", "u": 600})
tick(1)
take()


# 4. Save/load migration safety: legacy 3-tuple f3d_charts + legacy lod.job with ep/ef/prio/cov + missing f3d_lod.
lua.execute("""
  storage.f3d_lod = nil
  storage.f3d_charts = { n = 1, ["1,1,1,4"] = { game.tick, 0, "player" } }
  storage.f3d.lod.job = {
    si = 1, cx = 1, cy = 1, res = 4, step = 1, count = 1, strips = 1,
    tl_str = "1,64",
    ep = (function() local t={} for i=1,64 do t[i]=0 end return t end)(),
    ef = (function() local t={} for i=1,64 do t[i]=0 end return t end)(),
    prio = (function() local t={} for i=1,64 do t[i]=0 end return t end)(),
    cov = (function() local t={} for i=1,64 do t[i]=0 end return t end)(),
  }
""")
tick(3)
mig_lods = [m for m in of_type(take(), "lod") if (m["cx"], m["cy"], m["res"]) == (1, 1, 4)]
check(len(mig_lods) == 1 and g.storage.f3d.lod.job is None,
      f"save/load migration: legacy lod.job completes cleanly without error: {mig_lods}")
on_mig_map, _ = run_map_pass(1, 1, 4)
check(on_mig_map is not None and g.storage.f3d_charts["1,1,1,4"] is not None,
      "save/load migration: legacy 3-tuple f3d_charts entry upgrades cleanly")


# 5. Two-peer `F_flatten(storage)` determinism (warm Peer A vs cold Peer B joining mid-job).
fresh_world()
tp_raw_next, tp_raw_pairs = g.next, g.pairs
lua.execute("""
local raw_next = next
local function kcmp(a, b)
  local ta, tb = type(a), type(b)
  if ta ~= tb then return ta < tb end
  if ta == "number" or ta == "string" then return a < b end
  if ta == "boolean" then return (not a) and b end
  return tostring(a) < tostring(b)
end
local function sorted_keys(t)
  local ks = {}
  for k in raw_next, t do ks[#ks + 1] = k end
  table.sort(ks, kcmp)
  return ks
end
function next(t, k)
  if raw_next(t) == nil then return nil end
  local ks = sorted_keys(t)
  local i = 0
  if k ~= nil then
    for j = 1, #ks do if rawequal(ks[j], k) then i = j break end end
  end
  local nk = ks[i + 1]
  if nk == nil then return nil end
  return nk, rawget(t, nk)
end
function pairs(t)
  local mt = getmetatable(t)
  if mt and mt.__pairs then return mt.__pairs(t) end
  local ks = sorted_keys(t)
  local i = 0
  return function()
    while true do
      i = i + 1
      local k = ks[i]
      if k == nil then return nil end
      local v = rawget(t, k)
      if v ~= nil then return k, v end
    end
  end, t, nil
end
if not F_load_peer then
  function F_load_peer(control_path)
    local saved = {}
    for k, v in pairs(package.loaded) do
      if type(k) == "string" and k:sub(1, 8) == "scripts." then saved[k] = v end
    end
    for k in pairs(saved) do package.loaded[k] = nil end
    local function req(name)
      local v = package.loaded[name]
      if v ~= nil then return v end
      for _, searcher in ipairs(package.searchers) do
        local loader, extra = searcher(name)
        if type(loader) == "function" then
          local r = loader(name, extra)
          if package.loaded[name] == nil then package.loaded[name] = r == nil and true or r end
          return package.loaded[name]
        end
      end
      error("F_load_peer: no module " .. tostring(name))
    end
    local old_require = require
    local old_handlers, old_on_init, old_on_load, old_on_config = F.handlers, F.on_init, F.on_load, F.on_config
    local old_commands, old_command, old_zenith = F.commands, F.command, F.remote.zenith
    F.handlers, F.commands, F.remote.zenith = {}, {}, nil
    require = req
    assert(loadfile(control_path))()
    require = old_require
    local peer = { handlers = F.handlers, on_load = F.on_load, loaded = {} }
    for k, v in pairs(package.loaded) do
      if type(k) == "string" and k:sub(1, 8) == "scripts." then peer.loaded[k] = v end
    end
    peer.loaded["scripts.barrier"].rethrow = true
    for k in pairs(peer.loaded) do package.loaded[k] = saved[k] end
    F.handlers, F.on_init, F.on_load, F.on_config = old_handlers, old_on_init, old_on_load, old_on_config
    F.commands, F.command, F.remote.zenith = old_commands, old_command, old_zenith
    return peer
  end
  local function is_object(v) return type(v) == "table" and getmetatable(v) ~= nil end
  function F_deep_copy(v, memo)
    memo = memo or {}
    if type(v) ~= "table" or is_object(v) then return v end
    if memo[v] then return memo[v] end
    local out = {}
    memo[v] = out
    for k, x in pairs(v) do out[F_deep_copy(k, memo)] = F_deep_copy(x, memo) end
    return out
  end
  local function key_str(k)
    if is_object(k) then return "<obj " .. tostring(k) .. ">"
    elseif type(k) == "number" then return string.format("%.17g", k) end
    return type(k) .. ":" .. tostring(k)
  end
  local function val_str(v)
    if is_object(v) then return "<obj " .. tostring(v) .. ">"
    elseif type(v) == "number" then return string.format("%.17g", v) end
    return type(v) .. ":" .. tostring(v)
  end
  function F_flatten(root)
    local lines, stack = {}, {}
    local function walk(t, path)
      if stack[t] then lines[#lines + 1] = path .. " = <cycle>"; return end
      stack[t] = true
      local any = false
      for k, v in pairs(t) do
        any = true
        local p = path .. "/" .. key_str(k)
        if type(v) == "table" and not is_object(v) then walk(v, p) else lines[#lines + 1] = p .. " = " .. val_str(v) end
      end
      if not any then lines[#lines + 1] = path .. " = {}" end
      stack[t] = nil
    end
    walk(root, "")
    table.sort(lines)
    return table.concat(lines, "\\n")
  end
  local function raise_on(handlers, id, data)
    local f = handlers[id]
    if f then data.name = id; data.tick = game.tick; f(data) end
  end
  function F_two_tick(peer_a, peer_b)
    game.tick = game.tick + 1
    local queue = F.destroyed_queue
    F.destroyed_queue = {}
    for _, p in ipairs({ peer_a, peer_b }) do
      storage = p.storage
      for _, n in ipairs(queue) do
        raise_on(p.handlers, defines.events.on_object_destroyed, { registration_number = n, useful_id = 0, type = 1 })
      end
      raise_on(p.handlers, defines.events.on_tick, {})
      p.storage = storage
    end
    storage = peer_a.storage
  end
  function F_two_packet(peer_a, peer_b, payload, port)
    for _, p in ipairs({ peer_a, peer_b }) do
      storage = p.storage
      raise_on(p.handlers, defines.events.on_udp_packet_received, { payload = payload, source_port = port, player_index = 0 })
      p.storage = storage
    end
    storage = peer_a.storage
  end
end
""")

try:
    F.charted["-1,-2"] = True
    F.charted["-2,-2"] = True
    tp_ents = [spawn("stone-wall", -2 * 32 + 0.5 + i % 32, -2 * 32 + 0.5 + i // 32, force="player") for i in range(400)]

    peer_a = g.F_load_peer(str(MOD / "control.lua"))
    h0 = F.handlers
    F.handlers = peer_a.handlers
    peer_a.on_load()
    peer_a.loaded["scripts.session"].perf_command(lua.table_from({"parameter": "lod_cache_resume on"}))

    send({"t": "hello", "v": 1, "sid": "tp-68", "w": 1, "lod": 1,
          **({"bin": protocol.WIRE_VERSION} if BINARY else {})})
    send({"t": "budget", "u": 120})
    tick(4)
    # Warm (-1,-2) on Peer A and leave (-2,-2) mid-job for both map and lod!
    send({"t": "map", "cx1": -1, "cy1": -2, "cx2": -1, "cy2": -2, "res": 4})
    send({"t": "lod_sub", "si": 1, "res": 8, "act": "want", "c": [[-1, -2]]})
    tick(4)
    send({"t": "map", "cx1": -2, "cy1": -2, "cx2": -2, "cy2": -2, "res": 2})
    send({"t": "lod_sub", "si": 1, "res": 2, "act": "want", "c": [[-2, -2]]})
    tick(2)
    F.take_sent()

    # Peer B joins mid-game with cold module-local caches while Peer A has warm caches & scratches!
    peer_b = g.F_load_peer(str(MOD / "control.lua"))
    peer_a["storage"] = g.storage
    peer_b["storage"] = g.F_deep_copy(g.storage)
    g.storage = peer_b["storage"]
    if peer_b["on_load"]:
        peer_b["on_load"]()
    g.storage = peer_a["storage"]

    # Finish mid-job work and run repeat cached passes on both peers:
    for _ in range(15):
        g.F_two_tick(peer_a, peer_b)

    g.F_two_packet(peer_a, peer_b, _json.dumps({"t": "map", "cx1": -1, "cy1": -2, "cx2": -2, "cy2": -2, "res": 4}), CLIENT_PORT)
    g.F_two_packet(peer_a, peer_b, _json.dumps({"t": "lod_sub", "si": 1, "res": 8, "act": "want", "c": [[-1, -2], [-2, -2]]}), CLIENT_PORT)
    for _ in range(6):
        g.F_two_tick(peer_a, peer_b)

    # Mutate entity + tile across both peers and re-query:
    tp_new = spawn("wooden-chest", -1 * 32 + 4.5, -2 * 32 + 4.5, force="player")
    for p_ in (peer_a, peer_b):
        g.storage = p_["storage"]
        p_["handlers"][g.defines.events.script_raised_built](
            lua.table_from({"name": g.defines.events.script_raised_built, "tick": g.game.tick, "entity": tp_new})
        )
        p_["handlers"][g.defines.events.script_raised_set_tiles](
            lua.table_from({"name": g.defines.events.script_raised_set_tiles, "tick": g.game.tick,
                            "surface_index": 1, "tiles": [{"position": {"x": -2 * 32 + 1, "y": -2 * 32 + 1}}]}, recursive=True)
        )
        p_["storage"] = g.storage
    g.storage = peer_a["storage"]

    g.F_two_packet(peer_a, peer_b, _json.dumps({"t": "map", "cx1": -1, "cy1": -2, "cx2": -2, "cy2": -2, "res": 4}), CLIENT_PORT)
    g.F_two_packet(peer_a, peer_b, _json.dumps({"t": "lod_sub", "si": 1, "res": 2, "act": "want", "c": [[-1, -2], [-2, -2]]}), CLIENT_PORT)
    for _ in range(15):
        g.F_two_tick(peer_a, peer_b)

    flat_a = g.F_flatten(peer_a["storage"])
    flat_b = g.F_flatten(peer_b["storage"])
    if flat_a != flat_b:
        la, lb = set(str(flat_a).splitlines()), set(str(flat_b).splitlines())
        print("ONLY IN A:", sorted(la - lb)[:20])
        print("ONLY IN B:", sorted(lb - la)[:20])
    check(flat_a == flat_b, "fg_cache_resume: two-peer storage determinism holds across warm/cold caches & mid-job join")
    perf_cmd("lod_cache_resume default")
    F.handlers = h0
finally:
    g.next, g.pairs = tp_raw_next, tp_raw_pairs
