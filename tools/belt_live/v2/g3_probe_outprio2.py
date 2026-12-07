#!/usr/bin/env python3
"""Second wave of output-priority probes:
1. All 4 belt tiers (yellow, red, blue, turbo) with sp2 outprio.
2. outprio = 'left' vs 'right'.
3. Single-input pulsed prio (box_prio cleared every 40 ticks) to test dt_prio 1..10.
4. Build order variation on sp_outprio (build splitter before vs after belts, out0 before out1).
5. Check exact float positions from Lua (it.position * 256).
"""
from __future__ import annotations

import collections
import pathlib
import sys

HERE = pathlib.Path(__file__).resolve().parent
BELT_LIVE = HERE.parent
sys.path.insert(0, str(BELT_LIVE))
sys.path.insert(0, str(HERE))

import det  # noqa: E402
import g3_harness  # noqa: E402
import model  # noqa: E402
import predict  # noqa: E402
import topo  # noqa: E402


def eval_candidate(rec_path: pathlib.Path, label: str):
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
    old_ok = old_tot = 0
    new_ok = new_tot = 0
    mismatches = []

    for i in range(1, len(r.rows)):
        now = r.ticks[i]
        prev = T.items(r.rows[i - 1])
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
                    # Old rule from model.py
                    old_pred = "ALT" if (old == 0 and (g1 is None or g1 <= 64)) else "WAIT"
                    old_tot += 1
                    if old_pred == outc:
                        old_ok += 1
                    # New candidate rule
                    oth_f = in_fronts[1 - ih]
                    push = (g1 is None) or (g1 <= 64)
                    oth_push = (oth_f is not None and oth_f <= ins.speed)
                    new_pred = "ALT" if (push or oth_push) else "WAIT"
                    new_tot += 1
                    if new_pred == outc:
                        new_ok += 1
                    else:
                        mismatches.append((now, sd, ih, old, g1, oth_f, last_in[sd], last_out[sd], new_pred, outc))
                    if outc == "ALT":
                        ap.append([ata, uid])
                    else:
                        in_fronts[ih] = 0
                else:
                    nxt = gn.get(uid)
                    if nxt and nxt[0] == ins.id:
                        in_fronts[ih] = 0
        for sd, ih, oh, u in tx:
            last_in[sd] = ih
            last_out[sd] = oh

    print(
        f"{label:28s}: N={new_tot:4d} | old_rule={old_ok:4d}/{old_tot} ({100*old_ok/max(1,old_tot):5.2f}%) "
        f"| cand_rule={new_ok:4d}/{new_tot} ({100*new_ok/max(1,new_tot):5.2f}%) | miss={len(mismatches)}"
    )
    for m in mismatches[:8]:
        print("   miss:", m)


def main():
    base = g3_harness.G3_BASE / "probes"
    base.mkdir(parents=True, exist_ok=True)
    s = g3_harness.server()
    if not s.alive():
        s.start(fresh=True)

    # Check exact float positions on a splitter input/output
    res = s.lua("""
    surface(true)
    local b = run(0, 0, 5, "e", "transport-belt", "b")
    local sp = put("splitter", 5.5, 0.5, "e", {centre=true, name="sp"})
    run(6, 0, 4, "e", "transport-belt", "o")
    local l = b[1].get_transport_line(1)
    l.insert_at_back({name="iron-plate", count=1})
    return l.get_detailed_contents()[1].position * 256
    """)
    print("Check insert_at_back pos * 256:", res)

    sp2 = (BELT_LIVE / "scenes" / "sp2.lua").read_text()
    cases = [
        ("yellow_right", "{rate = 14, outprio = 'right'}", 6000),
        ("yellow_left", "{rate = 14, outprio = 'left'}", 6000),
        ("fast_right", "{belt = 'fast-transport-belt', splitter = 'fast-splitter', loader = 'fast-loader', rate = 22, outprio = 'right'}", 5000),
        ("express_right", "{belt = 'express-transport-belt', splitter = 'express-splitter', loader = 'express-loader', rate = 28, outprio = 'right'}", 5000),
        ("turbo_right", "{belt = 'turbo-transport-belt', splitter = 'turbo-splitter', loader = 'turbo-loader', rate = 35, outprio = 'right'}", 5000),
        ("yellow_one_in", "{rate = 25, inputs = 1, outprio = 'right'}", 5000),
    ]
    for name, pre, ticks in cases:
        p = s.scene(sp2, ticks, base / f"op2_{name}.jsonl", warm=500, pre="P = " + pre)
        eval_candidate(p, name)

    # Single-input pulsed prio: box_prio cleared every 25 ticks, rate=30 on ia only
    pulse_lua = """
    local belt, spl = "transport-belt", "splitter"
    run(0, -1, 10, "e", belt, "ia")
    run(0, 0, 10, "e", belt, "ib")
    local sp = put(spl, 10.5, 0, "e", {centre = true, name = "sp"})
    sp.splitter_output_priority = "right"
    run(11, -1, 4, "e", belt)
    run(11, 0, 4, "e", belt)
    sink(15, -1, "e", "infinity", nil, "box_alt")
    local _, c2 = sink(15, 0, "e", "chest", nil, "box_prio")
    c2.get_inventory(defines.inventory.chest).set_bar(2)
    every(1, "if rnd('f1', 100) < 20 then feed(E.ia, 1, 'iron-plate') end")
    every(25, "E.box_prio.get_inventory(defines.inventory.chest).clear()")
    """
    p_pulse = s.scene(pulse_lua, 5000, base / "op2_single_pulse.jsonl", warm=500)
    eval_candidate(p_pulse, "single_pulse")


if __name__ == "__main__":
    main()
