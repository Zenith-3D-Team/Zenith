#!/usr/bin/env python3
"""Inspect transitions between extra=0 streaks and extra=1 streaks in chain_2x2_diamond."""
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


def main():
    p = g3_harness.G3_BASE / "probes" / "chain_2x2_diamond.jsonl"
    r = det.load(p)
    T = topo.Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    W = T.where()
    out_segs = {sp.outs[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
    in_segs = {sp.ins[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}

    # Find ALL empty crossings, AND check whenever ANY segment became empty or non-empty!
    all_segs = sorted(M.segs.keys())
    # Note in diamond: segs 0..7 are inputs to 378/379; 8,9,14,15 are direct sinks; 10,11,12,13 are mid -> 389; 16,17,18,19 are outs of 389
    print("Segs summary:")
    for sg in all_segs:
        seg = M.segs[sg]
        print(f"  sg={sg:2d} len={seg.length} end={seg.end}")

    events = []
    # Also track whenever any seg in 10..13 or 16..19 transitions empty<->nonempty, or when any splitter had all outputs/inputs empty
    state_changes = []
    prev_empty = None
    for i in range(1, len(r.rows)):
        prev = T.items(r.rows[i - 1])
        cur = T.items(r.rows[i])
        cur_empty = {sg: (len(cur.get(sg, [])) == 0) for sg in all_segs}
        if prev_empty is None:
            prev_empty = {sg: (len(prev.get(sg, [])) == 0) for sg in all_segs}
        for sg in range(10, 20):
            if prev_empty[sg] != cur_empty[sg]:
                state_changes.append((i, sg, "EMPTY" if cur_empty[sg] else "WAKE"))
        prev_empty = cur_empty

        for u, (sg, pos) in W[i].items():
            o = W[i - 1].get(u)
            if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                seg = M.segs[sg]
                if seg.end == "split" and len(prev.get(sg, [])) == 0:
                    up_sp, up_sd, up_h = out_segs[sg]
                    dn_sp, dn_sd, dn_h = in_segs[sg]
                    exp_p = seg.length - 51 + (o[1] - seg.speed)
                    extra = (pos == exp_p - seg.speed)
                    events.append((i, sg, up_sp.unit, dn_sd, extra, [len(prev.get(s, [])) for s in range(20)]))

    print("\nALL 70 events:")
    for idx, (i, sg, up_c, dn_sd, extra, lens) in enumerate(events):
        # Print any sg 16..19 (outs of 389) empty/wake since prev event, or any all-ins-empty
        prev_i = events[idx - 1][0] if idx > 0 else 0
        # Check if 389 outs or ins went empty in [prev_i, i]
        outs_empty_ticks = []
        sp_ins_empty_ticks = []
        up_empty_ticks = []
        for k in range(max(1, prev_i), i):
            d = T.items(r.rows[k])
            if all(len(d.get(s, [])) == 0 for s in (16, 17, 18, 19)):
                outs_empty_ticks.append(k)
            if all(len(d.get(s, [])) == 0 for s in (10, 11, 12, 13)):
                sp_ins_empty_ticks.append(k)
            if all(len(d.get(s, [])) == 0 for s in range(0, 4)):
                up_empty_ticks.append(("378in", k))
            if all(len(d.get(s, [])) == 0 for s in range(4, 8)):
                up_empty_ticks.append(("379in", k))
        # Also check if 389 outs became empty on tick i-1 vs nonempty
        print(
            f"  #{idx:2d} i={i:5d} sg={sg} up={up_c} sd={dn_sd} EX={int(extra)} "
            f"| 389in={lens[10:14]} 389out={lens[16:20]} "
            f"| all_389out_emp={len(outs_empty_ticks)} all_389in_emp={len(sp_ins_empty_ticks)}"
        )


if __name__ == "__main__":
    main()
