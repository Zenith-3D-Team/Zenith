#!/usr/bin/env python3
"""Check extra-step sequences across exp3*, exp4*, net_backed, net_sparse, and check diamond flips."""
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


def summarize(p: pathlib.Path):
    r = det.load(p)
    T = topo.Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    W = T.where()
    out_segs = {sp.outs[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
    in_segs = {sp.ins[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}
    evs = []
    for i in range(1, len(r.rows)):
        prev = T.items(r.rows[i - 1])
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
                    other_len = len(prev.get(other_seg.id, [])) if other_seg else 0
                    evs.append((i, r.ticks[i], sg, up_sp.unit, dn_sp.unit, dn_sd, other_len > 0, extra))
    print(f"{p.name:28s}: total={len(evs):3d} extra={sum(e[-1] for e in evs):2d} other_empty_ex={sum(1 for e in evs if not e[6] and e[-1])}")
    return evs


def main():
    probes = g3_harness.G3_BASE / "probes"
    recs = g3_harness.G3_BASE / "recs"
    for p in sorted(probes.glob("exp3*.jsonl")):
        summarize(p)
    for p in sorted(probes.glob("exp4*.jsonl")):
        summarize(p)
    for name in ["net_backed.jsonl", "net_sparse.jsonl"]:
        summarize(recs / name)

    # Now check diamond: between consecutive events where same (up_sp, dn_sp, dn_sd) flips EX, what happened?
    # Also check ALL 58 events with other_len > 0 in diamond: track last tick each of the 4 input segs (10,11,12,13)
    # and 4 output segs (16,17,18,19) and up_sp inputs became empty or non-empty!
    r = det.load(probes / "chain_2x2_diamond.jsonl")
    T = topo.Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    W = T.where()
    out_segs = {sp.outs[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
    in_segs = {sp.ins[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}

    last_wake = {}
    last_empty = {}
    last_cross_dn_side = {0: -1, 1: -1}
    last_cross_dn = -1
    last_cross_up = {378: -1, 379: -1}
    prev_items = T.items(r.rows[0])
    print("\n=== Diamond wake/empty vs EX (other_len > 0) ===")
    for i in range(1, len(r.rows)):
        cur_items = T.items(r.rows[i])
        for sg in range(20):
            pl = len(prev_items.get(sg, []))
            cl = len(cur_items.get(sg, []))
            if pl == 0 and cl > 0:
                last_wake[sg] = i
            elif pl > 0 and cl == 0:
                last_empty[sg] = i

        for u, (sg, pos) in W[i].items():
            o = W[i - 1].get(u)
            if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                seg = M.segs[sg]
                if seg.end == "split" and len(prev_items.get(sg, [])) == 0:
                    up_sp, up_sd, up_h = out_segs[sg]
                    dn_sp, dn_sd, dn_h = in_segs[sg]
                    exp_p = seg.length - 51 + (o[1] - seg.speed)
                    extra = (pos == exp_p - seg.speed)
                    other_seg = dn_sp.ins[1 - dn_h][dn_sd]
                    other_len = len(prev_items.get(other_seg.id, [])) if other_seg else 0
                    if other_len > 0:
                        # Which of (10..13) woke most recently before i?
                        # Also did up_sp or dn_sp cross at i?
                        dn_crossed = any(
                            W[i - 1].get(uu) and W[i - 1][uu][0] in {10, 11, 12, 13} and ss in {16, 17, 18, 19}
                            for uu, (ss, _) in W[i].items()
                        )
                        w_oth = last_wake.get(other_seg.id, -1)
                        w_10_13 = {k: last_wake.get(k, -1) for k in (10, 11, 12, 13)}
                        print(
                            f"  i={i:5d} sg={sg} up={up_sp.unit} sd={dn_sd} EX={int(extra)} "
                            f"w_oth={w_oth:5d} dn_x={int(dn_crossed)} "
                            f"last_x_dn={last_cross_dn:5d} last_x_sd={last_cross_dn_side[dn_sd]:5d} "
                            f"last_x_up={last_cross_up[up_sp.unit]:5d} | wakes={w_10_13}"
                        )
        # update crossing trackers AFTER logging events at tick i
        for u, (sg, pos) in W[i].items():
            o = W[i - 1].get(u)
            if o and o[0] != sg:
                if o[0] in {10, 11, 12, 13} and sg in {16, 17, 18, 19}:
                    last_cross_dn = i
                    _, sd, _ = in_segs[o[0]]
                    last_cross_dn_side[sd] = i
                elif o[0] in in_segs and sg in out_segs:
                    sp, _, _ = out_segs[sg]
                    if sp.unit in last_cross_up:
                        last_cross_up[sp.unit] = i
        prev_items = cur_items


if __name__ == "__main__":
    main()
