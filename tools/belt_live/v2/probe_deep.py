#!/usr/bin/env python3
"""Deep follow-up measurements for Task G1 (closed loop cut mechanics + two-tier backup/release)."""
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
import probe_loop  # noqa: E402
import probe_two_tier  # noqa: E402


def find_cut_seams(rec, pts) -> tuple[list[dict], list[dict]]:
    pos_to_canon = {(x, y): idx for idx, (x, y, _d) in enumerate(pts)}
    lane_map = {}
    for j, m in enumerate(rec.lanes, start=1):
        _u, _nm, tp, shape, _dr, lidx, length, _p0, ptm, _p1, spd, _z, _sp = m
        if tp != "transport-belt":
            continue
        lane_map[j] = (pos_to_canon.get((ptm[0] // 256, ptm[1] // 256), -1), lidx, length, spd)

    prev = None
    extras = []
    all_tr = []
    for t, d in zip(rec.ticks, rec.rows):
        hits = []
        for j, its in d.items():
            if j in lane_map and lane_map[j][1] == 1:
                for it in its:
                    hits.append((lane_map[j][0], it[1], lane_map[j][2], lane_map[j][3]))
        if len(hits) != 1:
            continue
        canon, pos, length, spd = hits[0]
        if prev is not None:
            pt, pc, pp, plen, pspd = prev
            if t == pt + 1 and pc != canon:
                entered = length - pos
                total_step = pp + entered
                rec_tr = {
                    "t": t, "from": pc, "to": canon,
                    "pos_before": pp, "pos_after": pos,
                    "len_after": length, "spd_before": pspd, "spd_after": spd,
                    "total_step": total_step, "extra": total_step != spd,
                }
                all_tr.append(rec_tr)
                if total_step != spd:
                    extras.append(rec_tr)
        prev = (t, canon, pos, length, spd)
    return extras, all_tr


def run_loop_cut_tests(s, det, out_dir: pathlib.Path) -> dict:
    res = {}

    # 1a. Initial position on belt 0: pos=4/256 vs pos=0/256 vs on belt 11 pos=128/256
    for tag, start_belt_xy, pos_expr in [
        ("start_b0_pos4", (0, 0), "4/256"),
        ("start_b0_pos0", (0, 0), "0"),
        ("start_b11_pos128", (0, 1), "128/256"),
    ]:
        build_lua, pts = probe_loop.build_4x4_ring_lua("seq_0", "transport-belt", True)
        scene = f"""
        {build_lua}
        local e = S.find_entities_filtered({{position = {{{start_belt_xy[0] + 0.5}, {start_belt_xy[1] + 0.5}}}, type = "transport-belt"}})[1]
        e.get_transport_line(1).insert_at({pos_expr}, {{name = "iron-plate", count = 1}})
        """
        rp = out_dir / f"cut_{tag}.jsonl"
        s.scene(scene, ticks=500, out=rp, speed=40)
        ex, all_tr = find_cut_seams(det.load(rp), pts)
        res[tag] = {"extra": ex, "first_5_tr": all_tr[:5]}

    # 1b. Two items across 0->1 seam: item1 on belt 0 at pos=4/256, item2 on belt 1 at pos=128/256
    build_lua, pts = probe_loop.build_4x4_ring_lua("seq_0", "transport-belt", True)
    scene_2it = f"""
    {build_lua}
    local e0 = S.find_entities_filtered({{position = {{0.5, 0.5}}, type = "transport-belt"}})[1]
    local e1 = S.find_entities_filtered({{position = {{1.5, 0.5}}, type = "transport-belt"}})[1]
    e0.get_transport_line(1).insert_at(4/256, {{name = "iron-plate", count = 1}})
    e1.get_transport_line(1).insert_at(128/256, {{name = "copper-plate", count = 1}})
    """
    rp_2it = out_dir / "cut_two_items.jsonl"
    s.scene(scene_2it, ticks=12, out=rp_2it, speed=40)
    rec2 = det.load(rp_2it)
    pos_to_canon = {(x, y): idx for idx, (x, y, _d) in enumerate(pts)}
    lmap2 = {j: (pos_to_canon[(m[8][0] // 256, m[8][1] // 256)], m[5]) for j, m in enumerate(rec2.lanes, 1) if m[5] == 1}
    two_it_ticks = []
    for t, d in zip(rec2.ticks, rec2.rows):
        row_items = []
        for j, its in d.items():
            if j in lmap2:
                for uid, pos, cnt, nid in its:
                    row_items.append((lmap2[j][0], uid, rec2.names[nid - 1], pos))
        two_it_ticks.append({"t": t, "items": sorted(row_items)})
    res["two_items_across_cut"] = two_it_ticks

    # 1c. Rebuilds / upgrades / rotation on seq_0
    for tag, mod_lua in [
        ("destroy_rebuild_b5", """
          local b5 = S.find_entities_filtered({position = {3.5, 2.5}, type = "transport-belt"})[1]
          b5.destroy()
          put("transport-belt", 3, 2, "s")
        """),
        ("destroy_rebuild_b0", """
          local b0 = S.find_entities_filtered({position = {0.5, 0.5}, type = "transport-belt"})[1]
          b0.destroy()
          put("transport-belt", 0, 0, "e")
        """),
        ("fast_replace_b5_red_then_yellow", """
          put("fast-transport-belt", 3, 2, "s", {fast_replace = true})
          put("transport-belt", 3, 2, "s", {fast_replace = true})
        """),
        ("upgrade_b5_to_red_keep", """
          put("fast-transport-belt", 3, 2, "s", {fast_replace = true})
        """),
        ("rotate_b5_4x", """
          local b5 = S.find_entities_filtered({position = {3.5, 2.5}, type = "transport-belt"})[1]
          for i = 1, 4 do b5.rotate() end
        """),
    ]:
        build_lua, pts = probe_loop.build_4x4_ring_lua("seq_0", "transport-belt", True)
        scene = f"""
        {build_lua}
        {mod_lua}
        local e0 = S.find_entities_filtered({{position = {{0.5, 0.5}}, type = "transport-belt"}})[1]
        e0.get_transport_line(1).insert_at(4/256, {{name = "iron-plate", count = 1}})
        """
        rp = out_dir / f"cut_{tag}.jsonl"
        s.scene(scene, ticks=460, out=rp, speed=40)
        rec = det.load(rp)
        ex, _ = find_cut_seams(rec, pts)
        seg_len = None
        if tag == "upgrade_b5_to_red_keep":
            seg_len = int(s.lua('return math.floor(S.find_entities_filtered({position={0.5,0.5},type="transport-belt"})[1].get_transport_line(1).total_segment_length*256+0.5)'))
        res[tag] = {"extra": ex, "seg_len": seg_len}

    # 1d. Packed loop with controlled fill: feed_then_close (800 ticks of feeding -> completely full) vs 50 items vs 49 items
    for label, count_target in [("exact_50", 50), ("exact_49", 49), ("exact_48", 48), ("exact_51_attempt", 51)]:
        build_lua, pts = probe_loop.build_4x4_ring_lua("seq_0", "transport-belt", True)
        # Walk around the ring placing items 64/256 apart starting from belt 0 pos 0
        scene = f"""
        {build_lua}
        local coords = {{
          {{0,0}}, {{1,0}}, {{2,0}}, {{3,0}}, {{3,1}}, {{3,2}},
          {{3,3}}, {{2,3}}, {{1,3}}, {{0,3}}, {{0,2}}, {{0,1}}
        }}
        local placed = 0
        local carry = 0
        for _, xy in ipairs(coords) do
          local e = S.find_entities_filtered({{position = {{xy[1] + 0.5, xy[2] + 0.5}}, type = "transport-belt"}})[1]
          local l = e.get_transport_line(1)
          local len = math.floor(l.line_length * 256 + 0.5)
          local p = carry
          while p < len and placed < {count_target} do
            if l.can_insert_at(p / 256) then
              l.insert_at(p / 256, {{name = "iron-plate", count = 1}})
              placed = placed + 1
            end
            p = p + 64
          end
          carry = p - len
        end
        mark("placed_" .. placed)
        """
        rp = out_dir / f"loop_fill_{label}.jsonl"
        s.scene(scene, ticks=200, out=rp, speed=40)
        rec = det.load(rp)
        pos_to_canon = {(x, y): idx for idx, (x, y, _d) in enumerate(pts)}
        lmap = {j: pos_to_canon[(m[8][0] // 256, m[8][1] // 256)] for j, m in enumerate(rec.lanes, 1) if m[5] == 1}
        deltas = collections.Counter()
        crosses = collections.Counter()
        prev = {}
        cnts = set()
        for t, d in zip(rec.ticks, rec.rows):
            cur = {}
            c = 0
            for j, its in d.items():
                if j not in lmap:
                    continue
                cn = lmap[j]
                c += len(its)
                for uid, pos, _cnt, _nid in its:
                    cur[uid] = (cn, pos)
                    if uid in prev:
                        pc, pp = prev[uid]
                        if pc == cn:
                            deltas[pp - pos] += 1
                        else:
                            crosses[(pc, cn)] += 1
            cnts.add(c)
            prev = cur
        res[f"fill_{label}"] = {
            "marks": rec.marks,
            "counts": sorted(cnts),
            "deltas": dict(deltas),
            "total_crossings": sum(crosses.values()),
        }

    # Natural feed_then_close until 100% backed up (900 ticks feed, then close and record 300 ticks)
    scene_nat = """
    put("transport-belt", 0, 0, "e")
    put("transport-belt", 1, 0, "e")
    put("transport-belt", 2, 0, "e")
    put("transport-belt", 3, 0, "s")
    put("transport-belt", 3, 1, "s")
    put("transport-belt", 3, 2, "s")
    put("transport-belt", 3, 3, "w")
    put("transport-belt", 2, 3, "w")
    put("transport-belt", 1, 3, "w")
    put("transport-belt", 0, 3, "n")
    put("transport-belt", 0, 2, "n")
    put("transport-belt", -1, 0, "e")
    local ld = put("loader", -2, 0.5, "e", {type = "output", centre = true})
    ld.update_connections()
    local ch = put("infinity-chest", -4, 0, "e")
    ch.set_infinity_container_filter(1, {name = "iron-plate", count = 100, mode = "exactly"})
    local t0 = game.tick
    at(t0 + 900, [[
      for _, e in ipairs(S.find_entities_filtered({area = {{-5, -1}, {-0.1, 2}}})) do e.destroy() end
      put("transport-belt", 0, 1, "n")
      mark("closed")
    ]])
    """
    rp_nat = out_dir / "loop_nat_full.jsonl"
    s.scene(scene_nat, ticks=1200, out=rp_nat, speed=40)
    rec_nat = det.load(rp_nat)
    _, pts_nat = probe_loop.build_4x4_ring_lua("seq_0", "transport-belt", True)
    pos_to_canon = {(x, y): idx for idx, (x, y, _d) in enumerate(pts_nat)}
    lmap_n = {j: (pos_to_canon[(m[8][0] // 256, m[8][1] // 256)], m[5]) for j, m in enumerate(rec_nat.lanes, 1) if m[2] == "transport-belt" and (m[8][0] // 256, m[8][1] // 256) in pos_to_canon}
    close_t = rec_nat.marks[-1][0] if rec_nat.marks else 0
    nat_stats = {1: {"cnts": set(), "deltas": collections.Counter(), "cross": 0},
                 2: {"cnts": set(), "deltas": collections.Counter(), "cross": 0}}
    prev_n = {}
    sample_after = []
    for t, d in zip(rec_nat.ticks, rec_nat.rows):
        if t < close_t + 5:
            continue
        cur_n = {}
        c1 = c2 = 0
        for j, its in d.items():
            if j not in lmap_n:
                continue
            cn, li = lmap_n[j]
            if li == 1: c1 += len(its)
            else: c2 += len(its)
            for uid, pos, _cnt, _nid in its:
                cur_n[uid] = (cn, li, pos)
                if uid in prev_n:
                    pc, pl, pp = prev_n[uid]
                    if pl == li:
                        if pc == cn:
                            nat_stats[li]["deltas"][pp - pos] += 1
                        else:
                            nat_stats[li]["cross"] += 1
        if prev_n:
            nat_stats[1]["cnts"].add(c1)
            nat_stats[2]["cnts"].add(c2)
        if not sample_after:
            # snapshot items on lane 1 at close_t+5
            sample_after = sorted((lmap_n[j][0], [p for _, p, _, _ in its]) for j, its in d.items() if j in lmap_n and lmap_n[j][1] == 1)
        prev_n = cur_n
    res["nat_full_after_close"] = {
        "L1_counts": sorted(nat_stats[1]["cnts"]),
        "L1_deltas": dict(nat_stats[1]["deltas"]),
        "L1_cross": nat_stats[1]["cross"],
        "L2_counts": sorted(nat_stats[2]["cnts"]),
        "L2_deltas": dict(nat_stats[2]["deltas"]),
        "L2_cross": nat_stats[2]["cross"],
        "L1_snapshot": sample_after,
    }

    # 1e. Save & load cut-point persistence (single item crossing cut AFTER save+load)
    build_lua, pts = probe_loop.build_4x4_ring_lua("seq_0", "transport-belt", True)
    s.lua("game.speed = 1")
    s.lua("surface(true)")
    s.lua(det.HELPERS)
    t0 = int(s.lua(f"""
    {build_lua}
    local e0 = S.find_entities_filtered({{position = {{0.5, 0.5}}, type = "transport-belt"}})[1]
    e0.get_transport_line(1).insert_at(4/256, {{name = "iron-plate", count = 1}})
    local t0 = game.tick
    at(t0 + 20, [[record("cut_sl_A.jsonl", 900)]])
    at(t0 + 20 + 200, [[game.server_save("cut_sl_mid")]])
    return t0
    """))
    so = det.DATA / "script-output"
    s.lua("game.speed = 40")
    s.wait_tick(t0 + 220 + 30)
    saves = sorted((det.DATA / "saves").glob("*cut_sl_mid*.zip"), key=lambda p: p.stat().st_mtime)
    time.sleep(1.0)
    mid_zip = out_dir / "cut_sl_mid.zip"
    shutil.copyfile(saves[-1], mid_zip)
    while not (so / "cut_sl_A.jsonl.done").exists():
        time.sleep(0.2)
    s.lua("game.speed = 1")
    time.sleep(0.2)
    a_p = out_dir / "cut_sl_A.jsonl"
    a_p.unlink(missing_ok=True)
    shutil.move(str(so / "cut_sl_A.jsonl"), str(a_p))
    (so / "cut_sl_A.jsonl.done").unlink()

    s.stop()
    s.start(save=str(mid_zip))
    s.lua("game.speed = 40")
    while not (so / "cut_sl_A.jsonl.done").exists():
        time.sleep(0.2)
    s.lua("game.speed = 1")
    time.sleep(0.2)
    meta_line = a_p.read_text(encoding="utf-8").splitlines()[0]
    b_p = out_dir / "cut_sl_B.jsonl"
    b_p.write_text(meta_line + "\n" + (so / "cut_sl_A.jsonl").read_text(encoding="utf-8"), encoding="utf-8")
    (so / "cut_sl_A.jsonl").unlink()
    (so / "cut_sl_A.jsonl.done").unlink()

    rec_a = det.load(a_p)
    rec_b = det.load(b_p)
    ex_a, _ = find_cut_seams(rec_a, pts)
    ex_b, _ = find_cut_seams(rec_b, pts)
    ra = {t: sorted((j, uid, pos) for j, its in d.items() for uid, pos, _, _ in its) for t, d in zip(rec_a.ticks, rec_a.rows)}
    rb = {t: sorted((j, uid, pos) for j, its in d.items() for uid, pos, _, _ in its) for t, d in zip(rec_b.ticks, rec_b.rows)}
    sh = sorted(set(ra) & set(rb))
    res["cut_saveload"] = {
        "shared_ticks": len(sh),
        "differ_ticks": sum(1 for t in sh if ra[t] != rb[t]),
        "extra_A": ex_a,
        "extra_B_after_load": ex_b,
    }
    return res


def run_two_tier_backup_fixed(s, det, out_dir: pathlib.Path) -> dict:
    """True full backup (500t fill -> standing) then release for two-tier pairs."""
    res = {}
    for a, b in [("yellow", "red"), ("red", "yellow"), ("yellow", "turbo"), ("turbo", "yellow"), ("blue", "turbo"), ("turbo", "blue")]:
        ba, la, sa = probe_two_tier.TIER_MAP[a]
        bb, lb, sb = probe_two_tier.TIER_MAP[b]
        scene = f"""
        local c_in = put("infinity-chest", 1, 0, "e")
        c_in.set_infinity_container_filter(1, {{name = "iron-plate", count = 100, mode = "exactly"}})
        local ld_in = put("{la}", 3, 0.5, "e", {{type = "output", centre = true}})
        ld_in.update_connections()
        run(4, 0, 5, "e", "{ba}")
        run(9, 0, 5, "e", "{bb}")
        local t0 = game.tick
        at(t0 + 500, [[
          local ld_out = put("{lb}", 15, 0.5, "e", {{type = "input", centre = true}})
          ld_out.update_connections()
          local c_out = put("infinity-chest", 16, 0, "e")
          c_out.remove_unfiltered_items = true
        ]])
        """
        rp = out_dir / f"deep_backup_{a}_to_{b}.jsonl"
        s.scene(scene, ticks=850, out=rp, speed=40)
        rec = det.load(rp)
        belts = []
        for j, m in enumerate(rec.lanes, 1):
            if m[2] == "transport-belt" and m[5] == 1:
                belts.append((round((m[8][0] - 128) / 256), j))
        belts.sort()
        mark_t = rec.marks[0][0]
        standing_deltas = collections.defaultdict(collections.Counter)
        post_deltas = collections.defaultdict(collections.Counter)
        first_move = {}
        seam_snap_standing = None
        boundary_crossings = []
        prev = {}
        for t, d in zip(rec.ticks, rec.rows):
            cur = {}
            for x, j in belts:
                for uid, pos, _, _ in d.get(j, ()):
                    cur[uid] = (x, pos)
                    if uid in prev:
                        px, pp = prev[uid]
                        if px == x:
                            dp = pp - pos
                            if mark_t - 50 <= t < mark_t:
                                standing_deltas[x][dp] += 1
                            elif t >= mark_t + 60:
                                post_deltas[x][dp] += 1
                            if t > mark_t and dp > 0 and x not in first_move:
                                first_move[x] = t - mark_t
                        elif px == 8 and x == 9 and t > mark_t and len(boundary_crossings) < 10:
                            boundary_crossings.append({"dt": t - mark_t, "before": pp, "after": pos})
            if t == mark_t - 1:
                seam_snap_standing = {
                    "x8": [p for _, p, _, _ in d.get(dict(belts)[8], ())],
                    "x9": [p for _, p, _, _ in d.get(dict(belts)[9], ())],
                }
            prev = cur
        res[f"{a}->{b}"] = {
            "standing_x8": dict(standing_deltas[8]),
            "standing_x9": dict(standing_deltas[9]),
            "seam_standing": seam_snap_standing,
            "first_move_dt": {str(x): first_move.get(x) for x in range(4, 14)},
            "post_steady_x4": dict(post_deltas[4]),
            "post_steady_x8": dict(post_deltas[8]),
            "post_steady_x9": dict(post_deltas[9]),
            "post_steady_x13": dict(post_deltas[13]),
            "first_crossings": boundary_crossings,
        }
    return res


def main():
    det = common.configure_g1_det()
    out_dir = det.BASE / "deep"
    out_dir.mkdir(parents=True, exist_ok=True)
    s = det.Server()
    s.start(fresh=True)
    try:
        loop_res = run_loop_cut_tests(s, det, out_dir)
        backup_res = run_two_tier_backup_fixed(s, det, out_dir)
        out = {"loop_deep": loop_res, "two_tier_backup_deep": backup_res}
        out_path = det.BASE / "deep_results.json"
        out_path.write_text(json.dumps(out, indent=2), encoding="utf-8")
        print("Wrote", out_path)
    finally:
        s.stop()


if __name__ == "__main__":
    main()
