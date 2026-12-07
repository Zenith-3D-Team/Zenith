#!/usr/bin/env python3
"""Controlled Factorio 2.1 measurements for inserter PUTS across every inserter
tier, stack size (1..16), belt tier, facing, pickup source, belt shape, and
blocked/sparse/dense/stacked drop lanes.

Outputs raw per-tick logs to art-src/belt-v2/G4/puts/ and prints/writes
analysis.txt. Uses isolated ports 38130/38131 and scratch-puts data dir.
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
import hand  # noqa: E402

SCENE_LUA = r"""
local f = game.forces.player
local Q = script.active_mods["quality"] ~= nil
local SA = script.active_mods["space-age"] ~= nil

-- Enable full capacity bonuses so stack sizes 1..16 can be tested via override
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

local function ins(name, kind, x, y, opts)
  opts = opts or {}
  local e = S.create_entity({
    name = kind,
    position = {x + 0.5, y + 0.5},
    direction = opts.dir or defines.direction.north,
    force = f,
    quality = opts.quality,
    create_build_effect_smoke = false,
  })
  if kind == "burner-inserter" then
    e.get_fuel_inventory().insert({name = "coal", count = 20})
  end
  if opts.override then
    e.inserter_stack_size_override = opts.override
  end
  E[name] = e
  local pr = e.prototype
  local rs = pr.get_inserter_rotation_speed(e.quality)
  local es = pr.get_inserter_extension_speed(e.quality)
  local ok_tpc, tpc = pcall(function() return e.inserter_target_pickup_count end)
  local dt = e.drop_target
  local pt = e.pickup_target
  V.rows[#V.rows + 1] = {
    name = name, unit = e.unit_number, kind = kind,
    quality = e.quality and e.quality.name or "normal",
    dir = e.direction, override = opts.override or 0,
    tpc = ok_tpc and tpc or -1,
    x = e.position.x, y = e.position.y,
    ppx = e.pickup_position.x, ppy = e.pickup_position.y,
    dpx = e.drop_position.x, dpy = e.drop_position.y,
    rs = rs, es = es,
    belt = dt and dt.name or "-",
    belt_step = dt and dt.valid and dt.prototype.belt_speed and math.floor(dt.prototype.belt_speed * 256 + 0.5) or 0,
    pt_type = pt and pt.type or "-",
    dt_type = dt and dt.type or "-",
    group = opts.group or "misc",
    source_kind = opts.source or "chest",
  }
  return e
end

local function put_row(name, y, kind, layout, o)
  o = o or {}
  local long = (kind == "long-handed-inserter")
  local by = y + (long and 3 or 2)
  if o.source == "ground" then
    every(o.every or 60, "S.spill_item_stack({position = {5.5, " .. (y + 0.5) .. "}, stack = {name = 'iron-plate', count = 1}})")
  elseif o.source == "belt" then
    source(0, y, "e", "iron-plate", o.src_loader or "loader-1x1")
    run(1, y, 11, "e", o.src_belt or "transport-belt")
    sink(12, y, "e")
  elseif o.source == "machine" then
    local m = S.create_entity({name = "assembling-machine-2", position = {5.5, y - 0.5}, force = f, create_build_effect_smoke = false})
    m.set_recipe("iron-gear-wheel")
    chest(5, y - 4, "iron-plate")
    ins(name .. "_in", "fast-inserter", 5, y - 3, {dir = defines.direction.north, group = "helper"})
  else
    chest(5, long and y - 1 or y, o.item or "iron-plate")
  end

  local belt = o.belt or "transport-belt"

  if layout == "e" then
    if o.blocked == "pulse" then
      source(0, by, "e", "copper-plate")
      run(1, by, o.len or 11, "e", belt, name .. "_run")
      E[name .. "_drain"] = E[name .. "_run_end"]
      every(o.pulse_every or 53, "take_front(E['" .. name .. "_drain'], 1) take_front(E['" .. name .. "_drain'], 2)")
    else
      run(0, by, 12, "e", belt, name .. "_run")
      if not o.blocked then sink(12, by, "e") end
    end
  elseif layout == "w" then
    run(12, by, 13, "w", belt, name .. "_run")
    if not o.blocked then sink(-1, by, "w") end
  elseif layout == "s" then
    run(5, by, 6, "s", belt) sink(5, by + 6, "s")
  elseif layout == "n" then
    run(5, by + 5, 6, "n", belt) sink(5, by - 1, "n")
  elseif layout == "curve" then
    run(0, by, 5, "e", belt) run(5, by, 6, "s", belt) sink(5, by + 6, "s")
  elseif layout == "ug_in" then
    run(0, by, 5, "e", belt)
    put("underground-belt", 5, by, "e", {type = "input"})
    put("underground-belt", 8, by, "e", {type = "output"})
    run(9, by, 3, "e", belt) sink(12, by, "e")
  elseif layout == "ug_out" then
    run(0, by, 2, "e", belt)
    put("underground-belt", 2, by, "e", {type = "input"})
    put("underground-belt", 5, by, "e", {type = "output"})
    run(6, by, 6, "e", belt) sink(12, by, "e")
  elseif layout == "split" then
    run(0, by, 5, "e", belt) run(0, by + 1, 5, "e", belt)
    put("splitter", 5.5, by + 1, "e", {centre = true})
    run(6, by, 6, "e", belt) run(6, by + 1, 6, "e", belt)
    sink(12, by, "e") sink(12, by + 1, "e")
  end

  if o.blocked == "partial_stack" then
    local first = S.find_entities_filtered({position = {0.5, by + 0.5}, type = "transport-belt"})[1]
    E[name .. "_b"] = first
    local feed_item = o.feed_item or "iron-plate"
    every(o.feed_every or 20, "feed(E['" .. name .. "_b'], 1, '" .. feed_item .. "', " .. (o.feed_cnt or 1) .. ") feed(E['" .. name .. "_b'], 2, '" .. feed_item .. "', " .. (o.feed_cnt or 1) .. ")")
  elseif o.busy then
    local first = S.find_entities_filtered({position = {layout == "w" and 12.5 or 0.5, by + 0.5}, type = "transport-belt"})[1]
    E[name .. "_b"] = first
    if o.busy == "sparse" then
      every(1, "if rnd('" .. name .. "', 24) == 0 then feed(E['" .. name .. "_b'], 1, 'copper-plate') end if rnd('" .. name .. "x', 24) == 0 then feed(E['" .. name .. "_b'], 2, 'copper-plate') end")
    elseif o.busy == "dense" then
      every(1, "if rnd('" .. name .. "', 9) ~= 0 then feed(E['" .. name .. "_b'], 1, 'copper-plate') end if rnd('" .. name .. "x', 9) ~= 0 then feed(E['" .. name .. "_b'], 2, 'copper-plate') end")
    elseif o.busy == "full_far" then
      every(1, "feed(E['" .. name .. "_b'], 1, 'copper-plate')")
    end
  end
  return ins(name, kind, 5, y + 1, o)
end

local y = 0
local function nxt() y = y + 14 return y end

-- 1. All 6 inserter tiers (stack 1) onto free yellow belt
put_row("t_burner_s1", nxt(), "burner-inserter", "e", {override = 1, group = "tier_s1"})
put_row("t_basic_s1", nxt(), "inserter", "e", {override = 1, group = "tier_s1"})
put_row("t_long_s1", nxt(), "long-handed-inserter", "e", {override = 1, group = "tier_s1"})
put_row("t_fast_s1", nxt(), "fast-inserter", "e", {override = 1, group = "tier_s1"})
put_row("t_bulk_s1", nxt(), "bulk-inserter", "e", {override = 1, group = "tier_s1"})
if SA then put_row("t_stack_s1", nxt(), "stack-inserter", "e", {override = 1, group = "tier_s1"}) end

-- 2. Stack sizes 1, 2, 3, 4, 8, 12, 16 across inserter tiers and belt tiers
put_row("basic_s3", nxt(), "inserter", "e", {override = 3, group = "stack"})
put_row("long_s3", nxt(), "long-handed-inserter", "e", {override = 3, group = "stack"})
put_row("fast_s2", nxt(), "fast-inserter", "e", {override = 2, group = "stack"})
put_row("fast_s3", nxt(), "fast-inserter", "e", {override = 3, group = "stack"})
for _, sz in ipairs({2, 3, 4, 8, 12}) do
  put_row("bulk_s" .. sz, nxt(), "bulk-inserter", "e", {override = sz, group = "stack"})
  put_row("bulk_red_s" .. sz, nxt(), "bulk-inserter", "e", {override = sz, belt = "fast-transport-belt", group = "stack_belt"})
end
if SA then
  for _, sz in ipairs({2, 3, 4, 8, 12, 16}) do
    put_row("stack_s" .. sz, nxt(), "stack-inserter", "e", {override = sz, group = "stack"})
  end
  put_row("stack_turbo_s16", nxt(), "stack-inserter", "e", {override = 16, belt = "turbo-transport-belt", group = "stack_belt"})
  put_row("stack_blue_s12", nxt(), "stack-inserter", "e", {override = 12, belt = "express-transport-belt", group = "stack_belt"})
end

-- 3. Qualities
if Q then
  put_row("fast_rare_s1", nxt(), "fast-inserter", "e", {override = 1, quality = "rare", group = "quality"})
  put_row("fast_leg_s1", nxt(), "fast-inserter", "e", {override = 1, quality = "legendary", group = "quality"})
  put_row("bulk_leg_s12", nxt(), "bulk-inserter", "e", {override = 12, quality = "legendary", group = "quality"})
end

-- 4. All belt tiers (stack 1)
put_row("fast_red_s1", nxt(), "fast-inserter", "e", {override = 1, belt = "fast-transport-belt", group = "belt_tier"})
put_row("fast_blue_s1", nxt(), "fast-inserter", "e", {override = 1, belt = "express-transport-belt", group = "belt_tier"})
if SA then put_row("fast_turbo_s1", nxt(), "fast-inserter", "e", {override = 1, belt = "turbo-transport-belt", group = "belt_tier"}) end

-- 5. All facings (basic and fast) + belt pickup + ground pickup + shapes (focusing on 3.6% 1-tick-off cases)
put_row("basic_w_s1", nxt(), "inserter", "w", {override = 1, group = "facing"})
put_row("fast_w_s1", nxt(), "fast-inserter", "w", {override = 1, group = "facing"})
put_row("fast_s_s1", nxt(), "fast-inserter", "s", {override = 1, group = "shape"})
put_row("fast_curve", nxt(), "fast-inserter", "curve", {override = 1, group = "shape"})
put_row("fast_ugin", nxt(), "fast-inserter", "ug_in", {override = 1, group = "shape"})
put_row("fast_ugout", nxt(), "fast-inserter", "ug_out", {override = 1, group = "shape"})
put_row("fast_split", nxt(), "fast-inserter", "split", {override = 1, group = "shape"})
put_row("fast_from_belt", nxt(), "fast-inserter", "e", {override = 1, source = "belt", group = "source"})
put_row("fast_from_belt_s3", nxt(), "fast-inserter", "e", {override = 3, source = "belt", group = "source"})
put_row("fast_from_ground", nxt(), "fast-inserter", "e", {override = 1, source = "ground", group = "source"})
put_row("fast_from_machine", nxt(), "fast-inserter", "e", {override = 1, source = "machine", group = "source"})
put_row("bulk_from_machine", nxt(), "bulk-inserter", "e", {override = 4, source = "machine", group = "source"})

do
  local y1 = nxt()
  chest(6, y1 + 1, "iron-plate") run(4, y1 - 2, 8, "s") sink(4, y1 + 6, "s")
  ins("basic_dir_e", "inserter", 5, y1 + 1, {dir = defines.direction.east, override = 1, group = "facing"})
  local y2 = nxt()
  chest(4, y2 + 1, "iron-plate") run(6, y2 - 2, 8, "s") sink(6, y2 + 6, "s")
  ins("basic_dir_w", "inserter", 5, y2 + 1, {dir = defines.direction.west, override = 1, group = "facing"})
  local y3 = nxt()
  chest(5, y3 + 2, "iron-plate") run(0, y3, 12, "e") sink(12, y3, "e")
  ins("basic_dir_s", "inserter", 5, y3 + 1, {dir = defines.direction.south, override = 1, group = "facing"})
  local y4 = nxt()
  chest(4, y4 + 1, "iron-plate") run(6, y4 - 2, 8, "s") sink(6, y4 + 6, "s")
  ins("fast_dir_w", "fast-inserter", 5, y4 + 1, {dir = defines.direction.west, override = 1, group = "facing"})
end

-- 6. Blocked / full / dense / stacked drop lanes
put_row("blk_pulse_fast_s1", nxt(), "fast-inserter", "e", {override = 1, blocked = "pulse", pulse_every = 53, len = 11, group = "blocked"})
put_row("blk_short_fast_s1", nxt(), "fast-inserter", "e", {override = 1, blocked = "pulse", pulse_every = 41, len = 5, group = "blocked"})
put_row("blk_pulse_bulk_s4", nxt(), "bulk-inserter", "e", {override = 4, blocked = "pulse", pulse_every = 37, len = 11, group = "blocked"})
put_row("blk_pulse_red_s4", nxt(), "bulk-inserter", "e", {override = 4, belt = "fast-transport-belt", blocked = "pulse", pulse_every = 29, len = 11, group = "blocked"})
put_row("blk_full_fast", nxt(), "fast-inserter", "e", {override = 1, busy = "full_far", group = "blocked"})
put_row("dense_fast_s1", nxt(), "fast-inserter", "e", {override = 1, busy = "dense", group = "busy"})
put_row("dense_bulk_s8", nxt(), "bulk-inserter", "e", {override = 8, busy = "dense", group = "busy"})
put_row("sparse_bulk_s8", nxt(), "bulk-inserter", "e", {override = 8, busy = "sparse", group = "busy"})
if SA then
  put_row("blk_pulse_stack_s8", nxt(), "stack-inserter", "e", {override = 8, blocked = "pulse", pulse_every = 31, len = 11, group = "blocked"})
  put_row("dense_stack_s8", nxt(), "stack-inserter", "e", {override = 8, busy = "dense", group = "busy"})
  put_row("merge_stack_s4", nxt(), "stack-inserter", "e", {override = 4, blocked = "partial_stack", feed_every = 17, feed_cnt = 1, feed_item = "iron-plate", group = "stack_merge"})
end

local eei = put("electric-energy-interface", -6, 10, "n")
eei.power_production = 1e9
eei.electric_buffer_size = 1e9
for yy = 10, y + 14, 14 do put("substation", -2, yy, "n") end

return helpers.table_to_json({rows = V.rows, t0 = game.tick, mods = {quality = Q, space_age = SA}})
"""

REC_LUA = r"""
local BELT = {["transport-belt"] = true, ["underground-belt"] = true, ["splitter"] = true}
local function snap_belt(e)
  if not (e and e.valid and BELT[e.type]) then return {} end
  local out = {}
  for i = 1, e.get_max_transport_line_index() do
    local items = {}
    for _, it in ipairs(e.get_transport_line(i).get_detailed_contents()) do
      items[#items + 1] = {it.unique_id, math.floor(it.position * 256 + 0.5), it.stack.count, it.stack.name}
    end
    table.sort(items, function(a, b) return a[2] < b[2] end)
    out[i] = items
  end
  return out
end

if not V.g4p_init then
  V.g4p_list = {}
  for _, r in ipairs(V.rows) do
    if r.group ~= "helper" then
      local e = E[r.name]
      if e and e.valid then
        V.g4p_list[#V.g4p_list + 1] = {e = e, u = e.unit_number, prev_c = 0}
      end
    end
  end
  V.g4p_init = true
  helpers.write_file("g4_puts.jsonl", "", false)
end

local now = game.tick
local out = {}
for _, h in ipairs(V.g4p_list) do
  local e = h.e
  if e.valid then
    local hs = e.held_stack
    local c = hs.valid_for_read and hs.count or 0
    local p = e.held_stack_position
    local dt = e.drop_target
    local st = e.status
    local ok_tpc, tpc = pcall(function() return e.inserter_target_pickup_count end)
    -- Record every tick when hand is non-empty, or changed, or on blocked/busy rows right before/after drop
    if c > 0 or h.prev_c > 0 then
      local lanes = snap_belt(dt)
      out[#out + 1] = helpers.table_to_json({
        t = now, u = h.u, c = c, prev_c = h.prev_c,
        name = hs.valid_for_read and hs.name or "",
        hx = p.x, hy = p.y, st = st, tpc = ok_tpc and tpc or -1,
        lanes = lanes,
      })
    end
    h.prev_c = c
  end
end
if #out > 0 then
  helpers.write_file("g4_puts.jsonl", table.concat(out, "\n") .. "\n", true)
end
"""


def run(args):
    g4_common.configure_det(slot_name="scratch-puts")
    out = g4_common.G4_ART / "puts"
    out.mkdir(parents=True, exist_ok=True)
    s = det.Server()
    try:
        s.start(fresh=True)
        s.lua("game.speed = 1")
        s.lua("surface(true)")
        s.lua(det.HELPERS)
        info_str = s.lua(SCENE_LUA)
        (out / "info.json").write_text(info_str, encoding="utf-8")
        s.lua("V.g4p_init = nil every(1, [=[" + det.one_line(REC_LUA) + "]=])")
        t0 = s.tick()
        s.lua("game.speed = %g" % args.speed)
        s.wait_tick(t0 + args.ticks)
        s.lua("game.tick_paused = true")
        time.sleep(0.5)
        shutil.copyfile(det.DATA / "script-output" / "g4_puts.jsonl", out / "g4_puts.jsonl")
    finally:
        s.stop()
    analyse(out)


def leg_hand_py(row, hx, hy):
    """Replicate hand.py leg_left."""
    def part(way, speed):
        if way <= 1e-9 or speed <= 0:
            return 0
        return max(1, math.ceil(way / speed - 1 - 1e-6))
    dx, dy = hx - row["x"], hy - row["y"]
    a, r = math.atan2(dy, dx) / (2 * math.pi), math.hypot(dx, dy)
    da = math.atan2(row["dpy"] - row["y"], row["dpx"] - row["x"]) / (2 * math.pi)
    dr = math.hypot(row["dpx"] - row["x"], row["dpy"] - row["y"])
    t = da - a
    t -= math.floor(t + 0.5)
    return max(part(abs(t), row["rs"]), part(abs(dr - r), row["es"]))


def leg_bridge_lua_py(row, hx, hy, off_belt):
    """Replicate belt_sim_hand.lua M.left."""
    TAU = 2 * math.pi
    LIFT = 0.58
    def part(way, speed):
        if way <= 1e-9 or speed <= 0:
            return 0
        return max(1, math.ceil(way / speed - 1 - 1e-6))
    def wrap(t):
        return t - math.floor(t + 0.5)
    dxp, dyp = row["dpx"] - row["x"], row["dpy"] - row["y"]
    pxp, pyp = row["ppx"] - row["x"], row["ppy"] - row["y"]
    da = math.atan2(dyp, dxp) / TAU
    rd = math.hypot(dxp, dyp)
    rp = math.hypot(pxp, pyp)
    rs, es = row["rs"], row["es"]
    full_turn = abs(wrap(math.atan2(pyp, pxp) / TAU - da))
    full = max(part(full_turn, rs), part(abs(rd - rp), es))

    x, y = hx - row["x"], hy - row["y"]
    def turn_left():
        best_left, best_err = None, None
        a = math.sqrt(rd * rd - x * x) if abs(x) < rd else 0.0
        for k in (1, 2):
            ty = a if k == 1 else -a
            left = abs(wrap(math.atan2(ty, x) / TAU - da))
            err = abs((ty - y) - LIFT * abs(math.sin(TAU * left)))
            if best_err is None or err < best_err:
                best_left, best_err = left, err
            if a == 0:
                break
        return best_left

    if off_belt or rs <= 0 or full <= 0:
        return max(1, part(turn_left(), rs))
    gone = math.floor((full_turn - turn_left()) / rs + 0.5)
    reach = math.ceil(abs(rd - rp) / es) if es > 0 else 0
    best_k, best_err = None, None
    start_k = 0 if gone <= 2 * reach + 3 else max(0, gone - 3)
    for k in range(start_k, min(full - 1, gone + 3) + 1):
        left = max(0.0, full_turn - k * rs)
        r = rd
        if es > 0 and abs(rd - rp) > es * k:
            r = rp + (1 if rd > rp else -1) * es * k
        lift = LIFT * abs(math.sin(TAU * left))
        for side in (1, 2):
            ang = TAU * (da + (left if side == 1 else -left))
            ex, ey = r * math.cos(ang) - x, r * math.sin(ang) - lift - y
            err = ex * ex + ey * ey
            if best_err is None or err < best_err:
                best_k, best_err = k, err
    if best_k is None:
        best_k = max(0, min(full - 1, gone))
    return max(1, full - best_k)


def analyse(out: pathlib.Path):
    info = json.loads((out / "info.json").read_text(encoding="utf-8"))
    rows = {r["unit"]: r for r in info["rows"] if r["group"] != "helper"}
    by_u = collections.defaultdict(list)
    with open(out / "g4_puts.jsonl", encoding="utf-8") as f:
        for line in f:
            if not line.strip():
                continue
            d = json.loads(line)
            by_u[d["u"]].append(d)

    lines = []
    for u in sorted(rows, key=lambda k: (rows[k]["group"], rows[k]["name"])):
        r = rows[u]
        recs = by_u.get(u, [])
        if not recs:
            lines.append(f"{r['name']:22s} ({r['kind']}, {r['belt']}, ov={r['override']}): NO DATA")
            continue
        # Segment into swings: from first tick c > 0 (when prev_c == 0) until c == 0
        swings = []
        cur = None
        for rec in recs:
            if rec["c"] > 0 and rec["prev_c"] == 0:
                cur = [rec]
                swings.append(cur)
            elif cur is not None:
                cur.append(rec)
                if rec["c"] == 0:
                    cur = None

        # Skip swings still holding at end
        complete = [sw for sw in swings if sw[-1]["c"] == 0]
        if len(complete) > 1:
            # Drop first swing if hand started mid-swing
            pass
        errs_hand = collections.Counter()
        errs_bridge = collections.Counter()
        drop_intervals = collections.Counter()
        spots = collections.Counter()
        drop_counts = collections.Counter()
        wait_ticks = []
        gaps_at_land = []
        prev_lanes_map = {}

        for sw in complete:
            U = sw[0]
            # Track new items per tick across sw
            drop_ticks = []
            for idx in range(len(sw)):
                rec = sw[idx]
                prev_c = rec["prev_c"]
                c = rec["c"]
                if c < prev_c:
                    # Find new or increased-count items on lanes vs previous tick in sw
                    if idx > 0:
                        prev_l = sw[idx - 1]["lanes"]
                        cur_l = rec["lanes"]
                        new_items = []
                        for li_s, items in enumerate(cur_l, 1):
                            old_map = {it[0]: it for it in (prev_l[li_s - 1] if li_s - 1 < len(prev_l) else [])}
                            for it in items:
                                uid, pos, cnt, nm = it
                                if uid not in old_map or old_map[uid][2] != cnt:
                                    # Also measure gap ahead/behind on old_map!
                                    old_pos = sorted(o[1] for o in old_map.values())
                                    ahead = [p for p in old_pos if p <= pos]
                                    behind = [p for p in old_pos if p > pos]
                                    g_ahead = (pos - ahead[-1]) if ahead else None
                                    g_behind = (behind[0] - pos) if behind else None
                                    new_items.append((li_s, pos, cnt, uid, g_ahead, g_behind))
                                    spots[(li_s, pos)] += 1
                                    if g_ahead is not None or g_behind is not None:
                                        gaps_at_land.append((g_ahead, g_behind, pos))
                        drop_ticks.append((rec["t"], prev_c - c, new_items))
                        drop_counts[prev_c - c] += 1
            if not drop_ticks:
                continue
            t_first = drop_ticks[0][0]
            pred_h = U["t"] + leg_hand_py(r, U["hx"], U["hy"])
            pred_b = U["t"] + leg_bridge_lua_py(r, U["hx"], U["hy"], r["source_kind"] == "belt")
            errs_hand[t_first - pred_h] += 1
            errs_bridge[t_first - pred_b] += 1
            if len(drop_ticks) > 1:
                iv = tuple(dt[0] - t_first for dt in drop_ticks[1:])
                drop_intervals[iv] += 1
            # Count waiting ticks (status == 38 waiting_for_space_in_destination)
            w_cnt = sum(1 for rec in sw if rec["st"] == 38)
            if w_cnt:
                wait_ticks.append(w_cnt)

        msg = (
            f"{r['name']:22s} [{r['group']:11s}] {r['kind']:21s} q={r['quality']:9s} belt={r['belt']:22s} "
            f"ov={r['override']:2d} tpc={r['tpc']:2d} n={len(complete):3d} "
            f"err_h={dict(sorted(errs_hand.items()))} err_b={dict(sorted(errs_bridge.items()))} "
            f"spots={dict(spots.most_common(4))} dcnt={dict(drop_counts)}"
        )
        if drop_intervals:
            msg += f" iv={dict(drop_intervals.most_common(3))}"
        if wait_ticks:
            msg += f" wait38={min(wait_ticks)}..{max(wait_ticks)}({len(wait_ticks)})"
        if gaps_at_land and r["group"] in ("blocked", "busy", "stack_merge"):
            msg += f" gaps_sample={gaps_at_land[:4]}"
        lines.append(msg)

    text = "\n".join(lines)
    (out / "analysis.txt").write_text(text, encoding="utf-8")
    print(text[:7000])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ticks", type=int, default=3600)
    ap.add_argument("--speed", type=float, default=30)
    ap.add_argument("--analyse-only", action="store_true")
    args = ap.parse_args()
    if args.analyse_only:
        analyse(g4_common.G4_ART / "puts")
    else:
        run(args)


if __name__ == "__main__":
    main()
