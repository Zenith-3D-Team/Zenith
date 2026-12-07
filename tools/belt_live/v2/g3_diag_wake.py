#!/usr/bin/env python3
"""Test active-list wake-order hypotheses for (b) extra-step on diamond and net4."""
from __future__ import annotations

import pathlib
import sys

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(HERE))

import det  # noqa: E402
import g3_harness  # noqa: E402
import model  # noqa: E402
import predict  # noqa: E402
import topo  # noqa: E402


def test_wake_models(p: pathlib.Path):
    r = det.load(p)
    T = topo.Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    W = T.where()
    out_segs = {sp.outs[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
    in_segs = {sp.ins[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}

    # Build-order / unit-order initial list of splitters and segs
    sp_units = sorted(sp.unit for sp in sps)
    sp_by_unit = {sp.unit: sp for sp in sps}

    # Hypothesis 1: "other_half_nonempty" alone (EX=1 iff other_half non-empty on i-1)
    # Hypothesis 2: Active segment list (push_back on wake, remove on empty) -> compare pos(sg) vs pos(up_in)? Wait sg is empty before tick!
    # Hypothesis 3: Active splitter-side list (sp.unit, sd): active iff ANY input (or any line) on that side is non-empty!
    #   Variants of remove/wake:
    #     A) push_back on wake (both inputs were 0 -> >=1), remove when both inputs == 0
    #     B) push_back on wake (any input/output 0 -> >=1), remove when all 4 side lines == 0
    #     C) whole-splitter list: active iff any input > 0, push_back on wake, remove when all 4 ins == 0
    #     D) swap-and-pop vs list-erase (preserving order)
    #     E) push_back whenever ANY segment of dn_sp wakes vs only when side wakes
    #     F) static unit-order / coordinate-order baseline: EX = (dn_sp.unit > up_sp.unit)

    # Track per-line wake tick (last tick segment went 0 -> >0) and per-side active list
    segs_all = sorted(M.segs.keys())
    prev = T.items(r.rows[0])

    # Active lists for variants
    def init_side_active(include_outs: bool):
        lst = []
        for u in sp_units:
            sp = sp_by_unit[u]
            for sd in (0, 1):
                ins_non = any(prev.get(sp.ins[h][sd].id) for h in (0, 1) if sp.ins[h][sd])
                outs_non = include_outs and any(prev.get(sp.outs[h][sd].id) for h in (0, 1) if sp.outs[h][sd])
                if ins_non or outs_non:
                    lst.append((u, sd))
        return lst

    act_side_in = init_side_active(False)
    act_side_io = init_side_active(True)
    act_sp_in = [u for u in sp_units if any(prev.get(sp_by_unit[u].ins[h][sd].id) for h in (0, 1) for sd in (0, 1) if sp_by_unit[u].ins[h][sd])]
    last_wake_seg = {sg: (0 if prev.get(sg) else -1) for sg in segs_all}

    tot = 0
    hits = {k: 0 for k in ("always0", "other_nonempty", "unit_gt", "side_in_list", "side_io_list", "sp_in_list", "wake_oth_gt_up")}

    for i in range(1, len(r.rows)):
        cur = T.items(r.rows[i])

        # Score events BEFORE updating active lists for tick i (using state at start of tick i!)
        for u, (sg, pos) in W[i].items():
            o = W[i - 1].get(u)
            if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                seg = M.segs[sg]
                if seg.end == "split" and len(prev.get(sg, [])) == 0:
                    up_sp, up_sd, up_h = out_segs[sg]
                    dn_sp, dn_sd, dn_h = in_segs[sg]
                    exp_p = seg.length - 51 + (o[1] - seg.speed)
                    extra = (pos == exp_p - seg.speed)
                    other_seg = dn_sp.ins[1 - dn_h][dn_sd]
                    oth_non = bool(other_seg and len(prev.get(other_seg.id, [])) > 0)

                    tot += 1
                    hits["always0"] += int(not extra)
                    hits["other_nonempty"] += int(oth_non == extra)
                    hits["unit_gt"] += int((oth_non and dn_sp.unit > up_sp.unit) == extra)

                    # side_in_list: dn_side after up_side?
                    up_key = (up_sp.unit, up_sd)
                    dn_key = (dn_sp.unit, dn_sd)
                    p_si = (dn_key in act_side_in and up_key in act_side_in and act_side_in.index(dn_key) > act_side_in.index(up_key))
                    hits["side_in_list"] += int(p_si == extra)

                    p_io = (dn_key in act_side_io and up_key in act_side_io and act_side_io.index(dn_key) > act_side_io.index(up_key))
                    hits["side_io_list"] += int(p_io == extra)

                    p_sp = (oth_non and dn_sp.unit in act_sp_in and up_sp.unit in act_sp_in and act_sp_in.index(dn_sp.unit) > act_sp_in.index(up_sp.unit))
                    hits["sp_in_list"] += int(p_sp == extra)

                    up_in_seg = o[0]
                    p_wk = (oth_non and last_wake_seg[other_seg.id] > last_wake_seg[up_in_seg])
                    hits["wake_oth_gt_up"] += int(p_wk == extra)

        # Update trackers after tick i
        for sg in segs_all:
            if not prev.get(sg) and cur.get(sg):
                last_wake_seg[sg] = i
        for u in sp_units:
            sp = sp_by_unit[u]
            any_in = any(cur.get(sp.ins[h][sd].id) for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd])
            if any_in and u not in act_sp_in:
                act_sp_in.append(u)
            elif not any_in and u in act_sp_in:
                act_sp_in.remove(u)
            for sd in (0, 1):
                k = (u, sd)
                ins_non = any(cur.get(sp.ins[h][sd].id) for h in (0, 1) if sp.ins[h][sd])
                outs_non = any(cur.get(sp.outs[h][sd].id) for h in (0, 1) if sp.outs[h][sd])
                if ins_non and k not in act_side_in:
                    act_side_in.append(k)
                elif not ins_non and k in act_side_in:
                    act_side_in.remove(k)
                if (ins_non or outs_non) and k not in act_side_io:
                    act_side_io.append(k)
                elif not (ins_non or outs_non) and k in act_side_io:
                    act_side_io.remove(k)
        prev = cur

    print(f"=== {p.name} (N={tot}) ===")
    for k, v in hits.items():
        print(f"  {k:18s}: {v:3d}/{tot} ({100*v/max(1,tot):5.1f}%)")


def main():
    probes = g3_harness.G3_BASE / "probes"
    recs = g3_harness.G3_BASE / "recs"
    for p in [probes / "chain_2x2_diamond.jsonl", probes / "exp4_net_fwd.jsonl", probes / "exp4_net_fast.jsonl", recs / "net_backed.jsonl", recs / "net_sparse.jsonl"]:
        test_wake_models(p)


if __name__ == "__main__":
    main()
