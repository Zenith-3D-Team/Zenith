#!/usr/bin/env python3
"""Task G1 Question 2: Measure closed belt loops on real Factorio 2.1 (headless).

Tests:
1. Build orders and orientations (CW, CCW, last-gap-at-different-positions, break-and-rejoin)
   on 2x2, 3x3, and 4x4 rings across yellow/red/turbo: inspects total_segment_length,
   line_equals, belt_neighbours, output_lines/input_lines.
2. Single-item circulation around the loop: checks whether every transition has identical
   step math or if one seam shows a cut (e.g. extra step or 0-step stall).
3. Packed loop (100% packed vs 1-gap vs half-full, built both by script insert_at and by
   feeding with a loader then closing the ring): stand vs flow, per-tick deltas on every belt.
4. Save & load persistence: verifies whether cut point / flow / positions / unique_ids are
   unchanged across save and server restart.
"""
from __future__ import annotations

import argparse
import collections
import json
import pathlib
import shutil
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import common  # noqa: E402


def build_4x4_ring_lua(order: str, belt: str = "transport-belt", cw: bool = True) -> str:
    """Return Lua code that builds a 4x4 ring on tiles x=0..3, y=0..3 in the given build order."""
    # CW coordinates & dirs:
    # (0,0)e, (1,0)e, (2,0)e, (3,0)s,
    # (3,1)s, (3,2)s, (3,3)w,
    # (2,3)w, (1,3)w, (0,3)n,
    # (0,2)n, (0,1)n
    if cw:
        pts = [
            (0, 0, "e"), (1, 0, "e"), (2, 0, "e"), (3, 0, "s"),
            (3, 1, "s"), (3, 2, "s"), (3, 3, "w"),
            (2, 3, "w"), (1, 3, "w"), (0, 3, "n"),
            (0, 2, "n"), (0, 1, "n"),
        ]
    else:
        pts = [
            (0, 0, "s"), (0, 1, "s"), (0, 2, "s"), (0, 3, "e"),
            (1, 3, "e"), (2, 3, "e"), (3, 3, "n"),
            (3, 2, "n"), (3, 1, "n"), (3, 0, "w"),
            (2, 0, "w"), (1, 0, "w"),
        ]
    if order == "seq_0":
        seq = pts
    elif order == "seq_mid":
        # Close at index 6 (opposite corner)
        seq = pts[7:] + pts[:6] + [pts[6]]
    elif order == "corners_first":
        corners = [pts[0], pts[3], pts[6], pts[9]]
        edges = [pts[i] for i in range(len(pts)) if i not in (0, 3, 6, 9)]
        seq = corners + edges
    elif order == "reverse":
        seq = list(reversed(pts))
    else:
        raise ValueError(order)

    lines = ["local ring = {}"]
    for i, (x, y, d) in enumerate(seq):
        lines.append(f'ring[{i + 1}] = put("{belt}", {x}, {y}, "{d}")')
    return "\n".join(lines), pts


def inspect_rings(s) -> list[dict]:
    """Build rings with different orders/sizes/orientations and inspect line properties."""
    cases = [
        ("cw_seq0_4x4_yellow", "seq_0", "transport-belt", True),
        ("cw_seqmid_4x4_yellow", "seq_mid", "transport-belt", True),
        ("cw_corners_4x4_yellow", "corners_first", "transport-belt", True),
        ("cw_rev_4x4_yellow", "reverse", "transport-belt", True),
        ("ccw_seq0_4x4_yellow", "seq_0", "transport-belt", False),
        ("cw_seq0_4x4_red", "seq_0", "fast-transport-belt", True),
    ]
    out = []
    for label, order, belt, cw in cases:
        build_lua, pts = build_4x4_ring_lua(order, belt, cw)
        # Map each tile back to canonical index 0..11
        canon_lua = ["local pts = {"]
        for x, y, _d in pts:
            canon_lua.append(f"  {{{x}, {y}}},")
        canon_lua.append("}")
        lua = f"""
        surface(true)
        {build_lua}
        {chr(10).join(canon_lua)}
        local info = {{label = "{label}", belts = {{}}}}
        for idx, pt in ipairs(pts) do
          local es = S.find_entities_filtered({{position = {{pt[1] + 0.5, pt[2] + 0.5}}, type = "transport-belt"}})
          local e = es[1]
          local l1 = e.get_transport_line(1)
          local l2 = e.get_transport_line(2)
          local ok_o1, ol1 = pcall(function() return l1.output_lines end)
          local ok_i1, il1 = pcall(function() return l1.input_lines end)
          local nb = e.belt_neighbours
          local ins, outs = {{}}, {{}}
          for _, x in ipairs(nb.inputs) do ins[#ins + 1] = x.unit_number end
          for _, x in ipairs(nb.outputs) do outs[#outs + 1] = x.unit_number end
          info.belts[#info.belts + 1] = {{
            canon = idx,
            x = pt[1], y = pt[2],
            unit = e.unit_number,
            shape = e.belt_shape,
            len1 = math.floor(l1.line_length * 256 + 0.5),
            len2 = math.floor(l2.line_length * 256 + 0.5),
            seg1 = math.floor(l1.total_segment_length * 256 + 0.5),
            seg2 = math.floor(l2.total_segment_length * 256 + 0.5),
            inputs = ins, outputs = outs,
            out_lines1 = ok_o1 and #ol1 or -1,
            in_lines1 = ok_i1 and #il1 or -1,
          }}
        end
        return helpers.table_to_json(info)
        """
        res = json.loads(s.lua(lua))
        out.append(res)

    # Also test 2x2 ring (4 curves)
    lua_2x2 = """
    surface(true)
    local b = {
      put("transport-belt", 0, 0, "e"),
      put("transport-belt", 1, 0, "s"),
      put("transport-belt", 1, 1, "w"),
      put("transport-belt", 0, 1, "n"),
    }
    local info = {label = "cw_2x2_yellow", belts = {}}
    for i, e in ipairs(b) do
      local l1 = e.get_transport_line(1)
      local l2 = e.get_transport_line(2)
      info.belts[#info.belts + 1] = {
        canon = i, unit = e.unit_number, shape = e.belt_shape,
        len1 = math.floor(l1.line_length * 256 + 0.5),
        len2 = math.floor(l2.line_length * 256 + 0.5),
        seg1 = math.floor(l1.total_segment_length * 256 + 0.5),
        seg2 = math.floor(l2.total_segment_length * 256 + 0.5),
      }
    end
    return helpers.table_to_json(info)
    """
    out.append(json.loads(s.lua(lua_2x2)))
    return out


def trace_single_item_loop(s, det, out_dir: pathlib.Path, order: str, cw: bool, belt: str = "transport-belt") -> dict:
    """Place 1 item on lane 1 and 1 item on lane 2 of a 4x4 loop and watch every transition for 450 ticks."""
    build_lua, pts = build_4x4_ring_lua(order, belt, cw)
    scene = f"""
    {build_lua}
    local e1 = S.find_entities_filtered({{position = {{0.5, 0.5}}, type = "transport-belt"}})[1]
    e1.get_transport_line(1).insert_at(0.5, {{name = "iron-plate", count = 1}})
    e1.get_transport_line(2).insert_at(0.5, {{name = "copper-plate", count = 1}})
    """
    rec_path = out_dir / f"loop_single_{order}_{'cw' if cw else 'ccw'}_{belt}.jsonl"
    s.scene(scene, ticks=450, out=rec_path, speed=40)
    rec = det.load(rec_path)

    # Map unit -> canon index (1..12)
    pos_to_canon = {(x, y): idx for idx, (x, y, _d) in enumerate(pts)}
    lane_map = {}
    for j, m in enumerate(rec.lanes, start=1):
        unit, _name, _tp, shape, _dr, lidx, length, _p0, ptm, _p1, spd, _z, _sp = m
        x_tile = round((ptm[0] - 128) / 256)
        y_tile = round((ptm[1] - 128) / 256)
        # Note: for curves, midpoint might be slightly offset from tile centre, so use floor(ptm/256)
        x_tile = ptm[0] // 256
        y_tile = ptm[1] // 256
        lane_map[j] = (pos_to_canon.get((x_tile, y_tile), -1), lidx, length, spd, shape)

    anomalies = {1: [], 2: []}
    transitions = {1: [], 2: []}
    prev = {}  # lidx -> (t, canon, pos, length)
    for t, d in zip(rec.ticks, rec.rows):
        for lidx in (1, 2):
            hits = []
            for j, its in d.items():
                canon, jl, length, spd, shape = lane_map[j]
                if jl == lidx and its:
                    hits.append((canon, its[0][1], length, spd))
            if len(hits) == 1:
                canon, pos, length, spd = hits[0]
                if lidx in prev:
                    pt, pc, pp, plen = prev[lidx]
                    if t == pt + 1:
                        if pc == canon:
                            dp = pp - pos
                            if dp != spd:
                                anomalies[lidx].append({"t": t, "canon": canon, "dp": dp, "expected": spd})
                        else:
                            # Transition pc -> canon
                            rem_exit = pp
                            entered = length - pos
                            total_step = rem_exit + entered
                            transitions[lidx].append({
                                "t": t, "from": pc, "to": canon,
                                "pos_before": pp, "pos_after": pos,
                                "len_after": length, "total_step": total_step,
                                "extra_step": total_step != spd,
                            })
                prev[lidx] = (t, canon, pos, length)
    return {
        "order": order,
        "cw": cw,
        "belt": belt,
        "lane1_transitions": len(transitions[1]),
        "lane1_extra_steps": [x for x in transitions[1] if x["extra_step"]],
        "lane1_anomalies": anomalies[1],
        "lane1_sample_transitions": transitions[1][:14],
        "lane2_transitions": len(transitions[2]),
        "lane2_extra_steps": [x for x in transitions[2] if x["extra_step"]],
        "lane2_anomalies": anomalies[2],
    }


def trace_packed_loop(s, det, out_dir: pathlib.Path, mode: str, order: str = "seq_0", belt: str = "transport-belt") -> dict:
    """Test packed 4x4 loop:
    mode='insert_full': fill every possible slot via insert_at / insert_at_back around the loop.
    mode='insert_minus1': fill max minus 1 item on each lane.
    mode='feed_then_close': feed via a temporary branch until completely full/backed-up, then close the ring!
    """
    build_lua, pts = build_4x4_ring_lua(order, belt, True)
    if mode in ("insert_full", "insert_minus1"):
        skip_last = "true" if mode == "insert_minus1" else "false"
        # Fill from front to back on each belt by trying positions 0..len step 0.05 (or 0.25)
        scene = f"""
        {build_lua}
        local total_l1, total_l2 = 0, 0
        local belts = S.find_entities_filtered({{type = "transport-belt"}})
        table.sort(belts, function(a, b) return a.unit_number < b.unit_number end)
        for idx, e in ipairs(belts) do
          for li = 1, 2 do
            local line = e.get_transport_line(li)
            local len = line.line_length
            local p = 0.0
            while p <= len + 0.001 do
              if line.can_insert_at(p) then
                if not ({skip_last} and idx == #belts and p + 0.26 > len) then
                  line.insert_at(p, {{name = "iron-plate", count = 1}})
                  if li == 1 then total_l1 = total_l1 + 1 else total_l2 = total_l2 + 1 end
                end
              end
              p = p + 0.015625
            end
          end
        end
        mark("packed_" .. total_l1 .. "_" .. total_l2)
        """
    elif mode == "feed_then_close":
        # Build 4x4 ring MINUS (0,1)->n. Instead put a feeder line into (0,0) from (-2,0) with infinity chest + loader,
        # let it back up from (0,1) around the entire loop to (0,0) for 200 ticks, then replace (-1,0) / add (0,1)n!
        # Wait: simpler: (0,1) is missing; (0,2)n dead-ends! Feed from (-3,0) -> (-2,0) -> (-1,0) -> (0,0)e -> ... -> (0,2)n.
        # Actually once backed up to (-1,0), destroy (-1,0)..(-3,0) and place (0,1)n!
        scene = f"""
        put("{belt}", 0, 0, "e")
        put("{belt}", 1, 0, "e")
        put("{belt}", 2, 0, "e")
        put("{belt}", 3, 0, "s")
        put("{belt}", 3, 1, "s")
        put("{belt}", 3, 2, "s")
        put("{belt}", 3, 3, "w")
        put("{belt}", 2, 3, "w")
        put("{belt}", 1, 3, "w")
        put("{belt}", 0, 3, "n")
        put("{belt}", 0, 2, "n")
        local b_in = put("{belt}", -1, 0, "e")
        local ld = put("loader", -2, 0.5, "e", {{type = "output", centre = true}})
        ld.update_connections()
        local ch = put("infinity-chest", -4, 0, "e")
        ch.set_infinity_container_filter(1, {{name = "iron-plate", count = 100, mode = "exactly"}})
        local t0 = game.tick
        at(t0 + 250, [[
          for _, e in ipairs(S.find_entities_filtered({{area = {{{{-5, -1}}, {{-0.1, 2}}}}}})) do e.destroy() end
          put("{belt}", 0, 1, "n")
          mark("closed")
        ]])
        """
    else:
        raise ValueError(mode)

    ticks = 400 if mode == "feed_then_close" else 200
    rec_path = out_dir / f"loop_packed_{mode}_{order}_{belt}.jsonl"
    s.scene(scene, ticks=ticks, out=rec_path, speed=40)
    rec = det.load(rec_path)

    pos_to_canon = {(x, y): idx for idx, (x, y, _d) in enumerate(pts)}
    lane_map = {}
    for j, m in enumerate(rec.lanes, start=1):
        unit, _name, tp, shape, _dr, lidx, length, _p0, ptm, _p1, spd, _z, _sp = m
        if tp != "transport-belt":
            continue
        x_tile = ptm[0] // 256
        y_tile = ptm[1] // 256
        if (x_tile, y_tile) in pos_to_canon:
            lane_map[j] = (pos_to_canon[(x_tile, y_tile)], lidx, length, spd)

    # Measure per-tick item count and per-belt deltas after closure (or from start)
    start_t = rec.marks[-1][0] + 5 if mode == "feed_then_close" and rec.marks else rec.ticks[0]
    counts = {1: set(), 2: set()}
    deltas_by_belt = {1: collections.defaultdict(collections.Counter), 2: collections.defaultdict(collections.Counter)}
    crossings_by_seam = {1: collections.Counter(), 2: collections.Counter()}
    prev_uid = {}  # uid -> (canon, lidx, pos)
    for t, d in zip(rec.ticks, rec.rows):
        if t < start_t:
            continue
        c1 = c2 = 0
        cur_uid = {}
        for j, its in d.items():
            if j not in lane_map:
                continue
            canon, lidx, _length, _spd = lane_map[j]
            if lidx == 1:
                c1 += len(its)
            else:
                c2 += len(its)
            for uid, pos, _cnt, _nid in its:
                cur_uid[uid] = (canon, lidx, pos)
                if uid in prev_uid:
                    pc, pl, pp = prev_uid[uid]
                    if pc == canon and pl == lidx:
                        deltas_by_belt[lidx][canon][pp - pos] += 1
                    elif pl == lidx:
                        crossings_by_seam[lidx][(pc, canon)] += 1
        counts[1].add(c1)
        counts[2].add(c2)
        prev_uid = cur_uid

    return {
        "mode": mode,
        "order": order,
        "belt": belt,
        "marks": rec.marks,
        "lane1_item_counts": sorted(counts[1]),
        "lane2_item_counts": sorted(counts[2]),
        "lane1_deltas": {str(k): dict(v) for k, v in sorted(deltas_by_belt[1].items())},
        "lane2_deltas": {str(k): dict(v) for k, v in sorted(deltas_by_belt[2].items())},
        "lane1_seam_crossings": {f"{a}->{b}": n for (a, b), n in sorted(crossings_by_seam[1].items())},
        "lane2_seam_crossings": {f"{a}->{b}": n for (a, b), n in sorted(crossings_by_seam[2].items())},
    }


def test_loop_saveload(s, det, out_dir: pathlib.Path) -> dict:
    """Test save & load of a loop (1 item + half-packed + fully packed) to see if cut point persists."""
    build_lua, pts = build_4x4_ring_lua("seq_0", "transport-belt", True)
    scene = f"""
    {build_lua}
    local e1 = S.find_entities_filtered({{position = {{0.5, 0.5}}, type = "transport-belt"}})[1]
    e1.get_transport_line(1).insert_at(0.5, {{name = "iron-plate", count = 1}})
    -- half-pack lane 2 (every 2nd belt gets 2 items)
    for x = 0, 3 do
      local e = S.find_entities_filtered({{position = {{x + 0.5, 0.5}}, type = "transport-belt"}})[1]
      e.get_transport_line(2).insert_at(0.25, {{name = "copper-plate", count = 1}})
      e.get_transport_line(2).insert_at(0.75, {{name = "copper-plate", count = 1}})
    end
    local t0 = game.tick
    at(t0 + 20, [[record("loop_sl_A.jsonl", 400)]])
    at(t0 + 20 + 200, [[game.server_save("loop_mid")]])
    return t0
    """
    s.lua("game.speed = 1")
    s.lua("surface(true)")
    s.lua(det.HELPERS)
    t0 = int(s.lua(scene))
    so = det.DATA / "script-output"
    s.lua("game.speed = 40")
    s.wait_tick(t0 + 20 + 200 + 30)
    saves = sorted((det.DATA / "saves").glob("*loop_mid*.zip"), key=lambda p: p.stat().st_mtime)
    time.sleep(1.0)
    mid_zip = out_dir / "loop_mid.zip"
    shutil.copyfile(saves[-1], mid_zip)
    while not (so / "loop_sl_A.jsonl.done").exists():
        time.sleep(0.2)
    s.lua("game.speed = 1")
    time.sleep(0.2)
    a_path = out_dir / "loop_sl_A.jsonl"
    a_path.unlink(missing_ok=True)
    shutil.move(str(so / "loop_sl_A.jsonl"), str(a_path))
    (so / "loop_sl_A.jsonl.done").unlink()

    # Restart server from saved state and finish recording
    s.stop()
    s.start(save=str(mid_zip))
    s.lua("game.speed = 40")
    while not (so / "loop_sl_A.jsonl.done").exists():
        time.sleep(0.2)
    s.lua("game.speed = 1")
    time.sleep(0.2)
    meta_line = a_path.read_text(encoding="utf-8").splitlines()[0]
    b_body = (so / "loop_sl_A.jsonl").read_text(encoding="utf-8")
    b_path = out_dir / "loop_sl_B.jsonl"
    b_path.write_text(meta_line + "\n" + b_body, encoding="utf-8")
    (so / "loop_sl_A.jsonl").unlink()
    (so / "loop_sl_A.jsonl.done").unlink()

    rec_a = det.load(a_path)
    rec_b = det.load(b_path)
    rows_a = {t: sorted((j, uid, pos, cnt, nid) for j, its in d.items() for uid, pos, cnt, nid in its)
              for t, d in zip(rec_a.ticks, rec_a.rows)}
    rows_b = {t: sorted((j, uid, pos, cnt, nid) for j, its in d.items() for uid, pos, cnt, nid in its)
              for t, d in zip(rec_b.ticks, rec_b.rows)}
    shared = sorted(set(rows_a) & set(rows_b))
    differ = [t for t in shared if rows_a[t] != rows_b[t]]
    return {
        "t_save": t0 + 220,
        "shared_ticks": len(shared),
        "first_shared_tick": shared[0] if shared else None,
        "last_shared_tick": shared[-1] if shared else None,
        "differ_ticks": len(differ),
        "first_differ_tick": differ[0] if differ else None,
    }


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--out", default="")
    args = ap.parse_args()

    det = common.configure_g1_det()
    out_dir = det.BASE / "loop"
    out_dir.mkdir(parents=True, exist_ok=True)
    out_json = pathlib.Path(args.out) if args.out else (det.BASE / "loop_results.json")

    s = det.Server()
    s.start(fresh=True)
    try:
        static_rings = inspect_rings(s)
        for r in static_rings:
            segs1 = [b["seg1"] for b in r["belts"]]
            segs2 = [b["seg2"] for b in r["belts"]]
            print(f"Ring {r['label']}: seg1_unique={sorted(set(segs1))} seg2_unique={sorted(set(segs2))} out_lines={set(b.get('out_lines1') for b in r['belts'])}")

        single_runs = []
        for order, cw, belt in [
            ("seq_0", True, "transport-belt"),
            ("seq_mid", True, "transport-belt"),
            ("corners_first", True, "transport-belt"),
            ("reverse", True, "transport-belt"),
            ("seq_0", False, "transport-belt"),
            ("seq_0", True, "fast-transport-belt"),
        ]:
            sr = trace_single_item_loop(s, det, out_dir, order, cw, belt)
            single_runs.append(sr)
            print(f"Single loop {order} cw={cw} {belt}: L1 trans={sr['lane1_transitions']} extra={sr['lane1_extra_steps']} anom={sr['lane1_anomalies']} | L2 extra={sr['lane2_extra_steps']}")

        packed_runs = []
        for mode, order, belt in [
            ("insert_full", "seq_0", "transport-belt"),
            ("insert_minus1", "seq_0", "transport-belt"),
            ("feed_then_close", "seq_0", "transport-belt"),
            ("insert_full", "seq_0", "fast-transport-belt"),
            ("insert_full", "seq_mid", "transport-belt"),
            ("insert_full", "reverse", "transport-belt"),
        ]:
            pr = trace_packed_loop(s, det, out_dir, mode, order, belt)
            packed_runs.append(pr)
            print(f"Packed loop {mode} {order} {belt}: L1 cnt={pr['lane1_item_counts']} L1_deltas_b0={pr['lane1_deltas'].get('0')} L1_cross_cnt={sum(pr['lane1_seam_crossings'].values())}")

        sl_res = test_loop_saveload(s, det, out_dir)
        print("Save/load loop:", sl_res)

        full = {
            "static_rings": static_rings,
            "single_item": single_runs,
            "packed": packed_runs,
            "saveload": sl_res,
        }
        out_json.write_text(json.dumps(full, indent=2), encoding="utf-8")
        print("Wrote", out_json)
    finally:
        s.stop()


if __name__ == "__main__":
    main()
