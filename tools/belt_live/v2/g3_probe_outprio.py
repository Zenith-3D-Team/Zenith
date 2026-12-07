#!/usr/bin/env python3
"""Controlled probe scenes for output-priority splitter when priority output is full."""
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


SCENE_TEMPLATE = """
local belt, spl = P.belt or "transport-belt", P.splitter or "splitter"
run(0, -1, 10, "e", belt, "ia")
run(0, 0, 10, "e", belt, "ib")
local sp = put(spl, 10.5, 0, "e", {{centre = true, name = "sp"}})
sp.splitter_output_priority = P.outprio or "right"
if P.inprio then sp.splitter_input_priority = P.inprio end
run(11, -1, 4, "e", belt)
run(11, 0, 4, "e", belt)
-- Fill priority output (right = y=0) with a dead end or blocked chest; drain alt (left = y=-1) to infinity
if P.prio_deadend then
  -- no sink on y=0, just dead end so it packs completely full
else
  local _, c2 = sink(15, 0, "e", "chest", P.loader, "box_prio")
  c2.get_inventory(defines.inventory.chest).set_bar(2)
end
sink(15, -1, "e", "infinity", P.loader, "box_alt")
{extra_lua}
"""


def analyze_simple(rec_path: pathlib.Path, label: str):
    r = det.load(rec_path)
    T = topo.Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    W = T.where()
    sp = sps[0]
    ph = sp.out_prio
    ah = 1 - ph
    out_segs = {sp.outs[h][sd].id: (sd, h) for h in (0, 1) for sd in (0, 1)}
    in_segs = {sp.ins[h][sd].id: (sd, h) for h in (0, 1) for sd in (0, 1)}

    print(f"\n=== {label} ({rec_path.name}, ticks={len(r.ticks)}) ===")
    arrivals = {}  # (sd, in_h, uid) -> tick arrived at pos < speed
    waits = []
    for i in range(1, len(r.rows)):
        now = r.ticks[i]
        prev_items = T.items(r.rows[i - 1])
        M.load(prev_items)
        gn = W[i]
        for sd in (0, 1):
            ps, als = sp.outs[ph][sd], sp.outs[ah][sd]
            M.step_seg(M.segs[ps.id], now, gn)
            M.step_seg(M.segs[als.id], now, gn)
            pp = M.segs[ps.id].items
            ap = M.segs[als.id].items
            for ih in (0, 1):
                ins = sp.ins[ih][sd]
                its = prev_items.get(ins.id, [])
                if not its or its[0][0] >= ins.speed:
                    continue
                old, uid, _, _ = its[0]
                key = (sd, ih, uid)
                if key not in arrivals:
                    arrivals[key] = (now, old)
                new = old - ins.speed
                atp = max(ps.length - 51 + new, pp[-1][0] + 64) if pp else ps.length - 51 + new
                ata = max(als.length - 51 + new, ap[-1][0] + 64) if ap else als.length - 51 + new
                if atp >= ps.length and ata < als.length:
                    nxt = gn.get(uid)
                    outc = "ALT" if nxt and nxt[0] == als.id else ("WAIT" if nxt and nxt[0] == ins.id else str(nxt))
                    g1 = its[1][0] - old if len(its) > 1 else None
                    oits = prev_items.get(sp.ins[1 - ih][sd].id, [])
                    o0 = oits[0][0] if oits else None
                    arr_t, arr_old = arrivals[key]
                    waited = now - arr_t
                    waits.append((now, sd, ih, uid, old, g1, o0, waited, arr_old, outc))
    cnt = collections.Counter((w[1], w[2], w[7], w[9]) for w in waits)
    for w in waits[:35]:
        print(f"  t={w[0]:4d} sd={w[1]} in={w[2]} uid={w[3]%1000:3d} old={w[4]:2d} g1={str(w[5]):>4s} o0={str(w[6]):>4s} waited={w[7]:2d}(arr_old={w[8]}) -> {w[9]}")
    print("  Summary (sd, in_h, waited, outcome) top:", cnt.most_common(20))


def main():
    base = g3_harness.G3_BASE / "probes"
    base.mkdir(parents=True, exist_ok=True)
    s = g3_harness.server()
    if not s.alive():
        s.start(fresh=True)

    # Test 1: Dead-end priority output (permanently full once packed), single input (ia, lane 1),
    # feed 1 item every 40 ticks (no follower at all when crossing!)
    lua1 = SCENE_TEMPLATE.format(extra_lua="""
local t0 = game.tick
every(1, "feed(E.ia, 1, 'iron-plate')", t0, t0 + 400)
every(40, "feed(E.ia, 1, 'iron-plate')", t0 + 650, t0 + 2200, t0 + 650)
""")
    p1 = s.scene(lua1, 1500, base / "op_single_lone.jsonl", warm=650, pre="P = {outprio = 'right', prio_deadend = true}")
    analyze_simple(p1, "Test1: 1 input, lone items every 40t, deadend prio")

    # Test 2: Single input (ia, lane 1), deadend prio, feed pairs of items with gap=128 (every 80 ticks feed at t and t+16)
    lua2 = SCENE_TEMPLATE.format(extra_lua="""
local t0 = game.tick
every(1, "feed(E.ia, 1, 'iron-plate')", t0, t0 + 400)
every(80, "feed(E.ia, 1, 'iron-plate')", t0 + 650, t0 + 2200, t0 + 650)
every(80, "feed(E.ia, 1, 'iron-plate')", t0 + 666, t0 + 2200, t0 + 666)
""")
    p2 = s.scene(lua2, 1500, base / "op_single_pair128.jsonl", warm=650, pre="P = {outprio = 'right', prio_deadend = true}")
    analyze_simple(p2, "Test2: 1 input, pairs gap=128 every 80t, deadend prio")

    # Test 3: Single input (ia, lane 1), deadend prio, continuous packed stream!
    lua3 = SCENE_TEMPLATE.format(extra_lua="""
every(1, "feed(E.ia, 1, 'iron-plate')")
""")
    p3 = s.scene(lua3, 1000, base / "op_single_packed.jsonl", warm=650, pre="P = {outprio = 'right', prio_deadend = true}")
    analyze_simple(p3, "Test3: 1 input, packed stream, deadend prio")

    # Test 4: Two inputs (ia, ib), deadend prio, staggered lone items every 40 ticks (ib 10 ticks after ia)
    lua4 = SCENE_TEMPLATE.format(extra_lua="""
local t0 = game.tick
every(1, "feed(E.ia, 1, 'iron-plate')", t0, t0 + 400)
every(40, "feed(E.ia, 1, 'iron-plate')", t0 + 650, t0 + 2200, t0 + 650)
every(40, "feed(E.ib, 1, 'iron-plate')", t0 + 660, t0 + 2200, t0 + 660)
""")
    p4 = s.scene(lua4, 1500, base / "op_two_stagger.jsonl", warm=650, pre="P = {outprio = 'right', prio_deadend = true}")
    analyze_simple(p4, "Test4: 2 inputs staggered 10t, lone items, deadend prio")


if __name__ == "__main__":
    main()
