#!/usr/bin/env python3
"""Task G1 Question 1: Measure two belt tiers in a row on real Factorio 2.1 (headless).

Tests:
1. Static LuaTransportLine properties (line_length, total_segment_length, line_equals,
   belt_neighbours, get_line_item_position) across all tier pairs, sandwiches, curves,
   undergrounds, and loaders.
2. Sparse single-item crossings across tier boundaries at every initial phase to find the
   exact boundary position formula and per-part speeds.
3. Packed flowing across speed-up and speed-down tier transitions (gaps, bunching, throughput).
4. Backed-up and releasing across tier transitions.

Outputs JSON report to art-src/belt-v2/G1/two_tier_results.json (or --out).
"""
from __future__ import annotations

import argparse
import collections
import json
import pathlib
import sys

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import common  # noqa: E402

TIERS = [
    ("yellow", "transport-belt", "loader", 8),
    ("red", "fast-transport-belt", "fast-loader", 16),
    ("blue", "express-transport-belt", "express-loader", 24),
    ("turbo", "turbo-transport-belt", "turbo-loader", 32),
]
TIER_MAP = {name: (belt, loader, spd) for name, belt, loader, spd in TIERS}


def inspect_static_api(s, available_tiers: list[tuple[str, str, str, int]]) -> dict:
    """Inspect LuaTransportLine properties for all tier pairs + sandwiches + curves/undergrounds."""
    tier_names = [t[0] for t in available_tiers]
    pairs = []
    for a in tier_names:
        for b in tier_names:
            pairs.append((a, b))

    lua_lines = [
        "surface(true)",
        "local res = {pairs = {}, special = {}, api_fields = {}}",
        # Probe optional LuaTransportLine fields on one belt
        'local probe = put("transport-belt", -10, -10, "e")',
        "local pl = probe.get_transport_line(1)",
        'local ok_out, out_l = pcall(function() return pl.output_lines end)',
        'local ok_in, in_l = pcall(function() return pl.input_lines end)',
        'res.api_fields = {has_output_lines = ok_out, output_lines_len = ok_out and #out_l or -1, has_input_lines = ok_in, input_lines_len = ok_in and #in_l or -1}',
        "probe.destroy()",
    ]

    # Build each (A, B) pair on its own row y = idx * 3: 4 of A then 4 of B
    for idx, (a, b) in enumerate(pairs):
        ba, _, _ = TIER_MAP[a]
        bb, _, _ = TIER_MAP[b]
        y = idx * 3
        lua_lines.append(f"""
        do
          local rA = run(0, {y}, 4, "e", "{ba}")
          local rB = run(4, {y}, 4, "e", "{bb}")
          local row = {{a = "{a}", b = "{b}", belts = {{}}}}
          local all = {{}}
          for _, e in ipairs(rA) do all[#all + 1] = e end
          for _, e in ipairs(rB) do all[#all + 1] = e end
          for k, e in ipairs(all) do
            local l1 = e.get_transport_line(1)
            local l2 = e.get_transport_line(2)
            local nxt = all[k + 1]
            local eq1 = nxt and l1.line_equals(nxt.get_transport_line(1)) or nil
            local eq2 = nxt and l2.line_equals(nxt.get_transport_line(2)) or nil
            local nb = e.belt_neighbours
            local ins, outs = {{}}, {{}}
            for _, x in ipairs(nb.inputs) do ins[#ins + 1] = x.unit_number end
            for _, x in ipairs(nb.outputs) do outs[#outs + 1] = x.unit_number end
            local p0 = l1.get_line_item_position(0)
            local p1 = l1.get_line_item_position(l1.line_length)
            local ok_o, ol = pcall(function() return l1.output_lines end)
            local ok_i, il = pcall(function() return l1.input_lines end)
            row.belts[#row.belts + 1] = {{
              idx = k,
              unit = e.unit_number,
              name = e.name,
              speed_256 = math.floor(e.prototype.belt_speed * 256 + 0.5),
              len1_256 = math.floor(l1.line_length * 256 + 0.5),
              len2_256 = math.floor(l2.line_length * 256 + 0.5),
              seg1_256 = math.floor(l1.total_segment_length * 256 + 0.5),
              seg2_256 = math.floor(l2.total_segment_length * 256 + 0.5),
              eq_next_1 = eq1,
              eq_next_2 = eq2,
              eq_self_op = (l1 == l1),
              inputs = ins,
              outputs = outs,
              out_lines_cnt = ok_o and #ol or -1,
              in_lines_cnt = ok_i and #il or -1,
              p0 = {{math.floor(p0.x * 256 + 0.5), math.floor(p0.y * 256 + 0.5)}},
              p1 = {{math.floor(p1.x * 256 + 0.5), math.floor(p1.y * 256 + 0.5)}},
            }}
          end
          res.pairs[#res.pairs + 1] = row
        end
        """)

    # Special layouts at negative y:
    # 1) Sandwich: 3 yellow -> 2 red -> 3 yellow at y = -6
    # 2) Curve tier change: 2 yellow east, 1 red at (2,-10) facing south (curve!) -> 2 red south
    # 3) Underground -> different tier belt: yellow ug-in (0,-15) -> yellow ug-out (3,-15) -> red (4,-15) -> red (5,-15)
    # 4) Loader mismatch: 3 turbo belts -> express-loader (different tier) at y = -20
    lua_lines.append("""
    do
      local s1 = run(0, -6, 3, "e", "transport-belt")
      local s2 = run(3, -6, 2, "e", "fast-transport-belt")
      local s3 = run(5, -6, 3, "e", "transport-belt")
      local all = {}
      for _, list in ipairs({s1, s2, s3}) do for _, e in ipairs(list) do all[#all + 1] = e end end
      local segs = {}
      for _, e in ipairs(all) do
        segs[#segs + 1] = {name = e.name, seg1 = math.floor(e.get_transport_line(1).total_segment_length * 256 + 0.5)}
      end
      res.special.sandwich_y_r_y = segs
    end
    do
      local b0 = put("transport-belt", 0, -10, "e")
      local b1 = put("transport-belt", 1, -10, "e")
      local c  = put("fast-transport-belt", 2, -10, "s")
      local b2 = put("fast-transport-belt", 2, -9, "s")
      local segs = {}
      for _, e in ipairs({b0, b1, c, b2}) do
        segs[#segs + 1] = {
          name = e.name,
          shape = e.belt_shape,
          seg1 = math.floor(e.get_transport_line(1).total_segment_length * 256 + 0.5),
          seg2 = math.floor(e.get_transport_line(2).total_segment_length * 256 + 0.5),
        }
      end
      res.special.curve_yellow_to_red_turn = segs
    end
    do
      local u1 = put("underground-belt", 0, -15, "e", {type = "input"})
      local u2 = put("underground-belt", 3, -15, "e", {type = "output"})
      local r1 = put("fast-transport-belt", 4, -15, "e")
      local r2 = put("fast-transport-belt", 5, -15, "e")
      local segs = {}
      for _, e in ipairs({u1, u2, r1, r2}) do
        local l1 = e.get_transport_line(1)
        local l3 = e.get_max_transport_line_index() >= 3 and e.get_transport_line(3) or nil
        segs[#segs + 1] = {
          name = e.name,
          seg1 = math.floor(l1.total_segment_length * 256 + 0.5),
          seg3 = l3 and math.floor(l3.total_segment_length * 256 + 0.5) or nil,
        }
      end
      res.special.ug_yellow_to_red = segs
    end
    """)
    if any(t[0] == "turbo" for t in available_tiers):
        lua_lines.append("""
        do
          local t1 = run(0, -20, 3, "e", "turbo-transport-belt")
          local ld = put("express-loader", 3.5, -20 + 0.5, "e", {type = "input", centre = true})
          ld.update_connections()
          local segs = {}
          for _, e in ipairs({t1[1], t1[2], t1[3], ld}) do
            segs[#segs + 1] = {name = e.name, seg1 = math.floor(e.get_transport_line(1).total_segment_length * 256 + 0.5)}
          end
          res.special.turbo_to_express_loader = segs
        end
        """)

    lua_lines.append("return helpers.table_to_json(res)")
    raw = s.lua("\n".join(lua_lines))
    return json.loads(raw)


def trace_sparse_crossings(s, det, out_dir: pathlib.Path, pairs_to_test: list[tuple[str, str]]) -> dict:
    """Trace single items across tier boundaries at multiple starting phases."""
    results = {}
    for a, b in pairs_to_test:
        ba, _, sa = TIER_MAP[a]
        bb, _, sb = TIER_MAP[b]
        phases = list(range(sa))  # test every single phase 0..sa-1 on belt 2!
        # Put each phase on its own row y = p * 3:
        # 3 belts of A (x=0,1,2) -> 3 belts of B (x=3,4,5)
        # Insert 1 iron-plate on belt[1] (x=1) at position (sa - 1 - p) / 256? Wait: insert at pos 0..1 on belt[2]?
        # Better: insert on belt[1] (x=1) at (200 + p) / 256? Wait: belt length is 1.0 (256 units, 0=exit, 256=entry).
        #Wait: in LuaTransportLine, is 0 entry or exit? Let's check! In BELT-DETERMINISM.md: 0 = exit? Wait: let's check both!
        # Let's place item at pos = (0.5 + p / 256.0) on belt[1] so it has plenty of room to walk through belt[2] -> belt[3]!
        lua_rows = []
        for p in phases:
            y = p * 3
            pos_tile = f"{(128 + p) / 256.0:.12f}"
            lua_rows.append(f"""
            do
              local rA = run(0, {y}, 3, "e", "{ba}")
              local rB = run(3, {y}, 3, "e", "{bb}")
              rA[2].get_transport_line(1).insert_at({pos_tile}, {{name = "iron-plate", count = 1}})
            end
            """)
        scene = "\n".join(lua_rows)
        rec_path = out_dir / f"sparse_{a}_to_{b}.jsonl"
        s.scene(scene, ticks=80, out=rec_path, speed=40)
        rec = det.load(rec_path)

        # Build lookup: unit -> (row_y, belt_idx 0..5, tier_name)
        # In det meta: pt0, ptm, pt1 are in 1/256 tiles. Belt at tile (x, y) has y_256 = y*256 + 128 +/- 128.
        row_belts: dict[int, list[tuple[int, int, str]]] = collections.defaultdict(list)
        lane_info = {}
        for j, m in enumerate(rec.lanes, start=1):
            unit, name, _tp, _sh, _dr, lidx, length, pt0, ptm, pt1, spd, _z, _sp = m
            if lidx != 1:
                continue
            y_tile = round((ptm[1] - 128) / 256)
            x_tile = round((ptm[0] - 128) / 256)
            row = y_tile // 3
            row_belts[row].append((x_tile, j, name, unit, spd))
            lane_info[j] = (row, x_tile, name, unit, spd)
        for row in row_belts:
            row_belts[row].sort()

        # Track each row's single item across ticks
        crossings = []
        speeds_a = collections.Counter()
        speeds_b = collections.Counter()
        for row, belts in sorted(row_belts.items()):
            # Find item trajectory
            traj = []
            for t, d in zip(rec.ticks, rec.rows):
                found = []
                for x_tile, j, name, unit, spd in belts:
                    if j in d:
                        for uid, pos, cnt, nid in d[j]:
                            found.append((x_tile, name, spd, uid, pos))
                if len(found) == 1:
                    traj.append((t, *found[0]))
            for idx in range(1, len(traj)):
                t0, x0, n0, s0, u0, p0 = traj[idx - 1]
                t1, x1, n1, s1, u1, p1 = traj[idx]
                if t1 != t0 + 1:
                    continue
                if x0 == x1:
                    dp = p0 - p1
                    if x0 < 3:
                        speeds_a[dp] += 1
                    else:
                        speeds_b[dp] += 1
                elif x0 == 2 and x1 == 3:
                    # Boundary crossing A -> B!
                    crossings.append({
                        "phase": row,
                        "tick_before": t0,
                        "tick_after": t1,
                        "uid_before": u0,
                        "uid_after": u1,
                        "pos_before": p0,
                        "pos_after": p1,
                        "rem_exit": p0,
                        "entered": 256 - p1,
                    })
        results[f"{a}->{b}"] = {
            "speed_a": sa,
            "speed_b": sb,
            "observed_delta_a": dict(speeds_a),
            "observed_delta_b": dict(speeds_b),
            "crossings": crossings,
        }
    return results


def trace_packed_flowing(s, det, out_dir: pathlib.Path, pairs_to_test: list[tuple[str, str]]) -> dict:
    """Measure packed flowing across tier transitions (speed-up gaps, speed-down bunching/backup)."""
    results = {}
    for a, b in pairs_to_test:
        ba, la, sa = TIER_MAP[a]
        bb, lb, sb = TIER_MAP[b]
        # Loader of tier A at (1, 0) outputting from infinity chest at (-1, 0) -> 6 belts of A (x=2..7) -> 6 belts of B (x=8..13) -> loader of tier B at (15, 0) into infinity chest at (17, 0)
        # Note: 1x2 loader position: output loader at x=0.5 means belt end at x=1 (tile 1,0), chest at x=-1 (tile -1,0) ->Wait: check loaders.lua!
        # In loaders.lua: output loader belt end is x0 - 1 (centre at x0 - 1), chest at x0 - 2. Let's use x0 = 4:
        # output loader at position {x=3, y=0.5} (occupies tiles 2 and 3, belt end is tile 3, chest at tile 1 -> x=1.5).
        # Let's verify with belts at x=4..9 (6 of A), x=10..15 (6 of B), input loader at {x=17, y=0.5} (occupies 16,17, belt end tile 16, chest at 18 -> x=18.5).
        scene = f"""
        local c_in = put("infinity-chest", 1, 0, "e")
        c_in.set_infinity_container_filter(1, {{name = "iron-plate", count = 100, mode = "exactly"}})
        local ld_in = put("{la}", 3, 0.5, "e", {{type = "output", centre = true}})
        ld_in.update_connections()
        run(4, 0, 6, "e", "{ba}")
        run(10, 0, 6, "e", "{bb}")
        local ld_out = put("{lb}", 17, 0.5, "e", {{type = "input", centre = true}})
        ld_out.update_connections()
        local c_out = put("infinity-chest", 18, 0, "e")
        c_out.remove_unfiltered_items = true
        """
        rec_path = out_dir / f"packed_flow_{a}_to_{b}.jsonl"
        s.scene(scene, ticks=240, out=rec_path, speed=40, warm=240)
        rec = det.load(rec_path)

        # Map lane 1 of belts x=4..15
        belts = []
        for j, m in enumerate(rec.lanes, start=1):
            unit, name, tp, _sh, _dr, lidx, _length, _p0, ptm, _p1, spd, _z, _sp = m
            if tp == "transport-belt" and lidx == 1:
                x_tile = round((ptm[0] - 128) / 256)
                belts.append((x_tile, j, name, spd))
        belts.sort()

        # Analyze gaps & per-tick deltas on last 3 belts of A (x=7,8,9) and first 3 belts of B (x=10,11,12)
        # and overall positions along the 12-belt line (world_pos from exit of x=15: (15 - x_tile)*256 + pos)
        gaps_a = collections.Counter()
        gaps_b = collections.Counter()
        deltas_by_belt: dict[int, collections.Counter] = collections.defaultdict(collections.Counter)
        prev_pos: dict[int, tuple[int, int]] = {}  # uid -> (x_tile, pos)
        crossings_count = 0
        cross_samples = []

        for t_idx, (t, d) in enumerate(zip(rec.ticks, rec.rows)):
            cur_pos: dict[int, tuple[int, int]] = {}
            pts_a = []
            pts_b = []
            for x_tile, j, _name, _spd in belts:
                for uid, pos, _cnt, _nid in d.get(j, ()):
                    cur_pos[uid] = (x_tile, pos)
                    # linear coord increasing from back (x=4) to front (x=15):
                    lin = (x_tile - 4) * 256 + (256 - pos)
                    if x_tile <= 9:
                        pts_a.append(lin)
                    else:
                        pts_b.append(lin)
                    if uid in prev_pos:
                        px, pp = prev_pos[uid]
                        if px == x_tile:
                            deltas_by_belt[x_tile][pp - pos] += 1
                        elif px == 9 and x_tile == 10:
                            crossings_count += 1
                            if len(cross_samples) < 12:
                                cross_samples.append({"tick": t, "pos_before": pp, "pos_after": pos, "rem": pp, "entered": 256 - pos})
            pts_a.sort()
            pts_b.sort()
            for i in range(1, len(pts_a)):
                gaps_a[pts_a[i] - pts_a[i - 1]] += 1
            for i in range(1, len(pts_b)):
                gaps_b[pts_b[i] - pts_b[i - 1]] += 1
            prev_pos = cur_pos

        results[f"{a}->{b}"] = {
            "speed_a": sa,
            "speed_b": sb,
            "crossings_240t": crossings_count,
            "gaps_on_A_top5": gaps_a.most_common(5),
            "gaps_on_B_top5": gaps_b.most_common(5),
            "deltas_last_A_x9": dict(deltas_by_belt[9]),
            "deltas_first_A_x4": dict(deltas_by_belt[4]),
            "deltas_first_B_x10": dict(deltas_by_belt[10]),
            "deltas_last_B_x15": dict(deltas_by_belt[15]),
            "cross_samples": cross_samples,
        }
    return results


def trace_backup_and_release(s, det, out_dir: pathlib.Path, pairs_to_test: list[tuple[str, str]]) -> dict:
    """Fill A->B backed up to dead-end, then release by placing a sink loader, and watch the release wave."""
    results = {}
    for a, b in pairs_to_test:
        ba, la, sa = TIER_MAP[a]
        bb, lb, sb = TIER_MAP[b]
        # 5 belts of A (x=4..8) -> 5 belts of B (x=9..13). Dead end at x=13 for 150 ticks (fills completely),
        # then attach sink loader at x=15,14 + infinity chest at 16 at t0+180 and record 240 ticks!
        scene = f"""
        local c_in = put("infinity-chest", 1, 0, "e")
        c_in.set_infinity_container_filter(1, {{name = "iron-plate", count = 100, mode = "exactly"}})
        local ld_in = put("{la}", 3, 0.5, "e", {{type = "output", centre = true}})
        ld_in.update_connections()
        run(4, 0, 5, "e", "{ba}")
        run(9, 0, 5, "e", "{bb}")
        local t0 = game.tick
        at(t0 + 200, [[
          local ld_out = put("{lb}", 15, 0.5, "e", {{type = "input", centre = true}})
          ld_out.update_connections()
          local c_out = put("infinity-chest", 16, 0, "e")
          c_out.remove_unfiltered_items = true
        ]])
        """
        rec_path = out_dir / f"backup_release_{a}_to_{b}.jsonl"
        s.scene(scene, ticks=360, out=rec_path, speed=40, warm=0)
        rec = det.load(rec_path)

        belts = []
        for j, m in enumerate(rec.lanes, start=1):
            unit, name, tp, _sh, _dr, lidx, _length, _p0, ptm, _p1, spd, _z, _sp = m
            if tp == "transport-belt" and lidx == 1:
                x_tile = round((ptm[0] - 128) / 256)
                belts.append((x_tile, j, name, spd))
        belts.sort()

        # Find the mark tick when sink was added
        mark_tick = rec.marks[0][0] if rec.marks else None
        # Check deltas before mark (around t0+150..199: should be standing = 0) and after mark (release + steady)
        deltas_before: dict[int, collections.Counter] = collections.defaultdict(collections.Counter)
        deltas_after: dict[int, collections.Counter] = collections.defaultdict(collections.Counter)
        first_move_tick: dict[int, int] = {}
        first_cross_after = None
        prev_pos: dict[int, tuple[int, int]] = {}
        for t, d in zip(rec.ticks, rec.rows):
            cur_pos: dict[int, tuple[int, int]] = {}
            for x_tile, j, _name, _spd in belts:
                for uid, pos, _cnt, _nid in d.get(j, ()):
                    cur_pos[uid] = (x_tile, pos)
                    if uid in prev_pos and mark_tick is not None:
                        px, pp = prev_pos[uid]
                        if px == x_tile:
                            dp = pp - pos
                            if mark_tick - 40 <= t < mark_tick:
                                deltas_before[x_tile][dp] += 1
                            elif t > mark_tick:
                                deltas_after[x_tile][dp] += 1
                                if dp > 0 and x_tile not in first_move_tick:
                                    first_move_tick[x_tile] = t - mark_tick
                        elif px == 8 and x_tile == 9 and t > mark_tick and first_cross_after is None:
                            first_cross_after = {"dt": t - mark_tick, "pos_before": pp, "pos_after": pos}
            prev_pos = cur_pos

        results[f"{a}->{b}"] = {
            "speed_a": sa,
            "speed_b": sb,
            "mark_tick": mark_tick,
            "standing_deltas_x8_x9": {
                "x8": dict(deltas_before[8]),
                "x9": dict(deltas_before[9]),
            },
            "first_move_dt_by_x": {str(x): first_move_tick.get(x) for x in range(4, 14)},
            "first_cross_after": first_cross_after,
            "post_release_deltas_by_x": {str(x): dict(deltas_after[x]) for x in range(4, 14)},
        }
    return results


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--out", default="")
    args = ap.parse_args()

    det = common.configure_g1_det()
    out_dir = det.BASE / "two_tier"
    out_dir.mkdir(parents=True, exist_ok=True)
    out_json = pathlib.Path(args.out) if args.out else (det.BASE / "two_tier_results.json")

    s = det.Server()
    s.start(fresh=True)
    try:
        mods = json.loads(s.lua("return helpers.table_to_json(script.active_mods)"))
        avail = []
        for name, belt, loader, spd in TIERS:
            has = s.lua(f'return prototypes.entity["{belt}"] ~= nil') == "true"
            if has:
                avail.append((name, belt, loader, spd))
        print("Active mods:", mods)
        print("Available tiers:", avail)

        static_res = inspect_static_api(s, avail)
        # Summarize static_res quickly
        same_seg = []
        diff_seg = []
        for row in static_res["pairs"]:
            segs = [b["seg1_256"] for b in row["belts"]]
            same_tier = row["a"] == row["b"]
            if len(set(segs)) == 1:
                same_seg.append((row["a"], row["b"], segs[0]))
            else:
                diff_seg.append((row["a"], row["b"], segs))
        print(f"Static pairs: {len(same_seg)} merged into 1 segment, {len(diff_seg)} split into multiple segments")
        for row in diff_seg[:4]:
            print("  split example:", row)
        print("  api_fields:", static_res["api_fields"])
        print("  special:", json.dumps(static_res["special"]))

        sparse_pairs = [
            ("yellow", "yellow"),
            ("yellow", "red"),
            ("red", "yellow"),
            ("red", "blue"),
            ("blue", "red"),
            ("yellow", "blue"),
            ("blue", "yellow"),
        ]
        if any(t[0] == "turbo" for t in avail):
            sparse_pairs += [
                ("turbo", "turbo"),
                ("blue", "turbo"),
                ("turbo", "blue"),
                ("turbo", "yellow"),
                ("yellow", "turbo"),
                ("turbo", "red"),
                ("red", "turbo"),
            ]
        sparse_res = trace_sparse_crossings(s, det, out_dir, sparse_pairs)
        for k, v in sparse_res.items():
            c0 = v["crossings"][:3]
            print(f"Sparse {k}: dA={v['observed_delta_a']} dB={v['observed_delta_b']} crossings(n={len(v['crossings'])}) sample={c0}")

        flow_pairs = [
            ("yellow", "red"),
            ("red", "yellow"),
            ("red", "blue"),
            ("blue", "red"),
            ("yellow", "turbo"),
            ("turbo", "yellow"),
            ("blue", "turbo"),
            ("turbo", "blue"),
        ]
        flow_pairs = [p for p in flow_pairs if any(t[0] == p[0] for t in avail) and any(t[0] == p[1] for t in avail)]
        flow_res = trace_packed_flowing(s, det, out_dir, flow_pairs)
        for k, v in flow_res.items():
            print(f"Packed flow {k}: cross={v['crossings_240t']} gapsA={v['gaps_on_A_top5']} gapsB={v['gaps_on_B_top5']} dA9={v['deltas_last_A_x9']} dB10={v['deltas_first_B_x10']}")

        backup_pairs = [p for p in [("yellow", "red"), ("red", "yellow"), ("yellow", "turbo"), ("turbo", "yellow")]
                        if any(t[0] == p[0] for t in avail) and any(t[0] == p[1] for t in avail)]
        backup_res = trace_backup_and_release(s, det, out_dir, backup_pairs)
        for k, v in backup_res.items():
            print(f"Backup/release {k}: first_move={v['first_move_dt_by_x']} first_cross={v['first_cross_after']} x8_after={v['post_release_deltas_by_x']['8']} x9_after={v['post_release_deltas_by_x']['9']}")

        full = {
            "active_mods": mods,
            "available_tiers": avail,
            "static": static_res,
            "sparse": sparse_res,
            "packed_flow": flow_res,
            "backup_release": backup_res,
        }
        out_json.write_text(json.dumps(full, indent=2), encoding="utf-8")
        print("Wrote", out_json)
    finally:
        s.stop()


if __name__ == "__main__":
    main()
