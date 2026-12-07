#!/usr/bin/env python3
"""Test specific G4 hypotheses on a fresh headless Factorio 2.1 scratch server:
1. All 5.1% 'hand emptied, no new item on drop_target' hypotheses:
   - curve pushback onto upstream in1 (left/right, with vs without in1)
   - underground entrance/exit & splitter pushback/crossings
   - same-tick pickup by downstream inserter or loader
   - car parked at drop_position, ghost drop_target, deconstruction-marked belt
2. Exact pickup selection on return arc (burner, basic, long, fast, bulk, stack)
   when multiple items are on the near lane.
3. Multi-item partial pickup timeout (waiting_for_more_items when belt goes dry).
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

V.tests = {}
local function chest(x, y, item)
  local c = put("infinity-chest", x, y, "n")
  if item then c.infinity_container_filters = {{index=1, name=item, count=100, mode="exactly"}}
  else c.remove_unfiltered_items = true end
  return c
end

local function reg(name, e, extra)
  E[name] = e
  local r = {name=name, u=e.unit_number, ins=e.name, x=e.position.x, y=e.position.y,
             ppx=e.pickup_position.x, ppy=e.pickup_position.y,
             dpx=e.drop_position.x, dpy=e.drop_position.y}
  if extra then for k,v in pairs(extra) do r[k] = v end end
  V.tests[#V.tests+1] = r
  return e
end

-- H1: Left curve WITH in1 vs WITHOUT in1 (inner lane len=106, fast belt)
do
  -- With in1
  chest(7, 1, "iron-plate")
  local inb = put("fast-transport-belt", 5, 2, "n", {name="h_lc_in"})
  local crv = put("fast-transport-belt", 5, 1, "w", {name="h_lc_crv"})
  run(4, 1, 5, "w", "fast-transport-belt")
  local h = put("bulk-inserter", 6, 1, "e")
  h.inserter_stack_size_override = 4
  every(12, "E.h_lc_in.get_transport_line(1).insert_at(200/256, {name='copper-plate', count=1})")
  reg("h1_lc_with_in", h, {watch = {"h_lc_in", "h_lc_crv"}})

  -- Without in1 (dead start curve!)
  chest(7, 11, "iron-plate")
  local crv2 = put("fast-transport-belt", 5, 11, "w", {name="h_lc_noin_crv"})
  run(4, 11, 5, "w", "fast-transport-belt")
  local h2 = put("bulk-inserter", 6, 11, "e")
  h2.inserter_stack_size_override = 4
  every(12, "E.h_lc_noin_crv.get_transport_line(1).insert_at(61/256, {name='copper-plate', count=1})")
  reg("h1_lc_no_in", h2, {watch = {"h_lc_noin_crv"}})
end

-- H2: Right curve with in1 (north->east, inserter west dropping east onto inner lane len=106?
-- Wait: east curve from north: line 1 is outer (left), line 2 is inner (right)! Inserter at (4, 21) dir=w drops at (5.3, 21.5) onto far=line 2=inner!)
do
  chest(3, 21, "iron-plate")
  local inb = put("fast-transport-belt", 5, 20, "s", {name="h_rc_in"})
  local crv = put("fast-transport-belt", 5, 21, "e", {name="h_rc_crv"})
  run(6, 21, 5, "e", "fast-transport-belt")
  local h = put("bulk-inserter", 4, 21, "w")
  h.inserter_stack_size_override = 4
  every(12, "E.h_rc_in.get_transport_line(2).insert_at(200/256, {name='copper-plate', count=1})")
  reg("h2_rc_with_in", h, {watch = {"h_rc_in", "h_rc_crv"}})
end

-- H3: Underground entrance (ug_in) & exit (ug_out) & splitter busy drops
do
  -- ug_in: inserter drops at pos=0 on ug_in; feed traffic into ug_in from behind!
  chest(5, 30, "iron-plate")
  local b_pre = run(1, 32, 4, "e", "fast-transport-belt")
  E["h_ug_pre"] = b_pre[4]
  local ugin = put("underground-belt", 5, 32, "e", {type="input", name="h_ugin"})
  local ugout = put("underground-belt", 8, 32, "e", {type="output", name="h_ugout"})
  run(9, 32, 4, "e", "fast-transport-belt") sink(13, 32, "e")
  every(3, "feed(E.h_ug_pre, 2, 'copper-plate')")
  local h = put("bulk-inserter", 5, 31, "n")
  h.inserter_stack_size_override = 4
  reg("h3_ugin", h, {watch = {"h_ug_pre", "h_ugin", "h_ugout"}})

  -- splitter: inserter drops onto splitter at (5, 42)
  chest(5, 40, "iron-plate")
  local sp_pre = put("fast-transport-belt", 4, 42, "e", {name="h_sp_pre"})
  local sp = put("splitter", 5.5, 42.5, "e", {centre=true, name="h_sp"})
  local sp_o1 = put("fast-transport-belt", 6, 42, "e", {name="h_sp_o1"})
  local sp_o2 = put("fast-transport-belt", 6, 43, "e", {name="h_sp_o2"})
  sink(7, 42, "e") sink(7, 43, "e")
  every(3, "feed(E.h_sp_pre, 2, 'copper-plate')")
  local hsp = put("bulk-inserter", 5, 41, "n")
  hsp.inserter_stack_size_override = 4
  reg("h3_split", hsp, {watch = {"h_sp_pre", "h_sp", "h_sp_o1", "h_sp_o2"}})
end

-- H4: Same-tick pickup by another inserter OR loader on the drop belt!
do
  -- Two fast inserters at the same belt tile: A drops onto (5, 52), B picks from (5, 52)
  chest(5, 50, "iron-plate")
  local b = put("transport-belt", 5, 52, "e", {name="h_same_b"})
  local ha = put("fast-inserter", 5, 51, "n")
  ha.inserter_stack_size_override = 1
  chest(5, 54, nil)
  local hb = put("fast-inserter", 5, 53, "n", {name="h_same_taker"})
  hb.inserter_stack_size_override = 1
  reg("h4_same_ins", ha, {watch = {"h_same_b"}, taker = "h_same_taker"})

  -- Inserter drops onto a belt right in front of a draining loader-1x1
  chest(5, 60, "iron-plate")
  local b2 = put("transport-belt", 5, 62, "e", {name="h_ldr_b"})
  sink(6, 62, "e")
  local hl = put("fast-inserter", 5, 61, "n")
  hl.inserter_stack_size_override = 1
  reg("h4_same_ldr", hl, {watch = {"h_ldr_b"}})
end

-- H5: Deconstruction mark, Ghost (destroy belt), and Car at drop_position!
do
  -- Marked for deconstruction at t=100
  chest(5, 70, "iron-plate")
  local bd = put("transport-belt", 5, 72, "e", {name="h_decon_b"})
  run(6, 72, 4, "e") sink(10, 72, "e")
  local hd = put("fast-inserter", 5, 71, "n")
  hd.inserter_stack_size_override = 1
  at(100, "E.h_decon_b.order_deconstruction(game.forces.player)")
  reg("h5_decon", hd, {watch = {"h_decon_b"}})

  -- Destroyed leaving ghost at t=100
  chest(5, 80, "iron-plate")
  local bg = put("transport-belt", 5, 82, "e", {name="h_ghost_b"})
  local hg = put("fast-inserter", 5, 81, "n")
  hg.inserter_stack_size_override = 1
  at(100, "local p = E.h_ghost_b.position local d = E.h_ghost_b.direction E.h_ghost_b.destroy() S.create_entity{name='entity-ghost', inner_name='transport-belt', position=p, direction=d, force=game.forces.player}")
  reg("h5_ghost", hg, {watch = {"h_ghost_b"}})

  -- Car parked over belt/drop_position at t=100!
  chest(5, 90, "iron-plate")
  local bc = put("transport-belt", 5, 92, "e", {name="h_car_b"})
  local hc = put("fast-inserter", 5, 91, "n")
  hc.inserter_stack_size_override = 1
  at(100, "S.create_entity{name='car', position={5.5, 92.7}, force=game.forces.player}")
  reg("h5_car", hc, {watch = {"h_car_b"}})
end

-- H6: Partial-stack pickup wait timeout (ov=8, feed only 2 items, wait 500 ticks)
do
  local bp = put("transport-belt", 5, 100, "e", {name="h_part_b"})
  bp.get_transport_line(2).insert_at(60/256, {name="iron-plate", count=1})
  bp.get_transport_line(2).insert_at(140/256, {name="iron-plate", count=1})
  chest(5, 102, nil)
  local hp = put("bulk-inserter", 5, 101, "n")
  hp.inserter_stack_size_override = 8
  reg("h6_partial_wait", hp, {watch = {"h_part_b"}})
end

-- H7: Return-arc pickup selection trace (burner, basic, fast, long on packed yellow belt)
do
  source(0, 110, "e", "iron-plate") run(1, 110, 11, "e", "transport-belt") sink(12, 110, "e")
  for idx, tier in ipairs({"burner-inserter", "inserter", "fast-inserter"}) do
    local x = 3 + idx * 2
    chest(x, 112, nil)
    local hi = put(tier, x, 111, "n")
    if tier == "burner-inserter" then hi.get_fuel_inventory().insert({name="coal", count=20}) end
    hi.inserter_stack_size_override = 1
    reg("h7_" .. tier, hi, {})
  end
end

local eei = put("electric-energy-interface", -6, 10, "n")
eei.power_production = 1e9; eei.electric_buffer_size = 1e9
for yy = 0, 120, 12 do put("substation", -2, yy, "n") end

return helpers.table_to_json({tests = V.tests})
"""

REC_LUA = r"""
local function snap_belt(e)
  if not (e and e.valid) then return nil end
  local ok_m, ml = pcall(function() return e.get_max_transport_line_index() end)
  if not ok_m then return nil end
  local out = {}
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

if not V.g4h_init then
  V.g4h_st = {}
  for _, r in ipairs(V.tests) do
    V.g4h_st[r.name] = {e = E[r.name], r = r, prev_c = 0}
  end
  V.g4h_init = true
  helpers.write_file("g4_hyp.jsonl", "", false)
end

local now = game.tick
local out = {}
for _, r in ipairs(V.tests) do
  local st = V.g4h_st[r.name]
  local e = st.e
  if e and e.valid then
    local hs = e.held_stack
    local c = hs.valid_for_read and hs.count or 0
    local p = e.held_stack_position
    local dt = e.drop_target
    local pt = e.pickup_target
    local ws = {}
    for _, wn in ipairs(r.watch or {}) do
      ws[wn] = snap_belt(E[wn])
    end
    local taker_c = r.taker and E[r.taker] and (E[r.taker].held_stack.valid_for_read and E[r.taker].held_stack.count or 0) or nil
    if r.name:sub(1,3) == "h7_" then
      -- Record every tick for first 220 ticks for return arc trace + pickup belt!
      if now <= 220 then
        out[#out + 1] = helpers.table_to_json({
          t = now, name = r.name, c = c, prev_c = st.prev_c, st = e.status,
          hx = p.x, hy = p.y, pt_l2 = pt and snap_belt(pt)[2] or nil,
        })
      end
    elseif c > 0 or st.prev_c > 0 or now == 100 or now == 101 or now == 150 or now == 300 or now == 600 or now == 999 then
      out[#out + 1] = helpers.table_to_json({
        t = now, name = r.name, c = c, prev_c = st.prev_c, st = e.status,
        hx = p.x, hy = p.y,
        dt_type = dt and dt.type or "-", dt_name = dt and dt.name or "-",
        ws = ws, taker_c = taker_c,
      })
    end
    st.prev_c = c
  end
end
if #out > 0 then
  helpers.write_file("g4_hyp.jsonl", table.concat(out, "\n") .. "\n", true)
end
"""


def run():
    g4_common.configure_det(game_port=38134, rcon_port=38135, slot_name="scratch-hyp")
    out = g4_common.G4_ART / "hypotheses"
    out.mkdir(parents=True, exist_ok=True)
    s = det.Server()
    try:
        s.start(fresh=True)
        s.lua("game.speed = 1")
        s.lua("surface(true)")
        s.lua(det.HELPERS)
        info_str = s.lua(SCENE_LUA)
        (out / "info.json").write_text(info_str, encoding="utf-8")
        s.lua("V.g4h_init = nil every(1, [=[" + det.one_line(REC_LUA) + "]=])")
        t0 = s.tick()
        s.lua("game.speed = 30")
        s.wait_tick(t0 + 1000)
        s.lua("game.tick_paused = true")
        time.sleep(0.5)
        shutil.copyfile(det.DATA / "script-output" / "g4_hyp.jsonl", out / "g4_hyp.jsonl")
    finally:
        s.stop()
    analyse(out)


def analyse(out: pathlib.Path):
    recs = [json.loads(l) for l in (out / "g4_hyp.jsonl").read_text(encoding="utf-8").splitlines() if l.strip()]
    by_name = collections.defaultdict(list)
    for r in recs:
        by_name[r["name"]].append(r)

    lines = []
    # H1-H4 drop transitions
    for name in ("h1_lc_with_in", "h1_lc_no_in", "h2_rc_with_in", "h3_ugin", "h3_split", "h4_same_ins", "h4_same_ldr"):
        ev = by_name[name]
        drops = 0
        where = collections.Counter()
        zero_samples = []
        for i in range(1, len(ev)):
            if ev[i]["c"] < ev[i]["prev_c"]:
                drops += 1
                # Compare ws against ev[i-1] if consecutive tick, else skip diff if prev was >1 tick ago
                if ev[i]["t"] - ev[i-1]["t"] == 1:
                    new_tags = []
                    for wn, cur_ls in ev[i]["ws"].items():
                        old_ls = ev[i-1]["ws"].get(wn) or []
                        old_uids = {it[0] for lst in old_ls for it in lst}
                        for li, lst in enumerate(cur_ls or [], 1):
                            for it in lst:
                                if it[0] not in old_uids and it[3] == "iron-plate":
                                    new_tags.append((wn, li, it[1]))
                    if new_tags:
                        for tg in new_tags:
                            where[tg[0]] += 1
                    else:
                        where["NONE_SEEN"] += 1
                        if len(zero_samples) < 3:
                            zero_samples.append((ev[i]["t"], ev[i]["taker_c"], ev[i]["ws"]))
                else:
                    where["NON_CONSEC"] += 1
        lines.append(f"{name:15s}: drops={drops}, seen_in={dict(where)}")
        if zero_samples:
            lines.append(f"  zero samples: {zero_samples[:2]}")

    # H5 decon, ghost, car
    for name in ("h5_decon", "h5_ghost", "h5_car"):
        ev = by_name[name]
        after100 = [(x["t"], x["c"], x["st"], x["dt_type"], x["dt_name"]) for x in ev if x["t"] >= 99]
        lines.append(f"{name:15s}: t>=99 count={len(after100)}, sample={after100[:8]}")

    # H6 partial wait
    hp = by_name["h6_partial_wait"]
    lines.append(f"h6_partial_wait: {[(x['t'], x['c'], x['st']) for x in hp[:10]]}")

    # H7 return-arc trace for burner vs basic vs fast
    for name in ("h7_burner-inserter", "h7_inserter", "h7_fast-inserter"):
        ev = by_name[name]
        # Find first drop (c:1->0) and next pick (c:0->1)
        lines.append(f"\n=== {name} first drop -> next pick ===")
        d1 = next((i for i in range(1, len(ev)) if ev[i]["c"] == 0 and ev[i-1]["c"] > 0), None)
        if d1 is not None:
            p2 = next((i for i in range(d1, len(ev)) if ev[i]["c"] > 0 and ev[i-1]["c"] == 0), None)
            if p2 is not None:
                for k in range(max(d1, p2 - 6), min(len(ev), p2 + 2)):
                    x = ev[k]
                    l2 = [(it[1], round(5.5 - (6.0 - it[1]/256), 3)) for it in (x["pt_l2"] or [])]
                    # Compute item world x: belt at x_ins..x_ins+1 -> pos/256 from exit!
                    lines.append(f"  t={x['t']:3d} c={x['c']} st={x['st']:2d} h=({x['hx']:.3f},{x['hy']:.3f}) belt_pos={[it[1] for it in (x['pt_l2'] or [])]}")

    text = "\n".join(lines)
    (out / "analysis.txt").write_text(text, encoding="utf-8")
    print(text[:7000])


if __name__ == "__main__":
    run()
