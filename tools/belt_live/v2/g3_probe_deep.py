#!/usr/bin/env python3
"""Targeted deep-dive probes for G3:
1. Check why exp2_op_fwd vs rev vs sp_first differed, and score all three.
2. Exp 1b: len=2 vs len=3 with g1=65..71 arriving cleanly at pos=0 after traveling down ia.
3. 2-splitter chain with random bursty feed (matching net4) to test if extra steps occur in 2-splitter chains.
4. Inspect exp4c dx0_dy0 vs dx32_dy32 convergence between i=250 and i=610.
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


def check_exp2(base: pathlib.Path):
    print("\n=== Check Exp2 diffs (fwd vs rev vs sp_first) ===")
    for order in ("fwd", "rev", "sp_first"):
        r = det.load(base / f"exp2_op_{order}.jsonl")
        T = topo.Topo(r)
        M = model.Model(T)
        sps = predict.wire(T, M)
        W = T.where()
        sp = sps[0]
        # Check first 10 ticks where items appear on ia/ib
        first = {}
        for i, row in enumerate(r.rows[:50]):
            its = T.items(row)
            for sd in (0, 1):
                for ih in (0, 1):
                    sid = sp.ins[ih][sd].id
                    if sid not in first and its.get(sid):
                        first[sid] = (i, its[sid][0][0])
        print(f"  {order:10s}: t0={r.t0} first_in={sorted(first.items())}")


def exp1b_clean_gap(s: det.Server, base: pathlib.Path):
    print("\n=== EXP 1b: clean arrival at pos=0 with len=2 vs len=3, g1=65..72 ===")
    # Place item 1 at x=3.5 (pos=0 on ia[4] = 128 + 128 = 256 from sp_in front = 32 ticks away)
    # Wait: ia has 4 belts (x=0..3) + sp_in (0.7? wait: line_length of sp_in is 0.69921875 = 179!).
    # Wait: total_segment_length of 4 belts + sp_in is 4.69921875 = 1203!
    # At speed 8: put item 1 at ia[3] pos=0 (which is 179 + 256 = 435 from front -> wait: 435 = 54*8 + 3).
    # Wait: item 1 travels 435 -> 0 in 55 ticks (at tick 55 it arrives at 3 -> 0!).
    # If we put item 2 at 435 + g1 (i.e. g1/256 behind item 1) on tick 0, both move 8/tick cleanly and arrive at [0, g1]!
    base_lua = """
    run(0, -1, 4, "e", "transport-belt", "ia")
    run(0, 0, 4, "e", "transport-belt", "ib")
    local sp = put("splitter", 4.5, 0, "e", {centre = true, name = "sp"})
    sp.splitter_output_priority = "right"
    run(5, -1, 4, "e", "transport-belt", "oa")
    run(5, 0, 4, "e", "transport-belt", "ob")
    sink(9, -1, "e", "infinity", nil, "box_alt")
    -- Pack priority output (y=0) completely full: ob (4 belts) + sp out (128) = 1152
    for i = 0, 3 do
      local l = S.find_entity("transport-belt", {5.5 + i, 0.5}).get_transport_line(1)
      for p = 0, 3 do l.insert_at(p * 0.25, {name = "iron-plate", count = 1}) end
    end
    local spl_p = sp.get_transport_line(7)
    spl_p.insert_at(0, {name = "iron-plate", count = 1})
    spl_p.insert_at(0.25, {name = "iron-plate", count = 1})
    """
    for n_items in (2, 3):
        for g1 in (64, 65, 66, 67, 68, 71, 72):
            # Place item 1 at ia[3] pos 0 (435 from front); item 2 at 435 + g1 (which is ia[2] pos (435+g1-435) = g1/256, or on ia[2] if g1<256!)
            # Wait: ia[4] is 179..435 (pos 0 on ia[4] is 179 from front! Wait: sp_in is 0..179, ia[4] is 179..435, ia[3] is 435..691).
            # So ia[3] pos 0 is 435 from front! ia[2] is 691..947.
            # Wait: on ia[3] (length 1.0 = 256), front is pos 0 (=435 from sp_in front), back is pos 1.0 (=691).
            # So item 1 at ia[3] pos 0 (=435) and item 2 at ia[3] pos g1/256 (=435+g1)!
            setup = base_lua + f"""
            local l3 = S.find_entity("transport-belt", {{2.5, -0.5}}).get_transport_line(1)
            l3.insert_at(0, {{name = "iron-plate", count = 1}})
            l3.insert_at({g1}/256, {{name = "iron-plate", count = 1}})
            """
            if n_items == 3:
                setup += 'S.find_entity("transport-belt", {1.5, -0.5}).get_transport_line(1).insert_at(0.1, {name = "iron-plate", count = 1})\n'
            p = s.scene(setup, 75, base / f"exp1b_n{n_items}_g{g1}.jsonl", warm=0, speed=1)
            r = det.load(p)
            T = topo.Topo(r)
            sp = predict.wire(T, model.Model(T))[0]
            in_id = sp.ins[0][0].id
            al_id = sp.outs[0][0].id
            # Find tick when item 1 first reaches 0, and tick it crosses to al
            t_zero = None
            t_cross = None
            al_pos = None
            in_at_cross = None
            for i in range(len(r.rows)):
                row = T.items(r.rows[i])
                its = row.get(in_id, [])
                if its and its[0][0] == 0 and t_zero is None:
                    t_zero = i
                if row.get(al_id) and t_cross is None:
                    t_cross = i
                    al_pos = row[al_id][0][0]
                    in_at_cross = [(x[0], x[1] % 1000) for x in T.items(r.rows[i - 1]).get(in_id, [])]
            print(f"  n={n_items} g1={g1}: t_zero={t_zero} t_cross={t_cross} al_pos={al_pos} prev_in={in_at_cross}")


def exp3c_chain_random(s: det.Server, base: pathlib.Path):
    print("\n=== EXP 3c: 2-splitter chain with random bursty feed (warm=0) ===")
    for order in ("fwd", "rev"):
        parts = {
            "in": 'run(0, -1, 5, "e", "transport-belt", "ia") run(0, 0, 5, "e", "transport-belt", "ib")',
            "sp1": 'put("splitter", 5.5, 0, "e", {centre=true, name="sp1"})',
            "mid_top": 'run(6, -1, 2, "e", "transport-belt", "m1")',
            "mid_bot": 'run(6, 0, 2, "e", "transport-belt", "m2")',
            "sp2": 'put("splitter", 8.5, 0, "e", {centre=true, name="sp2"})',
            "out": 'run(9, -1, 2, "e") run(9, 0, 2, "e") sink(11, -1, "e", "infinity") sink(11, 0, "e", "infinity")',
        }
        seq = ["in", "sp1", "mid_top", "mid_bot", "sp2", "out"] if order == "fwd" else ["out", "sp2", "mid_bot", "mid_top", "sp1", "in"]
        tail = """
        V.on = {1, 1, 1, 1}
        every(1, "for k = 1, 4 do if V.on[k] == 1 and rnd('f' .. k, 100) < 8 then feed(k <= 2 and E.ia or E.ib, (k - 1) % 2 + 1, 'steam-engine') end end")
        every(90, "for k = 1, 4 do if rnd('o', 4) == 0 then V.on[k] = 1 - V.on[k] end end")
        """
        lua = "\n".join(parts[k] for k in seq) + "\n" + tail
        p = s.scene(lua, 4000, base / f"exp3c_chain_{order}.jsonl", warm=0)
        r = det.load(p)
        T = topo.Topo(r)
        M = model.Model(T)
        sps = predict.wire(T, M)
        W = T.where()
        out_segs = {sp.outs[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
        in_segs = {sp.ins[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}
        empty_x = extra = jumps_179 = 0
        for i in range(1, len(r.rows)):
            prev = T.items(r.rows[i - 1])
            for u, (sg, pos) in W[i].items():
                o = W[i - 1].get(u)
                if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                    seg = M.segs[sg]
                    if seg.end == "split" and len(prev.get(sg, [])) == 0:
                        empty_x += 1
                        exp_p = seg.length - 51 + (o[1] - seg.speed)
                        if pos == exp_p - seg.speed:
                            extra += 1
                elif o and o[0] == sg and o[1] - pos > 8:
                    jumps_179 += 1
        print(f"  2-splitter random {order}: empty_x={empty_x}, extra={extra}, jumps_179={jumps_179}")


def main():
    base = g3_harness.G3_BASE / "probes"
    base.mkdir(parents=True, exist_ok=True)
    check_exp2(base)
    s = g3_harness.server()
    if not s.alive():
        s.start(fresh=True)
    exp1b_clean_gap(s, base)
    exp3c_chain_random(s, base)


if __name__ == "__main__":
    main()
