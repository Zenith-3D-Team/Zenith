#!/usr/bin/env python3
"""Diagnostic for extra-step (b) in chain_2x2_diamond and exp4_net_fwd."""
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


def analyze_diamond(p: pathlib.Path):
    r = det.load(p)
    T = topo.Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    W = T.where()
    out_segs = {sp.outs[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
    in_segs = {sp.ins[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}

    print(f"=== {p.name}: rows={len(r.rows)}, splitters={[sp.unit for sp in sps]} ===")
    for sp in sps:
        ins = [(h, sd, sp.ins[h][sd].id if sp.ins[h][sd] else None) for h in (0, 1) for sd in (0, 1)]
        outs = [(h, sd, sp.outs[h][sd].id if sp.outs[h][sd] else None) for h in (0, 1) for sd in (0, 1)]
        print(f"  sp@{sp.unit}: ins={ins} outs={outs}")

    # Track when downstream splitter segments last had items or had an item move/cross
    events = []
    last_nonempty_other_half = {}
    last_sp_move = {}
    last_up_move = {}

    for i in range(1, len(r.rows)):
        prev = T.items(r.rows[i - 1])
        cur = T.items(r.rows[i])
        t = r.ticks[i]

        # Record any segment movement on down_sp or up_sp
        for sg, (sp, sd, h) in in_segs.items():
            if prev.get(sg, []) != cur.get(sg, []):
                last_sp_move[(sp.unit, h, sd)] = i
                last_sp_move[sp.unit] = i
        for sg, (sp, sd, h) in out_segs.items():
            if prev.get(sg, []) != cur.get(sg, []):
                last_up_move[(sp.unit, h, sd)] = i
                last_up_move[sp.unit] = i

        for u, (sg, pos) in W[i].items():
            o = W[i - 1].get(u)
            if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                seg = M.segs[sg]
                if seg.end == "split" and len(prev.get(sg, [])) == 0:
                    up_sp, up_sd, up_h = out_segs[sg]
                    dn_sp, dn_sd, dn_h = in_segs[sg]
                    exp_p = seg.length - 51 + (o[1] - seg.speed)
                    extra = (pos == exp_p - seg.speed)
                    other_h = 1 - dn_h
                    other_seg = dn_sp.ins[other_h][dn_sd]
                    other_prev_len = len(prev.get(other_seg.id, [])) if other_seg else -1
                    other_cur_len = len(cur.get(other_seg.id, [])) if other_seg else -1
                    other_side_seg = dn_sp.ins[dn_h][1 - dn_sd]
                    other_side_len = len(prev.get(other_side_seg.id, [])) if other_side_seg else -1
                    # Also check all 4 input segs and 4 output segs of dn_sp on i-1
                    dn_in_counts = tuple(len(prev.get(dn_sp.ins[hh][ss].id, [])) for hh in (0, 1) for ss in (0, 1))
                    dn_out_counts = tuple(len(prev.get(dn_sp.outs[hh][ss].id, [])) for hh in (0, 1) for ss in (0, 1))
                    events.append({
                        "i": i, "t": t, "sg": sg, "extra": extra,
                        "up_c": up_sp.unit, "up_h": up_h, "up_sd": up_sd,
                        "dn_c": dn_sp.unit, "dn_h": dn_h, "dn_sd": dn_sd,
                        "dn_in_counts": dn_in_counts,
                        "dn_out_counts": dn_out_counts,
                        "other_prev_len": other_prev_len,
                        "other_cur_len": other_cur_len,
                        "other_side_len": other_side_len,
                        "old_pos": o[1], "new_pos": pos,
                    })

    print(f"Total empty crossings into splitters: {len(events)}, extra={sum(e['extra'] for e in events)}")
    # Print cross-tabulations
    from collections import Counter
    for key in ["sg", "up_c", "dn_sd", "dn_h"]:
        c = Counter((e[key], e["extra"]) for e in events)
        print(f"  by {key}: {dict(sorted(c.items()))}")

    # Check if dn_sp was COMPLETELY empty (all 4 inputs and 4 outputs empty? or same side empty?) on i-1!
    c_all_in = Counter((sum(e["dn_in_counts"]) == 0, e["extra"]) for e in events)
    c_same_sd_in = Counter((e["other_prev_len"] == 0, e["extra"]) for e in events)
    c_all_io = Counter((sum(e["dn_in_counts"]) == 0 and sum(e["dn_out_counts"]) == 0, e["extra"]) for e in events)
    print(f"  dn all 4 ins empty on i-1: {dict(sorted(c_all_in.items()))}")
    print(f"  dn same-side other-half empty on i-1: {dict(sorted(c_same_sd_in.items()))}")
    print(f"  dn all 4 ins + 4 outs empty on i-1: {dict(sorted(c_all_io.items()))}")

    # Print first 35 events in full detail
    print("\nFirst 35 events:")
    for e in events[:35]:
        print(
            f"  i={e['i']:5d} t={e['t']:5d} sg={e['sg']:2d} up={e['up_c']}h{e['up_h']}sd{e['up_sd']} "
            f"-> dn={e['dn_c']}h{e['dn_h']}sd{e['dn_sd']} dn_in={e['dn_in_counts']} dn_out={e['dn_out_counts']} "
            f"old={e['old_pos']} extra={int(e['extra'])}"
        )


def main():
    base = g3_harness.G3_BASE / "probes"
    analyze_diamond(base / "chain_2x2_diamond.jsonl")
    print("\n" + "=" * 70 + "\n")
    analyze_diamond(base / "exp4_net_fwd.jsonl")


if __name__ == "__main__":
    main()
