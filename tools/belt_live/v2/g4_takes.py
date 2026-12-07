#!/usr/bin/env python3
"""Controlled Factorio 2.1 measurements for inserter TAKES across every inserter
tier, stack size (1..16), belt tier, lane density, far-only vs near-only,
mixed-item filter, and stacked belt items.

Outputs raw logs to art-src/belt-v2/G4/takes/ and writes/prints analysis.txt.
Uses isolated ports 38130/38131 and scratch-takes data dir.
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
local Q = script.active_mods["quality"] ~= nil
local SA = script.active_mods["space-age"] ~= nil

f.inserter_stack_size_bonus = 2
f.bulk_inserter_capacity_bonus = 11
if SA then f.belt_stack_size_bonus = 3 end
for _, r in ipairs({"iron-gear-wheel", "copper-cable"}) do
  if f.recipes[r] then f.recipes[r].enabled = true end
end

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

local function take_row(name, y, o)
  o = o or {}
  local kind = o.ins or "fast-inserter"
  local belt = o.belt or "fast-transport-belt"
  local item = o.item or "iron-plate"
  local long = (kind == "long-handed-inserter")
  local by = y + (o.dy or (long and -1 or 0))
  local layout = o.layout or "e"

  if layout == "e" then
    if o.feed_mode == "sparse" then
      run(0, by, 12, "e", belt, name .. "_feed")
      local n1 = o.lane1 ~= false
      local n2 = o.lane2 ~= false
      every(o.sparse or 25, string.format(
        "%s %s",
        n1 and string.format("feed(E[%q], 1, %q)", name .. "_feed", item) or "",
        n2 and string.format("feed(E[%q], 2, %q)", name .. "_feed", item) or ""
      ))
    elseif o.feed_mode == "far_only" then
      run(0, by, 12, "e", belt, name .. "_feed")
      every(1, string.format("feed(E[%q], 1, %q)", name .. "_feed", item))
    elseif o.feed_mode == "mixed" then
      run(0, by, 12, "e", belt, name .. "_feed")
      every(5, string.format(
        "if rnd('%s_m', 2) == 0 then feed(E[%q], 2, 'iron-plate') else feed(E[%q], 2, 'copper-plate') end",
        name, name .. "_feed", name .. "_feed"
      ))
    elseif o.feed_mode == "stacked" and SA then
      -- Stack inserter at x=1 feeding stacked items onto the belt!
      run(0, by, 12, "e", belt, name .. "_feed")
      chest(1, by - 2, item)
      local feeder = put("stack-inserter", 1, by - 1, "s", {name = name .. "_sfeed"})
      feeder.inserter_stack_size_override = 4
    else
      source(0, by, "e", item)
      run(1, by, 11, "e", belt, name .. "_feed")
    end
    if not o.standing then sink(12, by, "e") end
  elseif layout == "w" then
    source(12, y, "w", item) run(11, y, 11, "w", belt) sink(0, y, "w")
  elseif layout == "curve" then
    source(0, y, "e", item) run(1, y, 4, "e", belt) run(5, y, 5, "n", belt) run(5, y - 5, 6, "e", belt) sink(11, y - 5, "e")
  elseif layout == "towards" then
    source(5, y - 7, "s", item) run(5, y - 6, 6, "s", belt) run(5, y, 6, "e", belt) sink(11, y, "e")
  elseif layout == "away" then
    source(0, y, "e", item) run(1, y, 4, "e", belt) run(5, y, 6, "n", belt) run(5, y - 6, 6, "e", belt) sink(11, y - 6, "e")
  end

  local dest_y = y + (long and 3 or 2)
  if o.dest == "machine" then
    local m = S.create_entity({name = "assembling-machine-2", position = {5.5, dest_y + 1.0}, force = f, create_build_effect_smoke = false})
    m.set_recipe(o.recipe or "iron-gear-wheel")
    put("fast-inserter", 5, dest_y + 3, "n")
    run(0, dest_y + 4, 12, "e") sink(12, dest_y + 4, "e")
  else
    chest(5, dest_y, nil)
  end

  local h = put(kind, 5, y + 1, "n", {name = name})
  if kind == "burner-inserter" then
    h.get_fuel_inventory().insert({name = "coal", count = 20})
  end
  if o.override then
    h.inserter_stack_size_override = o.override
  end
  E[name] = h
  local pt = h.pickup_target
  local ok_tpc, tpc = pcall(function() return h.inserter_target_pickup_count end)
  V.rows[#V.rows + 1] = {
    name = name, unit = h.unit_number, kind = kind,
    belt = pt and pt.name or belt,
    belt_step = pt and pt.valid and pt.prototype.belt_speed and math.floor(pt.prototype.belt_speed * 256 + 0.5) or 0,
    pt_dir = pt and pt.valid and pt.direction or -1,
    pt_unit = pt and pt.unit_number or 0,
    override = o.override or 0,
    tpc = ok_tpc and tpc or -1,
    x = h.position.x, y = h.position.y,
    ppx = h.pickup_position.x, ppy = h.pickup_position.y,
    dpx = h.drop_position.x, dpy = h.drop_position.y,
    group = o.group or "misc",
    layout = layout,
  }
  return h
end

local y = 0
local function nxt(pre) y = y + (pre or 0) local v = y y = y + 12 return v end

-- 1. All 6 inserter tiers (ov=1) on packed moving fast belt
take_row("t1_burner", nxt(), {ins = "burner-inserter", belt = "transport-belt", override = 1, group = "tier_s1"})
take_row("t1_basic", nxt(), {ins = "inserter", belt = "transport-belt", override = 1, group = "tier_s1"})
take_row("t1_long", nxt(2), {ins = "long-handed-inserter", belt = "transport-belt", override = 1, group = "tier_s1"})
take_row("t1_fast", nxt(), {ins = "fast-inserter", belt = "fast-transport-belt", override = 1, group = "tier_s1"})
take_row("t1_bulk", nxt(), {ins = "bulk-inserter", belt = "fast-transport-belt", override = 1, group = "tier_s1"})
if SA then take_row("t1_stack", nxt(), {ins = "stack-inserter", belt = "fast-transport-belt", override = 1, group = "tier_s1"}) end

-- 2. All 4 belt tiers (ov=1 and ov=4/8/12)
take_row("b_yellow_fast", nxt(), {ins = "fast-inserter", belt = "transport-belt", override = 1, group = "belt_tier"})
take_row("b_blue_fast", nxt(), {ins = "fast-inserter", belt = "express-transport-belt", override = 1, group = "belt_tier"})
if SA then take_row("b_turbo_fast", nxt(), {ins = "fast-inserter", belt = "turbo-transport-belt", override = 1, group = "belt_tier"}) end

-- 3. Stack sizes 2, 3, 4, 8, 12, 16 on packed & sparse & moving lanes
take_row("s_fast_ov3_pack", nxt(), {ins = "fast-inserter", belt = "fast-transport-belt", override = 3, group = "stack_packed"})
take_row("s_bulk_ov4_pack", nxt(), {ins = "bulk-inserter", belt = "fast-transport-belt", override = 4, group = "stack_packed"})
take_row("s_bulk_ov8_pack", nxt(), {ins = "bulk-inserter", belt = "fast-transport-belt", override = 8, group = "stack_packed"})
take_row("s_bulk_ov12_pack", nxt(), {ins = "bulk-inserter", belt = "fast-transport-belt", override = 12, group = "stack_packed"})
if SA then
  take_row("s_stack_ov4_pack", nxt(), {ins = "stack-inserter", belt = "fast-transport-belt", override = 4, group = "stack_packed"})
  take_row("s_stack_ov8_pack", nxt(), {ins = "stack-inserter", belt = "fast-transport-belt", override = 8, group = "stack_packed"})
  take_row("s_stack_ov16_pack", nxt(), {ins = "stack-inserter", belt = "turbo-transport-belt", override = 16, group = "stack_packed"})
end

-- 4. Standing & sparse lanes (ov=1 and multi-stack)
take_row("stand_fast_ov1", nxt(), {ins = "fast-inserter", belt = "fast-transport-belt", standing = true, override = 1, group = "standing"})
take_row("stand_bulk_ov8", nxt(), {ins = "bulk-inserter", belt = "fast-transport-belt", standing = true, override = 8, group = "standing"})
take_row("sparse_fast_ov1", nxt(), {ins = "fast-inserter", belt = "fast-transport-belt", feed_mode = "sparse", sparse = 23, override = 1, group = "sparse"})
take_row("sparse_bulk_ov4", nxt(), {ins = "bulk-inserter", belt = "fast-transport-belt", feed_mode = "sparse", sparse = 17, override = 4, group = "sparse"})
take_row("sparse_bulk_ov8", nxt(), {ins = "bulk-inserter", belt = "fast-transport-belt", feed_mode = "sparse", sparse = 17, override = 8, group = "sparse"})
if SA then
  take_row("sparse_stack_ov8", nxt(), {ins = "stack-inserter", belt = "fast-transport-belt", feed_mode = "sparse", sparse = 17, override = 8, group = "sparse"})
end

-- 5. Far-only lane (lane 1) vs Mixed machine-filtered vs Orientations
take_row("far_only_fast", nxt(), {ins = "fast-inserter", belt = "transport-belt", feed_mode = "far_only", override = 1, group = "far_only"})
take_row("mixed_mach", nxt(), {ins = "fast-inserter", belt = "transport-belt", feed_mode = "mixed", dest = "machine", recipe = "iron-gear-wheel", override = 1, group = "mixed"})
take_row("west_fast", nxt(), {ins = "fast-inserter", belt = "fast-transport-belt", layout = "w", override = 1, group = "orient"})
take_row("curve_fast", nxt(7), {ins = "fast-inserter", belt = "fast-transport-belt", layout = "curve", override = 1, group = "orient"})
take_row("towards_long", nxt(9), {ins = "long-handed-inserter", belt = "fast-transport-belt", layout = "towards", override = 1, group = "orient"})
take_row("away_long", nxt(8), {ins = "long-handed-inserter", belt = "fast-transport-belt", layout = "away", override = 1, group = "orient"})

-- 6. Stacked belt items (stack.count = 4 on belt)
if SA then
  take_row("bs_fast_ov1", nxt(), {ins = "fast-inserter", belt = "transport-belt", feed_mode = "stacked", override = 1, group = "belt_stack"})
  take_row("bs_fast_ov3", nxt(), {ins = "fast-inserter", belt = "transport-belt", feed_mode = "stacked", override = 3, group = "belt_stack"})
  take_row("bs_bulk_ov8", nxt(), {ins = "bulk-inserter", belt = "transport-belt", feed_mode = "stacked", override = 8, group = "belt_stack"})
  take_row("bs_stack_ov12", nxt(), {ins = "stack-inserter", belt = "transport-belt", feed_mode = "stacked", override = 12, group = "belt_stack"})
end

local eei = put("electric-energy-interface", -9, 2, "e")
eei.power_production = 1e9
eei.electric_buffer_size = 1e9
for yy = -10, y + 12, 12 do put("substation", -4, yy, "e") end

return helpers.table_to_json({rows = V.rows, t0 = game.tick, mods = {quality = Q, space_age = SA}})
"""

REC_LUA = r"""
local function snap_pt(pt)
  if not (pt and pt.valid and pt.get_max_transport_line_index) then return {} end
  local out = {}
  for li = 1, pt.get_max_transport_line_index() do
    local line = pt.get_transport_line(li)
    local items = {}
    for _, it in ipairs(line.get_detailed_contents()) do
      local mp = line.get_line_item_position(it.position)
      items[#items + 1] = {
        it.unique_id, math.floor(it.position * 256 + 0.5),
        it.stack.count, it.stack.name, mp.x, mp.y,
      }
    end
    table.sort(items, function(a, b) return a[2] < b[2] end)
    out[li] = items
  end
  return out
end

if not V.g4t_init then
  V.g4t_hist = {}
  for _, r in ipairs(V.rows) do
    local e = E[r.name]
    if e and e.valid then
      V.g4t_hist[r.unit] = {e = e, u = r.unit, prev_c = 0, belt_hist = {}, hand_hist = {}}
    end
  end
  V.g4t_init = true
  helpers.write_file("g4_takes.jsonl", "", false)
end

local now = game.tick
local out = {}
for _, r in ipairs(V.rows) do
  local h = V.g4t_hist[r.unit]
  if h and h.e.valid then
    local e = h.e
    local hs = e.held_stack
    local c = hs.valid_for_read and hs.count or 0
    local hp = e.held_stack_position
    local st = e.status
    local ok_tpc, tpc = pcall(function() return e.inserter_target_pickup_count end)
    local lanes = snap_pt(e.pickup_target)
    h.belt_hist[#h.belt_hist + 1] = {t = now, lanes = lanes}
    if #h.belt_hist > 4 then table.remove(h.belt_hist, 1) end
    h.hand_hist[#h.hand_hist + 1] = {t = now, c = c, hx = hp.x, hy = hp.y, st = st, tpc = ok_tpc and tpc or -1}
    if #h.hand_hist > 6 then table.remove(h.hand_hist, 1) end

    if c > h.prev_c or (c < h.prev_c and h.in_pickup) or (c > 0 and c < (ok_tpc and tpc or 1) and st == 37) then
      if c > h.prev_c then
        h.in_pickup = true
        out[#out + 1] = helpers.table_to_json({
          ev = "pick", t = now, u = h.u, prev_c = h.prev_c, c = c,
          hx = hp.x, hy = hp.y, st = st, tpc = ok_tpc and tpc or -1,
          belt_hist = h.belt_hist,
          prev_hand = h.hand_hist[#h.hand_hist - 1],
        })
      elseif c < h.prev_c then
        h.in_pickup = false
        out[#out + 1] = helpers.table_to_json({
          ev = "drop", t = now, u = h.u, prev_c = h.prev_c, c = c,
          hx = hp.x, hy = hp.y, st = st,
        })
      end
    elseif h.in_pickup and c == h.prev_c and c > 0 and st == 37 then
      -- waiting_for_more_items during multi-item pickup
      out[#out + 1] = helpers.table_to_json({
        ev = "wait_more", t = now, u = h.u, c = c,
        hx = hp.x, hy = hp.y, st = st, tpc = ok_tpc and tpc or -1,
      })
    elseif h.in_pickup and c == h.prev_c and c > 0 and st == 1 then
      -- started swinging!
      h.in_pickup = false
      out[#out + 1] = helpers.table_to_json({
        ev = "swing_start", t = now, u = h.u, c = c,
        hx = hp.x, hy = hp.y, st = st, tpc = ok_tpc and tpc or -1,
      })
    end
    h.prev_c = c
  end
end
if #out > 0 then
  helpers.write_file("g4_takes.jsonl", table.concat(out, "\n") .. "\n", true)
end
"""


def run(args):
    g4_common.configure_det(slot_name="scratch-takes")
    out = g4_common.G4_ART / "takes"
    out.mkdir(parents=True, exist_ok=True)
    s = det.Server()
    try:
        s.start(fresh=True)
        s.lua("game.speed = 1")
        s.lua("surface(true)")
        s.lua(det.HELPERS)
        info_str = s.lua(SCENE_LUA)
        (out / "info.json").write_text(info_str, encoding="utf-8")
        s.lua("V.g4t_init = nil every(1, [=[" + det.one_line(REC_LUA) + "]=])")
        t0 = s.tick()
        s.lua("game.speed = %g" % args.speed)
        s.wait_tick(t0 + args.warm + args.ticks)
        s.lua("game.tick_paused = true")
        time.sleep(0.5)
        shutil.copyfile(det.DATA / "script-output" / "g4_takes.jsonl", out / "g4_takes.jsonl")
        (out / "range.json").write_text(json.dumps({"from": t0 + args.warm, "to": t0 + args.warm + args.ticks}))
    finally:
        s.stop()
    analyse(out)


def analyse(out: pathlib.Path):
    info = json.loads((out / "info.json").read_text(encoding="utf-8"))
    rng = json.loads((out / "range.json").read_text(encoding="utf-8"))
    rows = {r["unit"]: r for r in info["rows"]}
    by_u = collections.defaultdict(list)
    with open(out / "g4_takes.jsonl", encoding="utf-8") as f:
        for line in f:
            if not line.strip():
                continue
            d = json.loads(line)
            if rng["from"] <= d["t"] <= rng["to"]:
                by_u[d["u"]].append(d)

    lines = []
    tot = collections.Counter()
    for u in sorted(rows, key=lambda k: (rows[k]["group"], rows[k]["name"])):
        r = rows[u]
        evs = by_u.get(u, [])
        picks = [e for e in evs if e["ev"] == "pick"]
        c = collections.Counter()
        first_lane = None
        multi_pick_deltas = collections.Counter()
        wait_more_cnt = sum(1 for e in evs if e["ev"] == "wait_more")
        prev_pick_t = None
        prev_was_incomplete = False

        for ev in picks:
            bh = {b["t"]: b["lanes"] for b in ev["belt_hist"]}
            t = ev["t"]
            if t - 1 not in bh or t not in bh:
                continue
            before, now = bh[t - 1], bh[t]
            # Flatten items by uid
            b_items = {it[0]: (li, it[1], it[2], it[3], it[4], it[5])
                       for li, lst in enumerate(before, 1) for it in lst}
            n_items = {it[0]: (li, it[1], it[2], it[3], it[4], it[5])
                       for li, lst in enumerate(now, 1) for it in lst}

            # Items gone OR reduced in stack count!
            step = r["belt_step"]
            gone = []
            for uid, v in b_items.items():
                if uid not in n_items:
                    if v[1] > step + 1:
                        gone.append((uid, v[2], v))
                elif n_items[uid][2] < v[2]:
                    gone.append((uid, v[2] - n_items[uid][2], v))

            if not gone:
                c["not_on_belt_t-1"] += 1
                tot["not_on_belt_t-1"] += 1
                continue

            hx, hy = ev["hx"], ev["hy"]
            taken_uid, taken_amt, tv = min(gone, key=lambda g: math.hypot(g[2][4] - hx, g[2][5] - hy))
            tl, tp = tv[0], tv[1]
            if first_lane is None:
                first_lane = tl
            c["picks"] += 1
            c[f"lane{tl}"] += 1
            c[f"amt_{ev['c'] - ev['prev_c']}"] += 1
            tot["picks"] += 1

            # Hindmost item on that lane (and on near lane) at t-1
            lane_list = sorted([(v[1], uid) for uid, v in b_items.items() if v[0] == tl], reverse=True)
            hindmost = lane_list[0][1] if lane_list else None
            c["hindmost"] += (hindmost == taken_uid)
            tot["hindmost"] += (hindmost == taken_uid)

            # For mixed machine test: hindmost matching item (iron-plate)
            if r["group"] == "mixed":
                match_list = sorted([(v[1], uid) for uid, v in b_items.items() if v[0] == tl and v[3] == "iron-plate"], reverse=True)
                c["hindmost_matching"] += (bool(match_list) and match_list[0][1] == taken_uid)

            # Nearest pickup_position on all lanes vs its lane
            near_pick_all = min(b_items.items(), key=lambda kv: math.hypot(kv[1][4] - r["ppx"], kv[1][5] - r["ppy"]))[0]
            c["near_pick_all"] += (near_pick_all == taken_uid)
            same_lane = [(uid, v) for uid, v in b_items.items() if v[0] == tl]
            near_pick_lane = min(same_lane, key=lambda kv: math.hypot(kv[1][4] - r["ppx"], kv[1][5] - r["ppy"]))[0]
            c["near_pick_lane"] += (near_pick_lane == taken_uid)
            # Frontmost
            frontmost = lane_list[-1][1] if lane_list else None
            c["frontmost"] += (frontmost == taken_uid)

            # Multi-item pickup timing between consecutive picks in same swing
            if ev["prev_c"] > 0 and prev_pick_t is not None:
                multi_pick_deltas[t - prev_pick_t] += 1
            prev_pick_t = t

        msg = (
            f"{r['name']:20s} [{r['group']:12s}] {r['kind']:21s} belt={r['belt']:22s} ov={r['override']:2d} tpc={r['tpc']:2d}: "
            f"picks={c['picks']:4d} not_t-1={c['not_on_belt_t-1']:2d} "
            f"lanes={{1:{c['lane1']},2:{c['lane2']}}} "
            f"hind={c['hindmost']}/{c['picks']} "
            f"near_p={c['near_pick_all']}/{c['picks']} near_pl={c['near_pick_lane']}/{c['picks']} "
            f"front={c['frontmost']}/{c['picks']}"
        )
        if r["group"] == "mixed":
            msg += f" hind_match={c['hindmost_matching']}/{c['picks']}"
        amts = {k[4:]: v for k, v in sorted(c.items()) if k.startswith("amt_")}
        msg += f" amts={amts}"
        if multi_pick_deltas:
            msg += f" multi_dt={dict(multi_pick_deltas.most_common(5))}"
        if wait_more_cnt:
            msg += f" wait37_ticks={wait_more_cnt}"
        lines.append(msg)

    head = [f"TOTAL picks={tot['picks']}, hindmost={tot['hindmost']} ({100*tot['hindmost']/max(1,tot['picks']):.2f}%), not_on_belt_t-1={tot['not_on_belt_t-1']}"]
    text = "\n".join(head + lines)
    (out / "analysis.txt").write_text(text, encoding="utf-8")
    print(text[:7000])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ticks", type=int, default=4800)
    ap.add_argument("--warm", type=int, default=600)
    ap.add_argument("--speed", type=float, default=30)
    ap.add_argument("--analyse-only", action="store_true")
    args = ap.parse_args()
    if args.analyse_only:
        analyse(g4_common.G4_ART / "takes")
    else:
        run(args)


if __name__ == "__main__":
    main()
