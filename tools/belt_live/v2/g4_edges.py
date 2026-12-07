#!/usr/bin/env python3
"""Targeted Factorio 2.1 edge-case measurements for G4:
1. Exact pickup reach boundary across all 6 inserter tiers (standing + moving).
2. Stack-inserter belt stacking & merging onto partial stacks (1, 2, 3) on belt.
3. Exact put max-pushback / squeeze boundary across all 4 belt tiers & shapes
   (using a same-tier loader sink so belt speed is never capped by loader-1x1!).
4. Stacked belt items taken by inserters (stack.count = 4 on belt, ov = 1, 3, 8, 12).
5. Ground pickup (inside generated chunk bounds) & partial-stack swing waits.
"""
from __future__ import annotations

import argparse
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
local function chest(x, y, item)
  local c = put("infinity-chest", x, y, "n")
  if item then
    c.infinity_container_filters = {{index = 1, name = item, count = 100, mode = "exactly"}}
  else
    c.remove_unfiltered_items = true
  end
  return c
end

local SINK_LOADER = {
  ["transport-belt"] = "loader",
  ["fast-transport-belt"] = "fast-loader",
  ["express-transport-belt"] = "express-loader",
  ["turbo-transport-belt"] = "turbo-loader",
}

local function full_sink(x, y, dir, belt)
  -- 1x2 loader matches belt tier speed! For dir="e", loader at x+0.5? Use 2-tile offset:
  local lname = SINK_LOADER[belt] or "loader-1x1"
  if lname == "loader-1x1" then
    return sink(x, y, dir)
  end
  local dx, dy = step(dir)
  -- 1x2 loader centered at (x + 0.5 + dx*0.5, y + 0.5 + dy*0.5) covers tiles x and x+dx
  local l = put(lname, x + 0.5 + dx * 0.5, y + 0.5 + dy * 0.5, dir, {centre = true, type = "input"})
  local c = put("infinity-chest", x + 2 * dx, y + 2 * dy, dir)
  c.remove_unfiltered_items = true
  return l, c
end

local function full_source(x, y, dir, item, belt)
  local lname = SINK_LOADER[belt] or "loader-1x1"
  if lname == "loader-1x1" then
    return source(x, y, dir, item)
  end
  local dx, dy = step(dir)
  local c = put("infinity-chest", x - 2 * dx, y - 2 * dy, dir)
  c.infinity_container_filters = {{index = 1, name = item, count = 100, mode = "exactly"}}
  local l = put(lname, x + 0.5 - dx * 0.5, y + 0.5 - dy * 0.5, dir, {centre = true, type = "output"})
  return l, c
end

local function reg(name, e, kind, extra)
  E[name] = e
  local r = {
    name = name, unit = e.unit_number, ins = e.name, kind = kind,
    x = e.position.x, y = e.position.y,
    ppx = e.pickup_position.x, ppy = e.pickup_position.y,
    dpx = e.drop_position.x, dpy = e.drop_position.y,
  }
  if extra then for k, v in pairs(extra) do r[k] = v end end
  V.rows[#V.rows + 1] = r
  return e
end

local y = -200
local function nxt() y = y + 12 return y end

-- A. Standing belt pickup reach sweep: place a single item at pos p = 0..255/256 on L2 (then L1)
-- using insert_at on a dead-end belt, let inserter try to pick for 40 ticks? Even faster:
-- test pos sweep via scheduled script on one inserter per tier!
for _, tier in ipairs({"burner-inserter", "inserter", "long-handed-inserter", "fast-inserter", "bulk-inserter", "stack-inserter"}) do
  if tier ~= "stack-inserter" or SA then
    local ry = nxt()
    local long = (tier == "long-handed-inserter")
    local by = long and ry - 1 or ry
    local b = put("transport-belt", 5, by, "e", {name = "reach_" .. tier .. "_belt"})
    chest(5, long and ry + 3 or ry + 2, nil)
    local h = put(tier, 5, ry + 1, "n", {name = "reach_" .. tier})
    if tier == "burner-inserter" then h.get_fuel_inventory().insert({name = "coal", count = 100}) end
    h.inserter_stack_size_override = 1
    reg("reach_" .. tier, h, "reach", {belt_name = "reach_" .. tier .. "_belt"})
  end
end

-- B. Put pushback / max_spot on all 4 belt tiers with matching-speed loaders & dense traffic
for _, belt in ipairs({"transport-belt", "fast-transport-belt", "express-transport-belt", "turbo-transport-belt"}) do
  if belt ~= "turbo-transport-belt" or SA then
    local ry = nxt()
    chest(5, ry, "iron-plate")
    local b = run(0, ry + 2, 12, "e", belt, "maxp_" .. belt .. "_run")
    full_sink(12, ry + 2, "e", belt)
    E["maxp_" .. belt .. "_b"] = b[1]
    every(1, "if rnd('mp_" .. belt .. "', 5) ~= 0 then feed(E['maxp_" .. belt .. "_b'], 2, 'copper-plate') end")
    local h = put("bulk-inserter", 5, ry + 1, "n")
    h.inserter_stack_size_override = 8
    reg("maxp_" .. belt, h, "maxp", {belt_tier = belt})
  end
end

-- C. Free-lane bulk & stack drops on ALL 4 belt tiers with matching-speed sinks (no loader-1x1 cap!)
for _, belt in ipairs({"transport-belt", "fast-transport-belt", "express-transport-belt", "turbo-transport-belt"}) do
  if belt ~= "turbo-transport-belt" or SA then
    local ry = nxt()
    chest(5, ry, "iron-plate")
    run(0, ry + 2, 12, "e", belt)
    full_sink(12, ry + 2, "e", belt)
    local h = put("bulk-inserter", 5, ry + 1, "n")
    h.inserter_stack_size_override = 12
    reg("free12_" .. belt, h, "free_multi", {belt_tier = belt})
    if SA then
      local ry2 = nxt()
      chest(5, ry2, "iron-plate")
      run(0, ry2 + 2, 12, "e", belt)
      full_sink(12, ry2 + 2, "e", belt)
      local h2 = put("stack-inserter", 5, ry2 + 1, "n")
      h2.inserter_stack_size_override = 16
      reg("free16_st_" .. belt, h2, "free_multi", {belt_tier = belt})
    end
  end
end

-- D. Stack-inserter merging onto existing partial stacks (count = 1, 2, 3) on a standing belt!
if SA then
  local ry = nxt()
  chest(5, ry, "iron-plate")
  local b = run(0, ry + 2, 12, "e", "transport-belt", "merge_stand_run")
  -- Dead end at x=11; we will seed [11] and test via script!
  local h = put("stack-inserter", 5, ry + 1, "n")
  h.inserter_stack_size_override = 4
  reg("stack_merge_stand", h, "merge_stand", {drop_belt = "merge_stand_drop"})
  E["merge_stand_drop"] = b[6]
end

-- E. Stacked belt items (count = 4 on belt) taken by ov=1, 3, 8, 12 inserters!
if SA then
  for _, ov in ipairs({1, 3, 8, 12}) do
    local ry = nxt()
    -- Stack inserter at (1, ry-1) facing north picks from chest(1, ry-2) and drops onto belt(1, ry)!
    chest(1, ry - 2, "iron-plate")
    local feeder = put("stack-inserter", 1, ry - 1, "n")
    feeder.inserter_stack_size_override = 4
    run(0, ry, 12, "e", "transport-belt")
    sink(12, ry, "e")
    chest(5, ry + 2, nil)
    local kind = (ov <= 3) and "fast-inserter" or (ov <= 8 and "bulk-inserter" or "stack-inserter")
    local h = put(kind, 5, ry + 1, "n")
    h.inserter_stack_size_override = ov
    reg("take_stk_" .. ov, h, "take_stk", {override = ov})
  end
end

-- F. Ground pickup inside generated chunks (y < 200!)
do
  local ry = nxt()
  every(60, "S.spill_item_stack({position = {5.5, " .. (ry + 0.5) .. "}, stack = {name = 'iron-plate', count = 1}})")
  run(0, ry + 2, 12, "e", "transport-belt")
  sink(12, ry + 2, "e")
  local h = put("fast-inserter", 5, ry + 1, "n")
  h.inserter_stack_size_override = 1
  reg("ground_fast", h, "ground")
end

-- G. Left-curve pushback onto upstream belt (controlled reproduction of Ep16 5.1%!)
do
  local ry = nxt()
  chest(7, ry + 1, "iron-plate")
  local inb = put("fast-transport-belt", 5, ry + 2, "n", {name = "lc_in"})
  E["lc_in"] = inb
  every(1, "if rnd('lc', 5) ~= 0 then feed(E['lc_in'], 1, 'copper-plate') end")
  put("fast-transport-belt", 5, ry + 1, "w", {name = "lc_curve"})
  run(4, ry + 1, 5, "w", "fast-transport-belt")
  full_sink(-1, ry + 1, "w", "fast-transport-belt")
  local h = put("bulk-inserter", 6, ry + 1, "e")
  h.inserter_stack_size_override = 4
  reg("lc_pushback", h, "lc_push", {in_belt = "lc_in", curve_belt = "lc_curve"})
end

local eei = put("electric-energy-interface", -8, -100, "n")
eei.power_production = 1e9
eei.electric_buffer_size = 1e9
for yy = -210, y + 20, 12 do put("substation", -3, yy, "n") end

return helpers.table_to_json({rows = V.rows, t0 = game.tick, max_y = y})
"""

REC_LUA = r"""
local function snap_belt(e)
  if not (e and e.valid and e.get_max_transport_line_index) then return {} end
  local out = {}
  local ok_m, ml = pcall(function() return e.get_max_transport_line_index() end)
  if not ok_m then return {} end
  for i = 1, ml do
    local items = {}
    for _, it in ipairs(e.get_transport_line(i).get_detailed_contents()) do
      items[#items + 1] = {it.unique_id, math.floor(it.position * 256 + 0.5), it.stack.count, it.stack.name}
    end
    table.sort(items, function(a, b) return a[2] < b[2] end)
    out[i] = items
  end
  return out
end

if not V.g4e_init then
  V.g4e_state = {}
  for _, r in ipairs(V.rows) do
    V.g4e_state[r.unit] = {e = E[r.name], r = r, prev_c = 0}
  end
  V.g4e_init = true
  helpers.write_file("g4_edges.jsonl", "", false)
end

-- Reach sweep driver: every 120 ticks, clear belt and test pos = 255 down to 0 step 2
if V.reach_step == nil then V.reach_step = 0 end
if game.tick % 120 == 1 then
  local pos = 255 - V.reach_step * 2
  if pos >= 0 then
    V.reach_pos = pos
    V.reach_step = V.reach_step + 1
    for _, r in ipairs(V.rows) do
      if r.kind == "reach" then
        local b = E[r.belt_name]
        b.get_transport_line(1).clear()
        b.get_transport_line(2).clear()
        b.get_transport_line(2).insert_at(pos / 256.0, {name = "iron-plate", count = 1})
      end
    end
  end
end

-- Stack merge standing test: every 60 ticks, seed [120/256] with count=1 iron-plate when empty
if game.tick % 60 == 1 and E["merge_stand_drop"] then
  local b = E["merge_stand_drop"]
  local l2 = b.get_transport_line(2)
  l2.clear()
  l2.insert_at(120 / 256.0, {name = "iron-plate", count = 1})
end

local now = game.tick
local out = {}
for _, r in ipairs(V.rows) do
  local st_rec = V.g4e_state[r.unit]
  local e = st_rec.e
  if e and e.valid then
    local hs = e.held_stack
    local c = hs.valid_for_read and hs.count or 0
    local p = e.held_stack_position
    if r.kind == "reach" and c > st_rec.prev_c then
      out[#out + 1] = helpers.table_to_json({kind = "reach", name = r.name, t = now, pos = V.reach_pos, taken = c})
    elseif r.kind ~= "reach" and (c ~= st_rec.prev_c or (c > 0 and r.kind == "ground")) then
      local dt = e.drop_target
      local pt = e.pickup_target
      out[#out + 1] = helpers.table_to_json({
        kind = r.kind, name = r.name, t = now, prev_c = st_rec.prev_c, c = c, st = e.status,
        hx = p.x, hy = p.y,
        dt_lanes = dt and snap_belt(dt) or {},
        pt_lanes = pt and snap_belt(pt) or {},
        in_lanes = r.in_belt and E[r.in_belt] and snap_belt(E[r.in_belt]) or nil,
      })
    end
    st_rec.prev_c = c
  end
end
if #out > 0 then
  helpers.write_file("g4_edges.jsonl", table.concat(out, "\n") .. "\n", true)
end
"""


def run(args):
    g4_common.configure_det(game_port=args.game_port, rcon_port=args.rcon_port, slot_name="scratch-edges")
    out = g4_common.G4_ART / "edges"
    out.mkdir(parents=True, exist_ok=True)
    s = det.Server()
    try:
        s.start(fresh=True)
        s.lua("game.speed = 1")
        s.lua("surface(true)")
        s.lua(det.HELPERS)
        info_str = s.lua(SCENE_LUA)
        (out / "info.json").write_text(info_str, encoding="utf-8")
        s.lua("V.g4e_init = nil V.reach_step = nil every(1, [=[" + det.one_line(REC_LUA) + "]=])")
        t0 = s.tick()
        s.lua("game.speed = %g" % args.speed)
        s.wait_tick(t0 + args.ticks)
        s.lua("game.tick_paused = true")
        time.sleep(0.5)
        shutil.copyfile(det.DATA / "script-output" / "g4_edges.jsonl", out / "g4_edges.jsonl")
    finally:
        s.stop()
    analyse(out)


def analyse(out: pathlib.Path):
    info = json.loads((out / "info.json").read_text(encoding="utf-8"))
    recs = [json.loads(l) for l in (out / "g4_edges.jsonl").read_text(encoding="utf-8").splitlines() if l.strip()]

    # 1. Reach results
    reach_by = collections.defaultdict(list)
    for r in recs:
        if r["kind"] == "reach":
            reach_by[r["name"]].append(r["pos"])
    lines = ["=== 1. Standing Pickup Reach Sweep (pos=255..0, lane 2 on east belt) ==="]
    for name in sorted(reach_by):
        ps = sorted(reach_by[name])
        lines.append(f"  {name:28s}: taken {len(ps)} positions, min={min(ps)}, max={max(ps)} (x={6.0 - max(ps)/256:.4f}, dist_pp={math.hypot(0.5 - max(ps)/256, 0.234375):.4f})")

    # 2. Max pushback & free_multi with matching-speed loaders
    by_name = collections.defaultdict(list)
    for r in recs:
        if r["kind"] != "reach":
            by_name[r["name"]].append(r)

    lines.append("\n=== 2. Max Pushback (maxp_*) & Free Multi (free12_*, free16_*) ===")
    for name in sorted(by_name):
        if not name.startswith(("maxp_", "free12_", "free16_")):
            continue
        ev = by_name[name]
        # look at drops
        drop_pos = collections.Counter()
        ivs = collections.Counter()
        cur_start = None
        for i in range(1, len(ev)):
            if ev[i]["c"] > 0 and ev[i]["prev_c"] == 0:
                cur_start = None
            if ev[i]["c"] < ev[i]["prev_c"]:
                if cur_start is None:
                    cur_start = ev[i]["t"]
                # find new on lane 2
                prev_map = {it[0]: it for it in (ev[i-1]["dt_lanes"][1] if len(ev[i-1]["dt_lanes"]) > 1 else [])}
                for it in (ev[i]["dt_lanes"][1] if len(ev[i]["dt_lanes"]) > 1 else []):
                    if it[0] not in prev_map or prev_map[it[0]][2] != it[2]:
                        drop_pos[it[1]] += 1
        lines.append(f"  {name:28s}: max_pos={max(drop_pos) if drop_pos else '-'}, min_pos={min(drop_pos) if drop_pos else '-'}, top_pos={drop_pos.most_common(6)}")

    # 3. Stack merge on standing belt
    lines.append("\n=== 3. Stack Inserter Merge on Standing Belt ===")
    ms = by_name.get("stack_merge_stand", [])
    lines.append(f"  events={len(ms)}, sample={[(x['t'], x['prev_c'], x['c'], x['st'], x['dt_lanes'][1] if len(x['dt_lanes'])>1 else []) for x in ms[:6]]}")

    # 4. Stacked belt items taken by inserters
    lines.append("\n=== 4. Stacked Belt Items Taken (take_stk_*) ===")
    for name in sorted(n for n in by_name if n.startswith("take_stk_")):
        ev = by_name[name]
        picks = [(x["t"], x["prev_c"], x["c"], x["st"]) for x in ev if x["c"] > x["prev_c"]]
        drops = [(x["t"], x["prev_c"], x["c"], x["st"]) for x in ev if x["c"] < x["prev_c"]]
        deltas = collections.Counter(c - pc for _, pc, c, _ in picks)
        lines.append(f"  {name:18s}: picks={len(picks)}, pick_deltas={dict(deltas)}, drops={len(drops)}, sample_picks={picks[:6]}")

    # 5. Ground pickup
    lines.append("\n=== 5. Ground Pickup ===")
    gf = by_name.get("ground_fast", [])
    swings, cur = [], None
    for x in gf:
        if x["c"] > 0 and x["prev_c"] == 0:
            cur = [x]; swings.append(cur)
        elif cur is not None:
            cur.append(x)
            if x["c"] == 0: cur = None
    lines.append(f"  ground_fast swings={len([s for s in swings if s[-1]['c']==0])}, sample_len={[s[-1]['t']-s[0]['t'] for s in swings[:6] if s[-1]['c']==0]}")

    # 6. Left-curve pushback onto upstream belt
    lines.append("\n=== 6. Left-Curve Pushback (Controlled 5.1% Reproduction) ===")
    lc = by_name.get("lc_pushback", [])
    lc_drops = lc_on_dt = lc_on_in = 0
    lc_in_pos = collections.Counter()
    for i in range(1, len(lc)):
        if lc[i]["c"] < lc[i]["prev_c"]:
            lc_drops += 1
            old_dt = {it[0]: it for lst in lc[i-1]["dt_lanes"] for it in lst}
            cur_dt = {it[0]: it for lst in lc[i]["dt_lanes"] for it in lst}
            new_dt = [it for uid, it in cur_dt.items() if uid not in old_dt]
            if new_dt:
                lc_on_dt += 1
            else:
                old_in = {it[0]: it for lst in (lc[i-1].get("in_lanes") or []) for it in lst}
                cur_in = {it[0]: it for lst in (lc[i].get("in_lanes") or []) for it in lst}
                new_in = [it for uid, it in cur_in.items() if uid not in old_in and uid not in old_dt and it[3] == "iron-plate"]
                if new_in:
                    lc_on_in += 1
                    for it in new_in:
                        lc_in_pos[it[1]] += 1
    lines.append(f"  lc_pushback drops={lc_drops}, seen_on_dt={lc_on_dt}, seen_on_upstream_in={lc_on_in} ({100*lc_on_in/max(1,lc_drops):.1f}%), in_pos={dict(lc_in_pos.most_common(6))}")

    text = "\n".join(lines)
    (out / "analysis.txt").write_text(text, encoding="utf-8")
    print(text[:7000])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ticks", type=int, default=16000)
    ap.add_argument("--speed", type=float, default=60)
    ap.add_argument("--game-port", type=int, default=38132)
    ap.add_argument("--rcon-port", type=int, default=38133)
    ap.add_argument("--analyse-only", action="store_true")
    args = ap.parse_args()
    if args.analyse_only:
        analyse(g4_common.G4_ART / "edges")
    else:
        run(args)


if __name__ == "__main__":
    main()
