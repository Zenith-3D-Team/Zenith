#!/usr/bin/env python3
"""Minimal extra-step probes:
1. 2-splitter chain with sparse feed (every 120 ticks, so mid is empty on every crossing)
   across 4 build orders (fwd, rev, sp2_first, mid_first) at warm=0.
2. net4 with warm=0 comparing fwd vs rev from tick 0.
3. 2-splitter chain in 4 directions (e, w, n, s).
"""
from __future__ import annotations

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


def inspect_chain(p: pathlib.Path, label: str):
    r = det.load(p)
    T = topo.Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    W = T.where()
    out_segs = {sp.outs[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
    in_segs = {sp.ins[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}
    events = []
    for i in range(1, len(r.rows)):
        prev = T.items(r.rows[i - 1])
        for u, (sg, pos) in W[i].items():
            o = W[i - 1].get(u)
            if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                seg = M.segs[sg]
                if seg.end == "split":
                    exp_p = seg.length - 51 + (o[1] - seg.speed)
                    extra = (pos == exp_p - seg.speed)
                    events.append((i, sg, len(prev.get(sg, [])), o[1], pos, exp_p, extra))
    ex_n = sum(1 for e in events if e[6])
    print(f"{label:24s}: crossings_into_mid={len(events):3d}, extra={ex_n:3d} -> first 10 (tick, sg, prev_n, extra): {[(e[0], e[1], e[2], e[6]) for e in events[:10]]}")


def main():
    base = g3_harness.G3_BASE / "probes"
    base.mkdir(parents=True, exist_ok=True)
    s = g3_harness.server()
    if not s.alive():
        s.start(fresh=True)

    # 1. Sparse 2-splitter chain (feed ia lane 1 every 120 ticks, and ib lane 1 at t0+60 every 120 ticks or none)
    def make_chain(order: str, feed_mode: str = "one") -> str:
        parts = {
            "in": 'run(0, -1, 5, "e", "transport-belt", "ia") run(0, 0, 5, "e", "transport-belt", "ib")',
            "sp1": 'put("splitter", 5.5, 0, "e", {centre=true, name="sp1"})',
            "mid_top": 'run(6, -1, 2, "e", "transport-belt", "m1")',
            "mid_bot": 'run(6, 0, 2, "e", "transport-belt", "m2")',
            "sp2": 'put("splitter", 8.5, 0, "e", {centre=true, name="sp2"})',
            "out": 'run(9, -1, 2, "e") run(9, 0, 2, "e") sink(11, -1, "e", "infinity") sink(11, 0, "e", "infinity")',
        }
        seq = {
            "fwd": ["in", "sp1", "mid_top", "mid_bot", "sp2", "out"],
            "rev": ["out", "sp2", "mid_bot", "mid_top", "sp1", "in"],
            "sp2_first": ["sp2", "mid_top", "mid_bot", "sp1", "in", "out"],
            "mid_first": ["mid_top", "mid_bot", "sp1", "sp2", "in", "out"],
        }[order]
        if feed_mode == "one":
            tail = 'local t0 = game.tick every(120, "feed(E.ia, 1, \'iron-plate\')", t0, t0 + 5000, t0)'
        else:
            tail = 'local t0 = game.tick every(120, "feed(E.ia, 1, \'iron-plate\')", t0, t0 + 5000, t0) every(120, "feed(E.ib, 1, \'iron-plate\')", t0 + 55, t0 + 5000, t0 + 55)'
        return "\n".join(parts[k] for k in seq) + "\n" + tail

    for order in ("fwd", "rev", "sp2_first", "mid_first"):
        p = s.scene(make_chain(order, "one"), 1800, base / f"exp3b_{order}_one.jsonl", warm=0)
        inspect_chain(p, f"chain_{order}_one")

    for order in ("fwd", "rev"):
        p = s.scene(make_chain(order, "two"), 1800, base / f"exp3b_{order}_two.jsonl", warm=0)
        inspect_chain(p, f"chain_{order}_two")

    # 2. net4 with warm=0 fwd vs rev
    def make_net(order: str) -> str:
        ins = ['run(0, %d, 4, "e", "transport-belt", "in%d")' % (y, y) for y in range(4)]
        stages_cmds = []
        stages = [[0, 2], [1], [0, 2], [1]]
        x = 4
        for rows in stages:
            sc = []
            used = set()
            for y in rows:
                sc.append(f'put("splitter", {x + 0.5}, {y + 1}, "e", {{centre = true}})')
                used.add(y); used.add(y + 1)
            for y in range(4):
                if y not in used:
                    sc.append(f'put("transport-belt", {x}, {y}, "e")')
            for y in range(4):
                sc.append(f'run({x + 1}, {y}, 2, "e", "transport-belt")')
            stages_cmds.append("\n".join(sc))
            x += 3
        sinks = [f'sink({x}, {y}, "e", "infinity")' for y in range(4)]
        cmds = (ins + stages_cmds + sinks) if order == "fwd" else (sinks + list(reversed(stages_cmds)) + ins)
        tail = """
        V.on = {1,1,1,1,1,1,1,1}
        every(1, "for k = 1, 8 do if V.on[k] == 1 and rnd('f' .. k, 100) < 8 then feed(E['in' .. math.floor((k - 1) / 2)], (k - 1) % 2 + 1, 'steam-engine') end end")
        every(90, "for k = 1, 8 do if rnd('o', 4) == 0 then V.on[k] = 1 - V.on[k] end end")
        """
        return "\n".join(cmds) + "\n" + tail

    for order in ("fwd", "rev"):
        p = s.scene(make_net(order), 2000, base / f"exp4b_net_{order}_w0.jsonl", warm=0)
        inspect_chain(p, f"net_{order}_w0")


if __name__ == "__main__":
    main()
