#!/usr/bin/env python3
"""A small factory on the belt truth test's scratch world, recorded as a normal fixture: what the older recordings don't hold.
Station K, all in reach of one another: yellow, fast, bulk and stack inserters taking from and putting on belts, drills onto a belt that
side-loads, a splitter with an input priority, one with an output priority, one with a filter, an underground, a half-full sushi loop that
its own inserters keep moving, and items stacked 4.

    python tools/belt_works_track.py --record works --seconds 25 [belt_truth.py's options]

Besides what every fixture has it writes `bt_K_world.json` for tools/quick_belts.py: the inserters and drills with their targets and
places, the splitters' settings, and every change of a hand (item, count, place), a drill's progress and a machine's status.
Without a window (--godot-arg=--headless) the recording comes out whole but its live run has no drawn frames to judge: it ends INVALID with
only that reason; --from-run <its folder> --allow-invalid keeps it, marked.
Everything else is tools/belt_truth.py's (this file adds a station to it and changes none of its own)."""
import json
import pathlib
import shutil
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import belt_truth_fixture as X  # noqa: E402
import belt_truth_run as R  # noqa: E402
import belt_truth_track as T  # noqa: E402

T.REGIONS["works"] = ("K", (-17, 2, 14, 21), "inserters (yellow, fast, bulk, stack) and drills on belts, splitters with priorities and a filter, "
                      "a side-load, an underground, a sushi loop, stacked items")
T.STATIONS["K"] = (-1.5, 11.5)  # (over the underground: no belt there to carry the character off)

BUILD_K_LUA = r"""
local s, f = BT.s, BT.f
local Y, Q = "transport-belt", "fast-transport-belt"
local function put(name, x, y, d, extra)
  local t = {name = name, position = {x, y}, direction = d, force = f}
  for k, v in pairs(extra or {}) do t[k] = v end
  return assert(s.create_entity(t), name .. " at " .. x .. "," .. y)
end
pcall(function() f.bulk_inserter_capacity_bonus = 4 end)
local sa = script.active_mods["space-age"] ~= nil
local stacker = sa and "stack-inserter" or "bulk-inserter"
for _, p in ipairs({{-9, 7}, {-2, 14}, {14, 19}}) do put("substation", p[1], p[2], 0) end
local eei = put("electric-energy-interface", -2, 17, 0)
eei.power_production = 1000000000
eei.electric_buffer_size = 1000000000
for x = -18, 16 do BT.belt(Q, x, 3, 4) end
BT.src(Q, -18, 3, 4, {"iron-plate"})
BT.sink(Q, 16, 3, 4)
put("inserter", -11.5, 4.5, 0)
put("fast-inserter", -9.5, 4.5, 0)
put("bulk-inserter", -7.5, 4.5, 0)
put(stacker, -5.5, 4.5, 0)
for x = -14, 4 do BT.belt(Y, x, 5, 4) end
BT.chest(-3.5, 7.5, {"iron-gear-wheel"}, false)
put("fast-inserter", -3.5, 6.5, 8)
BT.chest(0.5, 7.5, nil, true)
put("inserter", 0.5, 6.5, 0)
local a = put("splitter", 5.5, 6, 4)
a.splitter_output_priority = "right"
a.splitter_filter = {name = "iron-gear-wheel"}
for _, y in ipairs({5, 6}) do for x = 6, 18 do BT.belt(Y, x, y, 4) end BT.sink(Y, 18, y, 4) end
for x = -18, -7 do BT.belt(Q, x, 8, 4) BT.belt(Q, x, 9, 4) end
BT.src(Q, -18, 8, 4, {"iron-plate"}, "loader")
BT.src(Q, -18, 9, 4, {"copper-plate"})
local b = put("fast-splitter", -5.5, 9, 4)
b.splitter_input_priority = "left"
for x = -5, 3 do BT.belt(Q, x, 8, 4) end
local c = put("fast-splitter", 4.5, 9, 4)
c.splitter_output_priority = "right"
for x = 5, 18 do BT.belt(Q, x, 8, 4) BT.belt(Y, x, 9, 4) end
BT.sink(Q, 18, 8, 4)
BT.sink(Y, 18, 9, 4)
for x = -18, 18 do if x < -4 or x > 1 then BT.belt(Q, x, 11, 4) end end
put("fast-underground-belt", -3.5, 11.5, 4, {type = "input"})
put("fast-underground-belt", 1.5, 11.5, 4, {type = "output"})
BT.src(Q, -18, 11, 4, {"copper-plate"}, "loader")
BT.sink(Q, 18, 11, 4)
for x = -14, -7 do for y = 13, 18 do s.create_entity({name = "iron-ore", position = {x + 0.5, y + 0.5}, amount = 4000000000}) end end
for y = 18, 12, -1 do BT.belt(Y, -10, y, 0) end
for i, p in ipairs({{-11.5, 14.5, 4}, {-11.5, 17.5, 4}, {-7.5, 14.5, 12}, {-7.5, 17.5, 12}}) do
  local d = put("electric-mining-drill", p[1], p[2], p[3])
  if i % 2 == 0 then d.get_module_inventory().insert({name = "speed-module-2", count = 3}) end
end
local loop = {}
for x = 0, 11 do loop[#loop + 1] = BT.belt(Y, x, 13, 4) end
for y = 13, 14 do loop[#loop + 1] = BT.belt(Y, 12, y, 8) end
for x = 12, 1, -1 do loop[#loop + 1] = BT.belt(Y, x, 15, 12) end
for y = 15, 14, -1 do loop[#loop + 1] = BT.belt(Y, 0, y, 0) end
local kinds, k = {"iron-plate", "copper-plate", "iron-gear-wheel", "copper-cable"}, 0
for _, e in ipairs(loop) do
  for i = 1, 2 do
    k = k + 1
    e.get_transport_line(i).insert_at(0.1, {name = kinds[(k * 7 + math.floor(k / 5)) % 4 + 1], count = 1})
  end
end
put("inserter", 4.5, 14.5, 0)
put("fast-inserter", 7.5, 14.5, 0)
put("bulk-inserter", 9.5, 14.5, 8)
local top = sa and "turbo-transport-belt" or "express-transport-belt"
for x = 18, 2, -1 do BT.belt(x > 16 and Y or top, x, 17, 12) end
BT.sink(top, 2, 17, 12)
BT.feed_at(18.5, 17.5, {"electronic-circuit"}, sa and 4 or 1)
BT.chest(6.5, 19.5, nil, true)
put("fast-inserter", 6.5, 18.5, 0)
BT.chest(10.5, 19.5, {"copper-cable"}, false)
put(stacker, 10.5, 18.5, 8)
rcon.print("station K built: " .. #s.find_entities_filtered({area = {{-17, 2}, {14, 21}}, type = "inserter"}) .. " inserters, "
  .. #s.find_entities_filtered({area = {{-17, 2}, {14, 21}}, type = "mining-drill"}) .. " drills, " .. #s.find_entities_filtered({area = {{-17, 2}, {14, 21}}, type = "splitter"}) .. " splitters")
"""
T.build_commands = lambda: [T.sc(T.HELPERS_LUA), T.sc(T.SETUP_LUA), T.sc(BUILD_K_LUA), T.sc(T.TICK_LUA)]

# What the belts' own recorder leaves out, while it records (its BT.rec is set): script.on_event beside its on_nth_tick.
WORLD_LUA = r"""
local s = BT.s
local area = {{-30, 0}, {30, 22}}
local function fx(v) return math.floor(v * 256 + 0.5) end
local function pos(p) return {fx(p.x), fx(p.y)} end
local actors, ents, targets, seen, split, names, nameid = {}, {}, {}, {}, {}, {}, {}
local function target(e)
  if not (e and e.valid and e.unit_number) then return 0 end
  if not seen[e.unit_number] then
    seen[e.unit_number] = true
    targets[#targets + 1] = {e.unit_number, e.name, e.type, pos(e.position)}
  end
  return e.unit_number
end
for _, e in ipairs(s.find_entities_filtered({area = area, type = {"inserter", "mining-drill"}})) do
  local r = {u = e.unit_number, n = e.name, t = e.type, p = pos(e.position), d = e.direction, pk = 0, dr = target(e.drop_target), dp = pos(e.drop_position)}
  if e.type == "inserter" then r.pk = target(e.pickup_target) r.pp = pos(e.pickup_position) end
  actors[#actors + 1] = r
  ents[#ents + 1] = e
end
for _, e in ipairs(s.find_entities_filtered({area = area, type = "splitter"})) do
  local n = e.splitter_filter and e.splitter_filter.name
  split[tostring(e.unit_number)] = {e.splitter_input_priority, e.splitter_output_priority, n and (type(n) == "string" and n or n.name) or ""}
end
local status = {}
for k, v in pairs(defines.entity_status) do status[tostring(v)] = k end
local acts, hands, sts, last, lasth, lasts, from, began = {}, {}, {}, {}, {}, {}, nil, false
local function each(t)
  local row, hrow, srow = {t}, {t}, {t}
  for j, e in ipairs(ents) do
    local v
    if e.type == "inserter" then
      local h, p = e.held_stack, e.held_stack_position
      local ok = h.valid_for_read
      v = ok and h.count or 0
      local n = 0
      if ok then
        n = nameid[h.name]
        if not n then names[#names + 1] = h.name n = #names nameid[h.name] = n end
      end
      local x, y = fx(p.x), fx(p.y)
      local key = n .. "," .. x .. "," .. y
      if key ~= lasth[j] then
        lasth[j] = key
        hrow[#hrow + 1] = j hrow[#hrow + 1] = n hrow[#hrow + 1] = x hrow[#hrow + 1] = y
      end
    else
      v = math.floor((e.mining_progress + e.bonus_mining_progress) * 10000 + 0.5)
    end
    if v ~= last[j] then row[#row + 1] = j row[#row + 1] = v last[j] = v end
    if e.status ~= lasts[j] then srow[#srow + 1] = j srow[#srow + 1] = e.status lasts[j] = e.status end
  end
  if #row > 1 then acts[#acts + 1] = row end
  if #hrow > 1 then hands[#hands + 1] = hrow end
  if #srow > 1 then sts[#sts + 1] = srow end
end
script.on_event(defines.events.on_tick, function(ev)
  from = from or ev.tick
  each(ev.tick)
  if BT.rec then began = true elseif began then
    script.on_event(defines.events.on_tick, nil)
    helpers.write_file("bt_K_world.json", helpers.table_to_json({actors = actors, targets = targets, splitters = split, names = names, status = status,
      windows = {{from = from, to = ev.tick, acts = acts, hands = hands, sts = sts, snap = {}, bst = {}}}}), false)
  end
end)
rcon.print("world recorder: " .. #actors .. " inserters and drills")
"""
T.STATION_LUA = dict(T.STATION_LUA, K=(WORLD_LUA, 'rcon.print("world recorder done")'))


def main(argv):
    if "--record" not in argv:
        raise SystemExit(__doc__)
    kept = []
    station = R.Run.station

    def with_world(self, st, *a, **k):
        got = station(self, st, *a, **k)
        if st == "K":
            out = self.out / "bt_K_world.json"
            shutil.copyfile(self.server.data_dir / "script-output" / "bt_K_world.json", out)
            kept.append(out)
        return got

    R.Run.station = with_world
    rc = R.main(["--stations", "K", "--seconds", "25", *argv])
    dest = X.fixture_path(argv[argv.index("--record") + 1])
    if "--from-run" in argv:
        kept.append(pathlib.Path(argv[argv.index("--from-run") + 1]) / "bt_K_world.json")
    if dest.exists() and kept:
        w = json.loads(kept[-1].read_text(encoding="utf-8"))
        (dest / kept[-1].name).write_text(json.dumps(w, separators=(",", ":")), encoding="utf-8")
        print("bt_K_world.json: %d inserters and drills, %d splitters, %d changes of a hand" % (
            len(w["actors"]), len(w["splitters"]), sum(len(r) // 2 for r in w["windows"][0]["acts"])))
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
