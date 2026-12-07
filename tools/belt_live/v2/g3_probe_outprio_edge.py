#!/usr/bin/env python3
"""Controlled edge probes for outprio:
1. True n=1 lone items with deadend prio vs chest prio (steam-engine).
2. Clean n=2 [0, 67] vs n=3 [0, 67, ~2500] vs [0, 67, ~150] on deadend prio!
3. Test what happens when oth_f is between speed and 56 (e.g. oth_f=24..56).
"""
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


def inspect_deadend():
    p = g3_harness.G3_BASE / "probes" / "edge_lone_deadend.jsonl"
    r = det.load(p)
    T = topo.Topo(r)
    for i in range(250, 266):
        d = T.items(r.rows[i])
        print(f"lone_de i={i}: in0={[(x[0],x[1]) for x in d.get(0,[])]} alt4={d.get(4,[])[-2:]}")


def run_n2_vs_n3(s: det.Server, base: pathlib.Path):
    # Deadend prio on y=0 (holds ~20 items -> pack with 40 items in first 40 ticks, drain belt by warm=450)
    # Wait: in edge_lone_deadend, 380 ticks packed prio + left 6 items on ia, which drained by i=263.
    # So feed 30 items at t0..t0+35, warm=420 -> prio is full (20 items), ia is completely empty at warm!
    # Wait: first 20 items at t0..t0+20? With outprio=right, if ia feeds every 4t for 25 items (100 ticks), ~20 go prio!
    for label, gaps in [("n2_gap80", [0, 10]), ("n3_gap80_2500", [0, 10, 320]), ("n3_gap80_176", [0, 10, 22]), ("n2_gap160", [0, 20])]:
        feeds = "\n".join(
            f'every(600, "feed(E.ia, 1, \'iron-plate\')", t0 + {500 + g}, t0 + 3500, t0 + {500 + g})'
            for g in gaps
        )
        lua = f"""
        local belt, spl = "transport-belt", "splitter"
        run(0, -1, 10, "e", belt, "ia")
        run(0, 0, 10, "e", belt, "ib")
        local sp = put(spl, 10.5, 0, "e", {{centre = true, name = "sp"}})
        sp.splitter_output_priority = "right"
        run(11, -1, 4, "e", belt)
        run(11, 0, 4, "e", belt)
        sink(15, -1, "e", "infinity")
        local t0 = game.tick
        every(1, "feed(E.ia, 1, 'iron-plate')", t0, t0 + 60)
        {feeds}
        """
        p = s.scene(lua, 2400, base / f"edge_{label}.jsonl", warm=450)
        r = det.load(p)
        T = topo.Topo(r)
        M = model.Model(T)
        sps = predict.wire(T, M)
        sp = sps[0]
        ph = sp.out_prio
        ps, als = sp.outs[ph][0], sp.outs[1 - ph][0]
        W = T.where()
        print(f"\n=== {label}: ps_len={len(T.items(r.rows[0]).get(ps.id, []))} ===")
        ev = []
        for i in range(1, len(r.rows)):
            prev = T.items(r.rows[i - 1])
            its = prev.get(sp.ins[0][0].id, [])
            if its and its[0][0] < 8:
                uid = its[0][1]
                nxt = W[i].get(uid)
                outc = "ALT" if nxt and nxt[0] == als.id else ("PRIO" if nxt and nxt[0] == ps.id else "WAIT")
                g1 = its[1][0] - its[0][0] if len(its) > 1 else None
                ev.append((i, its[0][0], g1, len(its), [x[0] for x in its[:4]], outc, nxt[1] if nxt else None))
        for e in ev[:24]:
            print(" ", e)


def main():
    inspect_deadend()
    base = g3_harness.G3_BASE / "probes"
    s = g3_harness.server()
    if not s.alive():
        s.start(fresh=True)
    run_n2_vs_n3(s, base)


if __name__ == "__main__":
    main()
