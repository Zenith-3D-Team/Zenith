#!/usr/bin/env python3
"""Analyze G6 whole-surface and bus-area belt/inserter census + output-priority stats."""
from __future__ import annotations

import argparse
import collections
import json
import math
import pathlib
import subprocess

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parents[2]


def main_checkout() -> pathlib.Path:
    try:
        common = subprocess.run(
            ["git", "-C", str(REPO), "rev-parse", "--path-format=absolute", "--git-common-dir"],
            capture_output=True,
            text=True,
        ).stdout.strip()
        return pathlib.Path(common).parent if common else REPO
    except OSError:
        return REPO


MAIN_REPO = main_checkout()
DEFAULT_CENSUS = MAIN_REPO / "art-src" / "belt-v2" / "G6" / "scratch-data" / "script-output" / "g6_census.json"
DEFAULT_OP = MAIN_REPO / "art-src" / "belt-v2" / "G6" / "scratch-data" / "script-output" / "g6_op_splitters.json"

DIR_VEC = {0: (0.0, -1.0), 4: (1.0, 0.0), 8: (0.0, 1.0), 12: (-1.0, 0.0)}

TIER_BY_SPEED = {
    0.03125: "yellow",   # 8 / 256
    0.0625: "red",       # 16 / 256
    0.09375: "blue",     # 24 / 256
    0.125: "turbo",      # 32 / 256
}
TIER_ORDER = ("yellow", "red", "blue", "turbo")


def tier_of(b: dict) -> str:
    spd = round(b["spd"], 6)
    return TIER_BY_SPEED.get(spd, f"other({spd})")


def expected_back_dir(b: dict) -> int:
    d = b["dir"]
    if b["t"] == "transport-belt":
        sh = b.get("shape", "straight")
        if sh == "left":
            return (d + 4) % 16
        if sh == "right":
            return (d - 4) % 16
    return d


def is_back_feed(src: dict, dst: dict) -> bool:
    if dst["t"] == "splitter":
        return src["dir"] == dst["dir"]
    if src["dir"] != expected_back_dir(dst):
        return False
    vx, vy = DIR_VEC[src["dir"]]
    dx = dst["x"] - src["x"]
    dy = dst["y"] - src["y"]
    return (dx * vx + dy * vy) > 0.25


def splitter_half_for_pos(sp: dict, x: float, y: float) -> str:
    vx, vy = DIR_VEC[sp["dir"]]
    lx, ly = vy, -vx
    dot_left = (x - sp["x"]) * lx + (y - sp["y"]) * ly
    return "left" if dot_left > 0 else "right"


def side_load_target_lane(src: dict, dst: dict, src_pos: tuple[float, float] | None = None) -> int:
    rel = (src["dir"] - dst["dir"]) % 16
    if rel == 4:
        return 1
    if rel == 12:
        return 2
    sx, sy = src_pos if src_pos else (src["x"], src["y"])
    vx, vy = DIR_VEC[dst["dir"]]
    lx, ly = vy, -vx
    dot_left = (sx - dst["x"]) * lx + (sy - dst["y"]) * ly
    return 1 if dot_left > 0 else 2


def build_piece_graph(d: dict, cut_at_speed_change: bool = False):
    by_u = {b["u"]: b for b in d["belts"]}
    pieces = {}
    for b in d["belts"]:
        u = b["u"]
        t = b["t"]
        for ln in b["lines"]:
            i = ln["i"]
            if t == "underground-belt" and b.get("ug_type") == "output" and i > 2:
                continue
            if t == "underground-belt" and b.get("ug_type") == "input" and i > 2 and not b.get("ug_partner"):
                if not ln["ins"] and not ln["outs"] and ln["seg"] == 1:
                    continue
            pid = f"{u}:{i}"
            pieces[pid] = {"pid": pid, "u": u, "i": i, "b": b, "ln": ln}

    nxt = {}
    prev = {}
    side_loads = []
    speed_cuts = []

    def link(a: str, b_pid: str) -> None:
        pa, pb = pieces[a], pieces[b_pid]
        if cut_at_speed_change and abs(pa["b"]["spd"] - pb["b"]["spd"]) > 1e-9:
            speed_cuts.append((a, b_pid))
            return
        nxt[a] = b_pid
        prev[b_pid] = a

    for b in d["belts"]:
        u = b["u"]
        t = b["t"]
        if t == "underground-belt" and b.get("ug_type") == "input":
            partner_u = b.get("ug_partner")
            if partner_u and f"{u}:3" in pieces and f"{partner_u}:1" in pieces:
                link(f"{u}:1", f"{u}:3")
                link(f"{u}:2", f"{u}:4")
                link(f"{u}:3", f"{partner_u}:1")
                link(f"{u}:4", f"{partner_u}:2")
            continue

        for ou in b["out_u"]:
            ob = by_u[ou]
            if t == "splitter":
                half = splitter_half_for_pos(b, ob["x"], ob["y"])
                out_l1, out_l2 = (5, 6) if half == "left" else (7, 8)
                vx, vy = DIR_VEC[b["dir"]]
                lx, ly = vy, -vx
                sign = 0.5 if half == "left" else -0.5
                hx, hy = b["x"] + sign * lx, b["y"] + sign * ly
                if ob["t"] == "splitter":
                    if is_back_feed(b, ob):
                        ob_half = splitter_half_for_pos(ob, hx, hy)
                        in_l1, in_l2 = (1, 2) if ob_half == "left" else (3, 4)
                        link(f"{u}:{out_l1}", f"{ou}:{in_l1}")
                        link(f"{u}:{out_l2}", f"{ou}:{in_l2}")
                    else:
                        side_loads.append({
                            "src_u": u, "dst_u": ou, "src_t": t, "dst_t": ob["t"],
                            "half": half, "dst_has_back": False,
                            "target_lane": side_load_target_lane(b, ob, (hx, hy)),
                            "x": hx, "y": hy, "src_tier": tier_of(b), "dst_tier": tier_of(ob),
                        })
                else:
                    if is_back_feed(b, ob):
                        link(f"{u}:{out_l1}", f"{ou}:1")
                        link(f"{u}:{out_l2}", f"{ou}:2")
                    else:
                        side_loads.append({
                            "src_u": u, "dst_u": ou, "src_t": t, "dst_t": ob["t"],
                            "half": half,
                            "dst_has_back": any(is_back_feed(by_u[iu], ob) for iu in ob["in_u"]),
                            "target_lane": side_load_target_lane(b, ob, (hx, hy)),
                            "x": hx, "y": hy, "src_tier": tier_of(b), "dst_tier": tier_of(ob),
                        })
            else:
                if ob["t"] == "splitter":
                    if is_back_feed(b, ob):
                        ob_half = splitter_half_for_pos(ob, b["x"], b["y"])
                        in_l1, in_l2 = (1, 2) if ob_half == "left" else (3, 4)
                        link(f"{u}:1", f"{ou}:{in_l1}")
                        link(f"{u}:2", f"{ou}:{in_l2}")
                    else:
                        side_loads.append({
                            "src_u": u, "dst_u": ou, "src_t": t, "dst_t": ob["t"],
                            "dst_has_back": False,
                            "target_lane": side_load_target_lane(b, ob),
                            "x": b["x"], "y": b["y"], "src_tier": tier_of(b), "dst_tier": tier_of(ob),
                        })
                else:
                    if is_back_feed(b, ob):
                        link(f"{u}:1", f"{ou}:1")
                        link(f"{u}:2", f"{ou}:2")
                    else:
                        side_loads.append({
                            "src_u": u, "dst_u": ou, "src_t": t, "dst_t": ob["t"],
                            "dst_has_back": any(is_back_feed(by_u[iu], ob) for iu in ob["in_u"]),
                            "target_lane": side_load_target_lane(b, ob),
                            "x": b["x"], "y": b["y"], "src_tier": tier_of(b), "dst_tier": tier_of(ob),
                        })

    visited = set()
    lines = []
    loops = []

    for pid in sorted(pieces.keys()):
        if pid in visited or pid in prev:
            continue
        seq = []
        cur = pid
        while cur is not None and cur not in visited:
            visited.add(cur)
            seq.append(cur)
            cur = nxt.get(cur)
        lines.append(seq)

    for pid in sorted(pieces.keys()):
        if pid in visited:
            continue
        seq = []
        cur = pid
        while cur is not None and cur not in visited:
            visited.add(cur)
            seq.append(cur)
            cur = nxt.get(cur)
        loops.append(seq)

    return pieces, nxt, prev, lines, loops, side_loads, speed_cuts


def quantiles(vals: list[float]) -> dict[str, float]:
    if not vals:
        return {"n": 0, "min": 0, "p50": 0, "p90": 0, "p99": 0, "max": 0, "mean": 0, "sum": 0}
    s = sorted(vals)
    n = len(s)

    def q(p: float) -> float:
        idx = min(n - 1, max(0, math.ceil(p * n) - 1))
        return s[idx]

    return {
        "n": n, "min": s[0], "p50": q(0.50), "p90": q(0.90), "p99": q(0.99),
        "max": s[-1], "mean": sum(s) / n, "sum": sum(s),
    }


def connected_networks(d: dict, side_loads: list[dict]):
    by_u = {b["u"]: b for b in d["belts"]}
    parent = {b["u"]: b["u"] for b in d["belts"]}

    def find(x: int) -> int:
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    def union(a: int, b: int) -> None:
        ra, rb = find(a), find(b)
        if ra != rb:
            parent[rb] = ra

    for b in d["belts"]:
        u = b["u"]
        for ou in b["out_u"]:
            union(u, ou)
        for iu in b["in_u"]:
            union(u, iu)
        if b.get("ug_partner"):
            union(u, b["ug_partner"])

    nets = collections.defaultdict(lambda: {"entities": set(), "splitters": set(), "side_loads": 0})
    for b in d["belts"]:
        r = find(b["u"])
        nets[r]["entities"].add(b["u"])
        if b["t"] == "splitter":
            nets[r]["splitters"].add(b["u"])
    for sl in side_loads:
        r = find(sl["src_u"])
        nets[r]["side_loads"] += 1

    adj = collections.defaultdict(set)
    for b in d["belts"]:
        u = b["u"]
        for ou in b["out_u"]:
            adj[u].add(ou)
        if b.get("ug_type") == "input" and b.get("ug_partner"):
            adj[u].add(b["ug_partner"])

    index_counter = 0
    indices = {}
    lowlink = {}
    stack = []
    on_stack = set()
    sccs = []
    for start in sorted(by_u.keys()):
        if start in indices:
            continue
        call_stack = [(start, iter(sorted(adj[start])), True)]
        while call_stack:
            v, it, entering = call_stack[-1]
            if entering:
                indices[v] = lowlink[v] = index_counter
                index_counter += 1
                stack.append(v)
                on_stack.add(v)
                call_stack[-1] = (v, it, False)
            try:
                w = next(it)
                if w not in indices:
                    call_stack.append((w, iter(sorted(adj[w])), True))
                elif w in on_stack:
                    lowlink[v] = min(lowlink[v], indices[w])
            except StopIteration:
                call_stack.pop()
                if call_stack:
                    pv = call_stack[-1][0]
                    lowlink[pv] = min(lowlink[pv], lowlink[v])
                if lowlink[v] == indices[v]:
                    comp = []
                    while True:
                        w = stack.pop()
                        on_stack.remove(w)
                        comp.append(w)
                        if w == v:
                            break
                    if len(comp) > 1 or (len(comp) == 1 and comp[0] in adj[comp[0]]):
                        sccs.append(comp)

    return find, nets, sccs


def classify_inserters(d: dict, subset_u: set[int] | None = None):
    by_tier = collections.defaultdict(lambda: collections.Counter())
    totals = collections.Counter()
    for ins in d["inserters"]:
        if subset_u is not None and ins["u"] not in subset_u:
            continue
        pu = ins.get("pt_u") or ins.get("pt_pos_u")
        du = ins.get("dt_u") or ins.get("dt_pos_u")
        if pu and du:
            cls = "both"
        elif du:
            cls = "put_only"
        elif pu:
            cls = "take_only"
        else:
            cls = "neither"
        totals[cls] += 1
        by_tier[ins["name"]][cls] += 1
    return totals, by_tier


def line_tier_label(seq: list[str], pieces: dict) -> str:
    tiers = {tier_of(pieces[pid]["b"]) for pid in seq}
    if len(tiers) == 1:
        return next(iter(tiers))
    return "mixed"


def hist_bins(vals: list[int], cuts=(1, 5, 15, 30, 60, 120)) -> dict[str, int]:
    labels = ["1", "2-5", "6-15", "16-30", "31-60", "61-120", "121+"]
    out = {k: 0 for k in labels}
    for v in vals:
        if v == 1:
            out["1"] += 1
        elif v <= 5:
            out["2-5"] += 1
        elif v <= 15:
            out["6-15"] += 1
        elif v <= 30:
            out["16-30"] += 1
        elif v <= 60:
            out["31-60"] += 1
        elif v <= 120:
            out["61-120"] += 1
        else:
            out["121+"] += 1
    return out


def hist_tile_bins(vals: list[float]) -> dict[str, int]:
    labels = ["<=1", "1-5", "5-15", "15-30", "30-60", "60-120", "120+"]
    out = {k: 0 for k in labels}
    for v in vals:
        if v <= 1.0 + 1e-6:
            out["<=1"] += 1
        elif v <= 5.0:
            out["1-5"] += 1
        elif v <= 15.0:
            out["5-15"] += 1
        elif v <= 30.0:
            out["15-30"] += 1
        elif v <= 60.0:
            out["30-60"] += 1
        elif v <= 120.0:
            out["60-120"] += 1
        else:
            out["120+"] += 1
    return out


def summarize_region(d: dict, pieces: dict, lines: list[list[str]], lines_sc: list[list[str]],
                     pieces_sc: dict, side_loads: list[dict], find_net, nets: dict,
                     label: str, pred_xy) -> dict:
    by_u = {b["u"]: b for b in d["belts"]}
    ent_in = {b["u"] for b in d["belts"] if pred_xy(b["x"], b["y"])}
    ins_in = {ins["u"] for ins in d["inserters"] if pred_xy(ins["x"], ins["y"])}

    by_type = collections.Counter(by_u[u]["t"] for u in ent_in)
    by_name = collections.Counter(by_u[u]["name"] for u in ent_in)
    by_tier = collections.Counter(tier_of(by_u[u]) for u in ent_in)
    by_type_tier = collections.Counter((by_u[u]["t"], tier_of(by_u[u])) for u in ent_in)
    shapes = collections.Counter(by_u[u].get("shape") for u in ent_in if by_u[u]["t"] == "transport-belt")
    shapes_tier = collections.Counter((tier_of(by_u[u]), by_u[u].get("shape")) for u in ent_in if by_u[u]["t"] == "transport-belt")
    ug_status = collections.Counter((by_u[u].get("ug_type"), by_u[u].get("ug_partner") is not None)
                                    for u in ent_in if by_u[u]["t"] == "underground-belt")

    sp_cfg = collections.Counter()
    sp_tier_cfg = collections.Counter()
    sp_plain = sp_in_only = sp_op_only = sp_in_op = sp_filt_only = sp_filt_in = 0
    for u in ent_in:
        b = by_u[u]
        if b["t"] != "splitter":
            continue
        ip = b.get("in_prio", "none")
        op = b.get("out_prio", "none")
        flt = b.get("filter")
        sp_cfg[(ip, op, flt is not None)] += 1
        sp_tier_cfg[(tier_of(b), ip != "none", op != "none", flt is not None)] += 1
        if flt is not None:
            if ip != "none":
                sp_filt_in += 1
            else:
                sp_filt_only += 1
        elif ip != "none" and op != "none":
            sp_in_op += 1
        elif op != "none":
            sp_op_only += 1
        elif ip != "none":
            sp_in_only += 1
        else:
            sp_plain += 1

    sl_in = [sl for sl in side_loads if sl["src_u"] in ent_in or sl["dst_u"] in ent_in]
    sl_kinds = collections.Counter((sl["src_t"], sl["dst_t"], sl["dst_has_back"]) for sl in sl_in)
    # 2-sided merges (two different side-loaders targeting the same dst_u on lanes 1 and 2)
    sl_by_dst = collections.defaultdict(set)
    for sl in sl_in:
        sl_by_dst[sl["dst_u"]].add(sl["target_lane"])
    two_sided_merges = sum(1 for lanes in sl_by_dst.values() if len(lanes) >= 2)

    pieces_in = {pid for pid, p in pieces.items() if p["u"] in ent_in}

    sl_entities = set()
    for sl in side_loads:
        sl_entities.add(sl["src_u"])
        sl_entities.add(sl["dst_u"])

    lines_touching = []
    lines_wholly_in = 0
    lines_cut = 0
    lines_cut_nonempty = 0
    lines_cut_full_est = 0
    line_piece_counts = []
    line_in_piece_counts = []
    line_tile_lens = []
    line_in_tile_lens = []
    line_tiers = collections.Counter()
    m1_lines = 0
    m1_pieces_in = 0
    m1_self_clean_lines = 0
    m1_self_clean_pieces_in = 0
    stub_lines = 0

    for seq in lines:
        in_seq = [pid for pid in seq if pieces[pid]["u"] in ent_in]
        if not in_seq:
            continue
        lines_touching.append(seq)
        line_piece_counts.append(len(seq))
        line_in_piece_counts.append(len(in_seq))
        tlen = sum(pieces[pid]["ln"]["len"] for pid in seq)
        itlen = sum(pieces[pid]["ln"]["len"] for pid in in_seq)
        line_tile_lens.append(tlen)
        line_in_tile_lens.append(itlen)
        line_tiers[line_tier_label(seq, pieces)] += 1
        if len(seq) == 1 and pieces[seq[0]]["b"]["t"] == "splitter":
            stub_lines += 1

        if len(in_seq) == len(seq):
            lines_wholly_in += 1
        else:
            lines_cut += 1
            total_cnt = sum(pieces[pid]["ln"]["cnt"] for pid in seq)
            if total_cnt > 0:
                lines_cut_nonempty += 1
            if tlen > 0 and total_cnt / tlen >= 3.5:
                lines_cut_full_est += 1

        net_id = find_net(pieces[seq[0]]["u"])
        net = nets[net_id]
        if len(net["splitters"]) == 0 and net["side_loads"] == 0:
            m1_lines += 1
            m1_pieces_in += len(in_seq)

        has_sp = any(pieces[pid]["b"]["t"] == "splitter" for pid in seq)
        has_sl = any(pieces[pid]["u"] in sl_entities for pid in seq)
        if not has_sp and not has_sl:
            m1_self_clean_lines += 1
            m1_self_clean_pieces_in += len(in_seq)

    # Speed-cut sub-lines touching region
    sc_touching = []
    sc_piece_counts = []
    sc_tile_lens = []
    sc_tiers = collections.Counter()
    for seq in lines_sc:
        in_seq = [pid for pid in seq if pieces_sc[pid]["u"] in ent_in]
        if not in_seq:
            continue
        sc_touching.append(seq)
        sc_piece_counts.append(len(seq))
        sc_tile_lens.append(sum(pieces_sc[pid]["ln"]["len"] for pid in seq))
        sc_tiers[tier_of(pieces_sc[seq[0]]["b"])] += 1

    # Connected networks touching region
    nets_touching = {find_net(u) for u in ent_in}
    m1_nets = sum(1 for nid in nets_touching if len(nets[nid]["splitters"]) == 0 and nets[nid]["side_loads"] == 0)

    ins_totals, ins_by_tier = classify_inserters(d, ins_in)

    return {
        "label": label,
        "entities": len(ent_in),
        "by_type": dict(by_type),
        "by_name": dict(by_name),
        "by_tier": dict(by_tier),
        "by_type_tier": {f"{k[0]}:{k[1]}": v for k, v in by_type_tier.items()},
        "belt_shapes": dict(shapes),
        "belt_shapes_tier": {f"{k[0]}:{k[1]}": v for k, v in shapes_tier.items()},
        "ug_status": {f"{k[0]}:{k[1]}": v for k, v in ug_status.items()},
        "pieces_in": len(pieces_in),
        "lines_touching": len(lines_touching),
        "lines_wholly_in": lines_wholly_in,
        "lines_cut": lines_cut,
        "lines_cut_nonempty": lines_cut_nonempty,
        "lines_cut_full_est": lines_cut_full_est,
        "stub_splitter_lines": stub_lines,
        "line_tiers": dict(line_tiers),
        "line_pieces_q": quantiles(line_piece_counts),
        "line_in_pieces_q": quantiles(line_in_piece_counts),
        "line_tiles_q": quantiles(line_tile_lens),
        "line_in_tiles_q": quantiles(line_in_tile_lens),
        "line_pieces_hist": hist_bins(line_piece_counts),
        "line_tiles_hist": hist_tile_bins(line_tile_lens),
        "sc_lines_touching": len(sc_touching),
        "sc_tiers": dict(sc_tiers),
        "sc_pieces_q": quantiles(sc_piece_counts),
        "sc_tiles_q": quantiles(sc_tile_lens),
        "sc_pieces_hist": hist_bins(sc_piece_counts),
        "splitters": by_type["splitter"],
        "splitter_sides": by_type["splitter"] * 2,
        "sp_plain": sp_plain,
        "sp_in_only": sp_in_only,
        "sp_op_only": sp_op_only,
        "sp_in_op": sp_in_op,
        "sp_filt_only": sp_filt_only,
        "sp_filt_in": sp_filt_in,
        "sp_op_unfilt": sp_op_only + sp_in_op,
        "sp_filt": sp_filt_only + sp_filt_in,
        "sp_cfg": {str(k): v for k, v in sp_cfg.items()},
        "side_loads_touching": len(sl_in),
        "side_load_kinds": {f"{k[0]}->{k[1]}(back={k[2]})": v for k, v in sl_kinds.items()},
        "two_sided_merges": two_sided_merges,
        "networks_touching": len(nets_touching),
        "m1_networks": m1_nets,
        "m1_lines": m1_lines,
        "m1_pieces_in": m1_pieces_in,
        "m1_self_clean_lines": m1_self_clean_lines,
        "m1_self_clean_pieces_in": m1_self_clean_pieces_in,
        "inserters": len(ins_in),
        "ins_totals": dict(ins_totals),
        "ins_by_tier": {k: dict(v) for k, v in ins_by_tier.items()},
    }


def analyze_op(op_data: dict, d: dict) -> dict:
    ticks = op_data["ticks_run"]
    regions = {
        "whole_nauvis": lambda x, y: True,
        "bus_stand_r128": lambda x, y: max(abs(x - (-62.0)), abs(y - (-26.0))) <= 128.0,
        "bus_splitters_r128": lambda x, y: max(abs(x - (-90.0)), abs(y - (-18.0))) <= 128.0,
        "bus_union_r128": lambda x, y: max(abs(x - (-62.0)), abs(y - (-26.0))) <= 128.0 or max(abs(x - (-90.0)), abs(y - (-18.0))) <= 128.0,
        "hood_62_26_r64": lambda x, y: max(abs(x - (-62.0)), abs(y - (-26.0))) <= 64.0,
        "hood_90_18_r64": lambda x, y: max(abs(x - (-90.0)), abs(y - (-18.0))) <= 64.0,
    }
    out = {"ticks_run": ticks, "start_tick": op_data["start_tick"], "end_tick": op_data["end_tick"], "regions": {}, "splitters": []}

    for sp in op_data["splitters"]:
        s1, s2 = sp["sides"][0], sp["sides"][1]
        sp_entry = {
            "u": sp["u"],
            "name": sp["name"],
            "x": sp["x"],
            "y": sp["y"],
            "dir": sp["dir"],
            "in_prio": sp["in_prio"],
            "out_prio": sp["out_prio"],
            "has_filter": sp["has_filter"],
            "filter": sp.get("filter"),
            "in_bus_stand_r128": regions["bus_stand_r128"](sp["x"], sp["y"]),
            "in_bus_splitters_r128": regions["bus_splitters_r128"](sp["x"], sp["y"]),
            "in_bus_union_r128": regions["bus_union_r128"](sp["x"], sp["y"]),
            "in_hood_62_r64": regions["hood_62_26_r64"](sp["x"], sp["y"]),
            "in_hood_90_r64": regions["hood_90_18_r64"](sp["x"], sp["y"]),
            "sides": [],
        }
        for idx, sd in enumerate(sp["sides"], 1):
            tot_c = sd["cross_prio"] + sd["cross_other"]
            sp_entry["sides"].append({
                "side": idx,
                "ticks_prio_cannot_insert": sd["ticks_prio_cannot_insert"],
                "ticks_prio_blocked": sd["ticks_prio_blocked"],
                "ticks_prio_full_all_tick": sd["ticks_prio_full_all_tick"],
                "ticks_input_present": sd["ticks_input_present"],
                "ticks_input_waiting_while_prio_full": sd["ticks_input_waiting_while_prio_full"],
                "cross_prio": sd["cross_prio"],
                "cross_other": sd["cross_other"],
                "cross_total": tot_c,
                "cross_untracked_prio": sd["cross_untracked_prio"],
                "cross_untracked_other": sd["cross_untracked_other"],
                "pct_ticks_cni": 100.0 * sd["ticks_prio_cannot_insert"] / ticks,
                "pct_ticks_blocked": 100.0 * sd["ticks_prio_blocked"] / ticks,
                "pct_ticks_full_both": 100.0 * sd["ticks_prio_full_all_tick"] / ticks,
                "pct_cross_spill": (100.0 * sd["cross_other"] / tot_c) if tot_c else 0.0,
            })
        out["splitters"].append(sp_entry)

    for rname, pred in regions.items():
        for filt_mode, filt_pred in (("unfiltered", lambda sp: not sp["has_filter"]), ("filtered", lambda sp: sp["has_filter"]), ("all", lambda sp: True)):
            sub = [sp for sp in out["splitters"] if pred(sp["x"], sp["y"]) and filt_pred(sp)]
            sides = [sd for sp in sub for sd in sp["sides"]]
            n_sides = len(sides)
            tot_ticks = n_sides * ticks
            sum_cni = sum(s["ticks_prio_cannot_insert"] for s in sides)
            sum_blk = sum(s["ticks_prio_blocked"] for s in sides)
            sum_fb = sum(s["ticks_prio_full_all_tick"] for s in sides)
            sum_in = sum(s["ticks_input_present"] for s in sides)
            sum_wait = sum(s["ticks_input_waiting_while_prio_full"] for s in sides)
            sum_cp = sum(s["cross_prio"] for s in sides)
            sum_co = sum(s["cross_other"] for s in sides)
            sum_ct = sum_cp + sum_co
            active_sides = sum(1 for s in sides if s["cross_total"] > 0 or s["ticks_input_present"] > 0)
            spilling_sides = sum(1 for s in sides if s["cross_other"] > 0)
            out["regions"][f"{rname}:{filt_mode}"] = {
                "splitters": len(sub),
                "sides": n_sides,
                "active_sides": active_sides,
                "spilling_sides": spilling_sides,
                "pct_ticks_cni": (100.0 * sum_cni / tot_ticks) if tot_ticks else 0.0,
                "pct_ticks_blocked": (100.0 * sum_blk / tot_ticks) if tot_ticks else 0.0,
                "pct_ticks_full_both": (100.0 * sum_fb / tot_ticks) if tot_ticks else 0.0,
                "pct_input_ticks_prio_cni": (100.0 * sum_wait / sum_in) if sum_in else 0.0,
                "cross_prio": sum_cp,
                "cross_other": sum_co,
                "cross_total": sum_ct,
                "pct_cross_spill": (100.0 * sum_co / sum_ct) if sum_ct else 0.0,
            }
    return out


def print_human_summary(result: dict) -> None:
    print(f"Tick: {result['tick']} | Surface: {result['surface']} | Pure belt loops: {result['pure_belt_loops']}")
    print(f"SCC feedback cycles: {result['scc_feedback_cycles']}")
    print(f"Speed-change lane cuts: {result['speed_cuts_lane']} -> {result['speed_cut_types']}")
    print("\n=== REGIONS ===")
    for k, r in result["regions"].items():
        print(
            f"{k:20s}: ents={r['entities']:5d} pieces={r['pieces_in']:5d} "
            f"lines={r['lines_touching']:4d} (cut={r['lines_cut']:3d}, cut_nonempty={r['lines_cut_nonempty']:3d}, sc_lines={r['sc_lines_touching']:4d}) "
            f"sp={r['splitters']:3d} (op_unfilt={r['sp_op_unfilt']:2d}, filt={r['sp_filt']:1d}) sl={r['side_loads_touching']:3d} "
            f"M1_net_lines={r['m1_lines']:3d} ({100*r['m1_lines']/max(1,r['lines_touching']):4.1f}%) "
            f"M1_self_lines={r['m1_self_clean_lines']:4d} ({100*r['m1_self_clean_lines']/max(1,r['lines_touching']):4.1f}%)"
        )
    if "op_monitor" in result:
        op = result["op_monitor"]
        print(f"\n=== OP MONITOR ({op['ticks_run']} ticks: {op['start_tick']}..{op['end_tick']}) ===")
        for k, v in op["regions"].items():
            if v["splitters"] == 0:
                continue
            print(
                f"  {k:32s} sp={v['splitters']:2d} sides={v['sides']:2d} active={v['active_sides']:2d} "
                f"spill_sides={v['spilling_sides']:2d} blk={v['pct_ticks_blocked']:5.1f}% "
                f"cni={v['pct_ticks_cni']:5.1f}% wait/in={v['pct_input_ticks_prio_cni']:5.1f}% "
                f"cross={v['cross_prio']:6d}/{v['cross_other']:6d} (spill={v['pct_cross_spill']:5.1f}%)"
            )
        print("\n=== PER-SPLITTER OP DETAILS ===")
        for sp in op["splitters"]:
            tag = "FILT" if sp["has_filter"] else "UNFILT"
            bus_flag = "bus128" if sp["in_bus_stand_r128"] else ("spl128" if sp["in_bus_splitters_r128"] else "outside")
            for sd in sp["sides"]:
                print(
                    f"  u={sp['u']:7d} ({sp['x']:6.1f},{sp['y']:6.1f}) {sp['name']:16s} {tag:6s} {bus_flag:7s} "
                    f"in={sp['in_prio']:4s} out={sp['out_prio']:5s} flt={str(sp['filter']):18s} s{sd['side']} "
                    f"blk={sd['pct_ticks_blocked']:5.1f}% cni={sd['pct_ticks_cni']:5.1f}% fb={sd['pct_ticks_full_both']:5.1f}% "
                    f"cross={sd['cross_prio']:6d}/{sd['cross_other']:6d} (spill={sd['pct_cross_spill']:5.1f}%) "
                    f"untrk={sd['cross_untracked_prio']}/{sd['cross_untracked_other']}"
                )


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--census", type=pathlib.Path, default=DEFAULT_CENSUS)
    ap.add_argument("--op", type=pathlib.Path, default=DEFAULT_OP)
    ap.add_argument("--json-out", type=pathlib.Path, default=None)
    ap.add_argument("--summary", action="store_true")
    args = ap.parse_args()

    d = json.loads(args.census.read_text(encoding="utf-8"))
    pieces, nxt, prev, lines, loops, side_loads, _ = build_piece_graph(d, cut_at_speed_change=False)
    pieces_sc, _, _, lines_sc, loops_sc, _, speed_cuts = build_piece_graph(d, cut_at_speed_change=True)
    find_net, nets, sccs = connected_networks(d, side_loads)

    regions = [
        ("whole_nauvis", lambda x, y: True),
        ("bus_stand_r128", lambda x, y: max(abs(x - (-62.0)), abs(y - (-26.0))) <= 128.0),
        ("bus_splitters_r128", lambda x, y: max(abs(x - (-90.0)), abs(y - (-18.0))) <= 128.0),
        ("bus_union_r128", lambda x, y: max(abs(x - (-62.0)), abs(y - (-26.0))) <= 128.0 or max(abs(x - (-90.0)), abs(y - (-18.0))) <= 128.0),
        ("bus_stand_r160", lambda x, y: max(abs(x - (-62.0)), abs(y - (-26.0))) <= 160.0),
        ("hood_62_26_r64", lambda x, y: max(abs(x - (-62.0)), abs(y - (-26.0))) <= 64.0),
        ("hood_62_26_r32", lambda x, y: max(abs(x - (-62.0)), abs(y - (-26.0))) <= 32.0),
        ("hood_90_18_r64", lambda x, y: max(abs(x - (-90.0)), abs(y - (-18.0))) <= 64.0),
        ("hood_90_18_r32", lambda x, y: max(abs(x - (-90.0)), abs(y - (-18.0))) <= 32.0),
    ]

    reg_summaries = {}
    for label, pred in regions:
        reg_summaries[label] = summarize_region(
            d, pieces, lines, lines_sc, pieces_sc, side_loads, find_net, nets, label, pred
        )

    by_u = {b["u"]: b for b in d["belts"]}
    scc_info = []
    for comp in sccs:
        xs = [by_u[u]["x"] for u in comp]
        ys = [by_u[u]["y"] for u in comp]
        scc_info.append({
            "entities": len(comp),
            "splitters": sum(1 for u in comp if by_u[u]["t"] == "splitter"),
            "bbox": [min(xs), min(ys), max(xs), max(ys)],
        })

    sc_types = collections.Counter()
    for a, b_pid in speed_cuts:
        pa, pb = pieces_sc[a]["b"], pieces_sc[b_pid]["b"]
        sc_types[f"{pa['t']}:{tier_of(pa)}->{pb['t']}:{tier_of(pb)}"] += 1

    result = {
        "tick": d["tick"],
        "surface": d["surface"],
        "active_mods": d["active_mods"],
        "pure_belt_loops": len(loops),
        "scc_feedback_cycles": scc_info,
        "speed_cuts_lane": len(speed_cuts),
        "speed_cut_types": dict(sc_types),
        "regions": reg_summaries,
    }

    if args.op and args.op.is_file():
        op_data = json.loads(args.op.read_text(encoding="utf-8"))
        result["op_monitor"] = analyze_op(op_data, d)

    if args.summary:
        print_human_summary(result)
    else:
        print(json.dumps(result, indent=2))
    if args.json_out:
        args.json_out.write_text(json.dumps(result, indent=2), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
