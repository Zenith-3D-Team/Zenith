#!/usr/bin/env python3
"""Check per-sg / per-pair / wake-event correlations for extra-step (b)."""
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


def inspect_transitions(p: pathlib.Path):
    r = det.load(p)
    T = topo.Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    W = T.where()
    out_segs = {sp.outs[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
    in_segs = {sp.ins[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}

    events = []
    # Also track per-seg and per-splitter idle gaps (when all 4 ins empty, all 4 outs empty, side ins empty, side outs empty)
    # Wait: also track when a splitter had ZERO items move / cross!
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
                    events.append((i, sg, up_sp.unit, dn_sp.unit, dn_sd, dn_h, other_len > 0, extra))

    print(f"=== {p.name}: total empty split crossings={len(events)}, extra={sum(e[-1] for e in events)} ===")
    # Group by (dn_sp, dn_sd) and print timeline of EX!
    by_side = {}
    for e in events:
        by_side.setdefault((e[3], e[4]), []).append(e)
    for k, evs in sorted(by_side.items()):
        seq = "".join(str(int(e[-1])) if e[6] else "x" for e in evs)  # x = other_half empty
        by_up = {}
        for e in evs:
            if e[6]:
                by_up.setdefault(e[2], []).append(int(e[-1]))
        print(f"  dn={k}: ({len(evs)} evs) seq={seq} | by_up={by_up}")

    # Wait! Also check chain_2free: how many times did sp2 inputs/outputs go empty, and was other_len > 0?
    # Print any event where other_len > 0 in chain_2free / 3free if passed


def main():
    base = g3_harness.G3_BASE / "probes"
    for name in ["chain_2free.jsonl", "chain_2back.jsonl", "chain_3free.jsonl", "chain_2x2_diamond.jsonl", "exp4_net_fwd.jsonl"]:
        inspect_transitions(base / name)


if __name__ == "__main__":
    main()
