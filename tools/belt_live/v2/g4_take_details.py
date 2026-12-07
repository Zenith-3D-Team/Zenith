#!/usr/bin/env python3
"""Micro-probe for two remaining G4 take details:
1. Return-arc item selection (burner / basic / long / fast / bulk / stack on
   moving & standing yellow belts, ov=1).
2. Partial-stack wait timeout (waiting_for_more_items, status=37) across
   inserter, fast-inserter, bulk-inserter, and stack-inserter when belt dries up.
"""
from __future__ import annotations

import collections
import json
import math
import pathlib
import shutil
import sys
import time

V2_DIR = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(V2_DIR))
import g4_common  # noqa: E402
import det  # noqa: E402

SCENE_LUA = r"""
local f = game.forces.player
local SA = script.active_mods["space-age"] ~= nil
f.inserter_stack_size_bonus = 2
f.bulk_inserter_capacity_bonus = 11
if SA then f.belt_stack_size_bonus = 3 end

V.rows = {}
local function chest(x, y)
  local c = put("infinity-chest", x, y, "n")
  c.remove_unfiltered_items = true
  return c
end

local function add_take(name, y, kind, standing)
  local long = (kind == "long-handed-inserter")
  local by = long and y - 1 or y
  source(0, by, "e", "iron-plate")
  run(1, by, 11, "e", "transport-belt")
  if not standing then sink(12, by, "e") end
  chest(5, long and y + 3 or y + 2)
  local h = put(kind, 5, y + 1, "n", {name = name})
  if kind == "burner-inserter" then h.get_fuel_inventory().insert({name = "coal", count = 50}) end
  h.inserter_stack_size_override = 1
  V.rows[#V.rows + 1] = {name = name, u = h.unit_number, kind = kind, standing = standing,
                         x = h.position.x, y = h.position.y, ppx = h.pickup_position.x, ppy = h.pickup_position.y}
end

local y = 0
local function nxt() y = y + 12 return y end
for _, kind in ipairs({"burner-inserter", "inserter", "long-handed-inserter", "fast-inserter", "bulk-inserter"}) do
  add_take("mv_" .. kind, nxt(), kind, false)
  add_take("st_" .. kind, nxt(), kind, true)
end
if SA then
  add_take("mv_stack-inserter", nxt(), "stack-inserter", false)
end

-- Partial stack timeout tests: seed 2 items on a dead-end belt at x=5, y+2
local function add_wait(name, y, kind, ov)
  local b = put("transport-belt", 5, y, "e", {name = name .. "_b"})
  b.get_transport_line(2).insert_at(60 / 256, {name = "iron-plate", count = 1})
  b.get_transport_line(2).insert_at(140 / 256, {name = "iron-plate", count = 1})
  chest(5, y + 2)
  local h = put(kind, 5, y + 1, "n", {name = name})
  h.inserter_stack_size_override = ov
  V.rows[#V.rows + 1] = {name = name, u = h.unit_number, kind = kind, wait_test = true, ov = ov}
end

add_wait("wait_basic_ov3", nxt(), "inserter", 3)
add_wait("wait_fast_ov3", nxt(), "fast-inserter", 3)
add_wait("wait_bulk_ov8", nxt(), "bulk-inserter", 8)
if SA then
  add_wait("wait_stack_ov8", nxt(), "stack-inserter", 8)
  add_wait("wait_stack_ov4", nxt(), "stack-inserter", 4)
end

local eei = put("electric-energy-interface", -6, 10, "n")
eei.power_production = 1e9; eei.electric_buffer_size = 1e9
for yy = 0, y + 12, 12 do put("substation", -2, yy, "n") end

return helpers.table_to_json({rows = V.rows})
"""

REC_LUA = r"""
local function snap_pt(pt)
  if not (pt and pt.valid) then return {} end
  local out = {}
  for li = 1, 2 do
    local line = pt.get_transport_line(li)
    local a = {}
    for _, it in ipairs(line.get_detailed_contents()) do
      local mp = line.get_line_item_position(it.position)
      a[#a + 1] = {it.unique_id, math.floor(it.position * 256 + 0.5), mp.x, mp.y}
    end
    table.sort(a, function(x, y) return x[2] < y[2] end)
    out[li] = a
  end
  return out
end

if not V.g4td_init then
  V.g4td_init = true
  helpers.write_file("g4_td.jsonl", "", false)
end

local now = game.tick
local out = {}
for _, r in ipairs(V.rows) do
  local e = E[r.name]
  if e and e.valid then
    local hs = e.held_stack
    local c = hs.valid_for_read and hs.count or 0
    local p = e.held_stack_position
    if r.wait_test then
      if now <= 400 then
        out[#out + 1] = helpers.table_to_json({t = now, name = r.name, c = c, st = e.status, hx = p.x, hy = p.y})
      end
    elseif now >= 180 and now <= 500 then
      local pt = e.pickup_target
      out[#out + 1] = helpers.table_to_json({
        t = now, name = r.name, c = c, st = e.status, hx = p.x, hy = p.y,
        l2 = pt and snap_pt(pt)[2] or {},
      })
    end
  end
end
if #out > 0 then
  helpers.write_file("g4_td.jsonl", table.concat(out, "\n") .. "\n", true)
end
"""


def run():
    g4_common.configure_det(game_port=38136, rcon_port=38137, slot_name="scratch-td")
    out = g4_common.G4_ART / "take_details"
    out.mkdir(parents=True, exist_ok=True)
    s = det.Server()
    try:
        s.start(fresh=True)
        s.lua("game.speed = 1")
        s.lua("surface(true)")
        s.lua(det.HELPERS)
        info_str = s.lua(SCENE_LUA)
        (out / "info.json").write_text(info_str, encoding="utf-8")
        s.lua("V.g4td_init = nil every(1, [=[" + det.one_line(REC_LUA) + "]=])")
        t0 = s.tick()
        s.lua("game.speed = 20")
        s.wait_tick(t0 + 520)
        s.lua("game.tick_paused = true")
        time.sleep(0.5)
        shutil.copyfile(det.DATA / "script-output" / "g4_td.jsonl", out / "g4_td.jsonl")
    finally:
        s.stop()
    analyse(out)


def analyse(out: pathlib.Path):
    info = json.loads((out / "info.json").read_text(encoding="utf-8"))
    by_name = collections.defaultdict(list)
    for l in (out / "g4_td.jsonl").read_text(encoding="utf-8").splitlines():
        if l.strip():
            d = json.loads(l)
            by_name[d["name"]].append(d)

    lines = ["=== 1. Partial-stack wait timeouts (2 items on belt, ov=3/4/8) ==="]
    for r in info["rows"]:
        if r.get("wait_test"):
            ev = by_name[r["name"]]
            trans = []
            for x in ev:
                if not trans or (trans[-1][1], trans[-1][2]) != (x["c"], x["st"]):
                    trans.append((x["t"], x["c"], x["st"]))
            st37_n = sum(1 for x in ev if x["st"] == 37)
            lines.append(f"  {r['name']:18s} (ov={r['ov']}): st37_ticks={st37_n}, transitions={trans}")

    lines.append("\n=== 2. Return-arc pickup selection (moving & standing yellow belt, ov=1) ===")
    for r in info["rows"]:
        if not r.get("wait_test"):
            ev = by_name[r["name"]]
            hind_hits = near_h_hits = picks = 0
            sample = None
            for i in range(1, len(ev)):
                if ev[i]["c"] > 0 and ev[i - 1]["c"] == 0:
                    b1 = {it[0]: it for it in ev[i - 1]["l2"]}
                    b0 = {it[0]: it for it in ev[i]["l2"]}
                    gone = [v for uid, v in b1.items() if uid not in b0 and v[1] > 9]
                    if not gone:
                        continue
                    picks += 1
                    taken = min(gone, key=lambda v: math.hypot(v[2] - ev[i]["hx"], v[3] - ev[i]["hy"]))
                    hind = max(b1.values(), key=lambda v: v[1])
                    # Closest to hand at t-1!
                    near_h = min(b1.values(), key=lambda v: math.hypot(v[2] - ev[i - 1]["hx"], v[3] - ev[i - 1]["hy"]))
                    hind_hits += (taken[0] == hind[0])
                    near_h_hits += (taken[0] == near_h[0])
                    if taken[0] != hind[0] and sample is None:
                        sample = (ev[i]["t"], taken[1], hind[1], near_h[1],
                                  [(round(ev[k]["hx"], 3), round(ev[k]["hy"], 3), ev[k]["c"]) for k in range(max(0, i - 3), i + 1)],
                                  [it[1] for it in ev[i - 1]["l2"]])
            lines.append(f"  {r['name']:24s}: picks={picks:2d} hind={hind_hits}/{picks} near_hand_t-1={near_h_hits}/{picks}" +
                         (f" miss_sample={sample}" if sample else ""))

    text = "\n".join(lines)
    (out / "analysis.txt").write_text(text, encoding="utf-8")
    print(text[:7000])


if __name__ == "__main__":
    run()
