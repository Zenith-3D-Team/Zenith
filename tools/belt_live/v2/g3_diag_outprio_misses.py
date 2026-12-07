#!/usr/bin/env python3
"""Inspect every single mismatch of the outprio candidate rule across all op2_* recordings."""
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


def dump_misses(rec_path: pathlib.Path, label: str):
    r = det.load(rec_path)
    T = topo.Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    W = T.where()
    sp = sps[0]
    out_segs = {sp.outs[h][sd].id: (sd, h) for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
    in_segs = {sp.ins[h][sd].id: (sd, h) for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}
    ph, ah = sp.out_prio, 1 - sp.out_prio

    last_in = [0, 0]
    last_out = [ph, ph]
    in_init = [False, False]
    misses = []
    tot = 0

    for i in range(1, len(r.rows)):
        now = r.ticks[i]
        prev = T.items(r.rows[i - 1])
        cur = T.items(r.rows[i])
        gn = W[i]
        M.load(prev)
        tx = []
        for u, (sg, p) in gn.items():
            o = W[i - 1].get(u)
            if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                sd, oh = out_segs[sg]
                ih = in_segs[o[0]][1]
                tx.append((sd, ih, oh, u))
        for sd in (0, 1):
            ps, als = sp.outs[ph][sd], sp.outs[ah][sd]
            M.step_seg(M.segs[ps.id], now, gn)
            M.step_seg(M.segs[als.id], now, gn)
            pp = M.segs[ps.id].items
            ap = M.segs[als.id].items
            f = 1 - last_in[sd]
            in_fronts = {}
            for ih in (0, 1):
                its = prev.get(sp.ins[ih][sd].id, [])
                in_fronts[ih] = its[0][0] if its else None
            for ih in (f, 1 - f):
                ins = sp.ins[ih][sd]
                its = prev.get(ins.id, [])
                if not its or its[0][0] >= ins.speed:
                    if its:
                        in_fronts[ih] = its[0][0] - ins.speed
                    continue
                old, uid, _, _ = its[0]
                new = old - ins.speed
                atp = max(ps.length - 51 + new, pp[-1][0] + 64) if pp else ps.length - 51 + new
                ata = max(als.length - 51 + new, ap[-1][0] + 64) if ap else als.length - 51 + new
                if atp >= ps.length and ata < als.length:
                    nxt = gn.get(uid)
                    outc = "ALT" if nxt and nxt[0] == als.id else ("WAIT" if nxt and nxt[0] == ins.id else "OTHER")
                    g1 = its[1][0] - old if len(its) > 1 else None
                    oth_f = in_fronts[1 - ih]
                    oth_its = prev.get(sp.ins[1 - ih][sd].id, [])
                    oth_cur = cur.get(sp.ins[1 - ih][sd].id, [])
                    push = (g1 is None) or (g1 <= 64)
                    oth_push = (oth_f is not None and oth_f <= ins.speed)
                    pred = "ALT" if (push or oth_push) else "WAIT"
                    tot += 1
                    if pred != outc:
                        misses.append({
                            "i": i, "now": now, "sd": sd, "ih": ih, "init": in_init[sd],
                            "old": old, "g1": g1, "n_its": len(its), "its_head": [x[0] for x in its[:4]],
                            "oth_f": oth_f, "oth_prev": [x[0] for x in oth_its[:3]], "oth_cur": [x[0] for x in oth_cur[:3]],
                            "pp_tail": pp[-1][0] if pp else None, "ps_len": ps.length, "atp": atp,
                            "last_in": last_in[sd], "last_out": last_out[sd],
                            "pred": pred, "outc": outc, "cur_pos": nxt[1] if nxt else None,
                            "al_len": als.length,
                        })
                    if outc == "ALT":
                        ap.append([ata, uid])
                    else:
                        in_fronts[ih] = 0
                else:
                    nxt = gn.get(uid)
                    if nxt and nxt[0] == ps.id:
                        # item crossed to prio -> update in_fronts[ih] to next item stepped!
                        in_fronts[ih] = (its[1][0] - ins.speed) if len(its) > 1 else None
                        pp.append([atp, uid])
                    elif nxt and nxt[0] == ins.id:
                        in_fronts[ih] = 0
        for sd, ih, oh, u in tx:
            last_in[sd] = ih
            last_out[sd] = oh
            in_init[sd] = True

    print(f"=== {label}: N={tot}, misses={len(misses)} ===")
    for m in misses:
        print(" ", m)


def main():
    base = g3_harness.G3_BASE / "probes"
    for name in ["yellow_right", "yellow_left", "fast_right", "express_right", "turbo_right", "yellow_one_in"]:
        dump_misses(base / f"op2_{name}.jsonl", name)


if __name__ == "__main__":
    main()
