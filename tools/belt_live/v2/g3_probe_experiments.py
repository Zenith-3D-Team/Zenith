#!/usr/bin/env python3
"""Causal experiments for Task G3:
Exp 1: len(its) == 2 vs 3 at g1 in 65..71 on a single-input outprio splitter.
Exp 2: outprio build-order dependence (sp before belts vs belts before sp; out_prio before out_alt vs reverse).
Exp 3: 2-splitter chain extra-step rate under varied build orders and sleep/wake cycles.
Exp 4: 6-splitter network (net4) across build orders (forward vs reverse) and tiers (yellow, fast, express, turbo).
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


def exp1_len2(s: det.Server, base: pathlib.Path):
    print("\n=== EXP 1: exact gap g1=65..72 with len=2 vs len=3 ===")
    # Use insert_at on a 5-tile input run + 0.5 splitter = 5.5 tiles = 1408/256
    # Wait: total_segment_length of ia[1]..sp_in is 5.5 tiles.
    # Item 1 at pos 0 of sp_in (= 0 from front); Item 2 at pos g1/256 from front (e.g. on belt ia[5] or sp_in).
    # Note: line_length of sp_in is 0.5 (128), ia[5] is 1.0 (256), etc.
    # Let's place item 1 at sp_in pos 0, item 2 at sp_in pos g1/256 (for g1 < 128), and optional item 3 on ia[5] at pos 20/256.
    lua = """
    run(0, -1, 5, "e", "transport-belt", "ia")
    run(0, 0, 5, "e", "transport-belt", "ib")
    local sp = put("splitter", 5.5, 0, "e", {centre = true, name = "sp"})
    sp.splitter_output_priority = "right"
    run(6, -1, 4, "e", "transport-belt", "oa")
    run(6, 0, 4, "e", "transport-belt", "ob")
    sink(10, -1, "e", "infinity", nil, "box_alt")
    -- Pack priority output (y=0) completely full
    for i = 0, 3 do
      local l = S.find_entity("transport-belt", {6.5 + i, 0.5}).get_transport_line(1)
      for p = 0, 3 do l.insert_at(p * 0.25, {name = "iron-plate", count = 1}) end
    end
    local spl_p = sp.get_transport_line(7)
    spl_p.insert_at(0, {name = "iron-plate", count = 1})
    spl_p.insert_at(0.25, {name = "iron-plate", count = 1})
    """
    results = []
    for n_items in (2, 3):
        for g1 in (64, 65, 66, 67, 68, 71, 72):
            setup = lua + f"""
            local l_in = E.sp.get_transport_line(1)
            local l_alt = E.sp.get_transport_line(5)
            l_in.insert_at(0, {{name = "iron-plate", count = 1}})
            l_in.insert_at({g1}/256, {{name = "iron-plate", count = 1}})
            """
            if n_items == 3:
                setup += 'E.ia_end.get_transport_line(1).insert_at(0.2, {name = "iron-plate", count = 1})\n'
            p = s.scene(setup, 5, base / f"exp1_n{n_items}_g{g1}.jsonl", warm=0, speed=1)
            r = det.load(p)
            T = topo.Topo(r)
            sp = predict.wire(T, model.Model(T))[0]
            in_id = sp.ins[0][0].id
            al_id = sp.outs[0][0].id
            row0 = T.items(r.rows[0])
            row1 = T.items(r.rows[1])
            row2 = T.items(r.rows[2])
            al1 = [(x[0], x[1] % 1000) for x in row1.get(al_id, [])]
            in1 = [(x[0], x[1] % 1000) for x in row1.get(in_id, [])]
            al2 = [(x[0], x[1] % 1000) for x in row2.get(al_id, [])]
            results.append((n_items, g1, in1, al1, al2))
    for n_items, g1, in1, al1, al2 in results:
        print(f"  n={n_items} g1={g1}: t+1 in={in1} al={al1} | t+2 al={al2}")


def exp2_build_order_outprio(s: det.Server, base: pathlib.Path):
    print("\n=== EXP 2: build-order effect on sp_outprio ===")
    # Same logical layout & identical seeded feeds, built in two different orders:
    # A: normal (ia, ib, sp, oa, ob, sinks)
    # B: reverse (sinks, ob, oa, sp, ib, ia)
    # C: sp first, then ob, oa, ib, ia, sinks
    def make_scene(order: str) -> str:
        parts = {
            "ia": 'run(0, -1, 10, "e", "transport-belt", "ia")',
            "ib": 'run(0, 0, 10, "e", "transport-belt", "ib")',
            "sp": 'local sp = put("splitter", 10.5, 0, "e", {centre = true, name = "sp"}) sp.splitter_output_priority = "right"',
            "oa": 'run(11, -1, 4, "e", "transport-belt")',
            "ob": 'run(11, 0, 4, "e", "transport-belt")',
            "sk1": 'local _, c1 = sink(15, -1, "e", "chest", nil, "box1") c1.get_inventory(defines.inventory.chest).set_bar(2)',
            "sk2": 'local _, c2 = sink(15, 0, "e", "chest", nil, "box2") c2.get_inventory(defines.inventory.chest).set_bar(2)',
        }
        seq = {
            "fwd": ["ia", "ib", "sp", "oa", "ob", "sk1", "sk2"],
            "rev": ["sk2", "sk1", "ob", "oa", "sp", "ib", "ia"],
            "sp_first": ["sp", "ob", "oa", "ib", "ia", "sk1", "sk2"],
        }[order]
        tail = """
        V.on = {1, 1, 1, 1}
        every(1, "for k = 1, 4 do if V.on[k] == 1 and rnd('f' .. k, 100) < 14 then feed(k <= 2 and E.ia or E.ib, (k - 1) % 2 + 1, 'steam-engine') end end")
        every(60, "for k = 1, 4 do if rnd('o', 4) == 0 then V.on[k] = 1 - V.on[k] end end")
        every(15, "if rnd('d', 5) < 1 then E.box1.get_inventory(defines.inventory.chest).clear() end if rnd('d', 5) < 1 then E.box2.get_inventory(defines.inventory.chest).clear() end")
        """
        return "\n".join(parts[k] for k in seq) + "\n" + tail

    recs = {}
    for order in ("fwd", "rev", "sp_first"):
        p = s.scene(make_scene(order), 4000, base / f"exp2_op_{order}.jsonl", warm=500)
        r = det.load(p)
        T = topo.Topo(r)
        sp = predict.wire(T, model.Model(T))[0]
        # Map crossings relative to tick index 0: (rel_t, sd, ih, oh)
        W = T.where()
        out_segs = {sp.outs[h][sd].id: (sd, h) for h in (0, 1) for sd in (0, 1)}
        in_segs = {sp.ins[h][sd].id: (sd, h) for h in (0, 1) for sd in (0, 1)}
        xs = []
        for i in range(1, len(r.rows)):
            for u, (sg, pos) in W[i].items():
                o = W[i - 1].get(u)
                if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                    sd, oh = out_segs[sg]
                    ih = in_segs[o[0]][1]
                    xs.append((i, sd, ih, oh, pos))
        recs[order] = xs
        print(f"  order={order}: crossings={len(xs)}")
    for a, b in [("fwd", "rev"), ("fwd", "sp_first"), ("rev", "sp_first")]:
        same = recs[a] == recs[b]
        first_diff = next((k for k, (x, y) in enumerate(zip(recs[a], recs[b])) if x != y), None)
        print(f"  compare {a} vs {b}: identical={same}, first_diff_idx={first_diff}" + (f" ({recs[a][first_diff]} vs {recs[b][first_diff]})" if first_diff is not None else ""))


def count_extra_steps(rec_path: pathlib.Path, label: str):
    r = det.load(rec_path)
    T = topo.Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    order = predict.static_order(M)
    W = T.where()
    out_segs = {sp.outs[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
    in_segs = {sp.ins[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}

    empty_into_split = 0
    empty_extra = 0
    nonempty_into_split = 0
    nonempty_extra = 0
    by_seg = collections.Counter()
    by_seg_tot = collections.Counter()

    for i in range(1, len(r.rows)):
        now = r.ticks[i]
        prev_items = T.items(r.rows[i - 1])
        curr_items = T.items(r.rows[i])
        for u, (sg, p) in W[i].items():
            o = W[i - 1].get(u)
            if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                seg = M.segs[sg]
                if seg.end != "split":
                    continue
                prev_cnt = len(prev_items.get(sg, []))
                sp_in, sd_in, in_h = in_segs[o[0]]
                speed = seg.speed
                exp_p = seg.length - 51 + (o[1] - speed)
                is_extra = False
                if prev_cnt == 0:
                    empty_into_split += 1
                    by_seg_tot[sg] += 1
                    if p == exp_p - speed:
                        empty_extra += 1
                        is_extra = True
                        by_seg[sg] += 1
                else:
                    nonempty_into_split += 1
                    # If previous hindmost moved step, check if landed an extra step ahead
                    prev_last = prev_items[sg][-1][0]
                    # Check if curr_items[sg] moved normally
                    if p < exp_p and p == exp_p - speed:
                        nonempty_extra += 1
    print(f"  {label:28s}: empty_x={empty_into_split:4d} extra={empty_extra:4d} ({100*empty_extra/max(1,empty_into_split):5.1f}%) | nonempty_x={nonempty_into_split:4d} extra={nonempty_extra:3d}")
    if by_seg_tot:
        per = {f"S{sg}": f"{by_seg[sg]}/{by_seg_tot[sg]}" for sg in sorted(by_seg_tot)}
        print(f"    per-seg extra/tot: {per}")


def exp3_two_splitter_chain(s: det.Server, base: pathlib.Path):
    print("\n=== EXP 3: 2-splitter chain build orders & sleep/wake ===")
    # sp1 (x=5.5, y=0) -> 2 belts (x=6,7 on y=-1,0) -> sp2 (x=8.5, y=0) -> 2 belts -> sinks
    def make_chain(order: str) -> str:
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
        # Sparse feed on ia lane 1 every 15 ticks, or bursty sleep/wake
        tail = """
        every(15, "feed(E.ia, 1, 'iron-plate')")
        """
        return "\n".join(parts[k] for k in seq) + "\n" + tail

    for order in ("fwd", "rev", "sp2_first", "mid_first"):
        p = s.scene(make_chain(order), 3000, base / f"exp3_chain_{order}.jsonl", warm=200)
        count_extra_steps(p, f"chain_{order}")


def exp4_net4_variants(s: det.Server, base: pathlib.Path):
    print("\n=== EXP 4: 6-splitter network (net4) build orders & tiers ===")
    def make_net(order: str, belt: str = "transport-belt", spl: str = "splitter", rate: int = 8) -> str:
        # Collect creation commands in order
        cmds = []
        ins = [f'run(0, {y}, 4, "e", "{belt}", "in{y}")' for y in range(4)]
        stages_cmds = []
        stages = [[0, 2], [1], [0, 2], [1]]
        x = 4
        for rows in stages:
            sc = []
            used = set()
            for y in rows:
                sc.append(f'put("{spl}", {x + 0.5}, {y + 1}, "e", {{centre = true}})')
                used.add(y); used.add(y + 1)
            for y in range(4):
                if y not in used:
                    sc.append(f'put("{belt}", {x}, {y}, "e")')
            for y in range(4):
                sc.append(f'run({x + 1}, {y}, 2, "e", "{belt}")')
            stages_cmds.append("\n".join(sc))
            x += 3
        sinks = [f'sink({x}, {y}, "e", "infinity")' for y in range(4)]
        if order == "fwd":
            cmds = ins + stages_cmds + sinks
        elif order == "rev":
            cmds = sinks + list(reversed(stages_cmds)) + ins
        elif order == "sinks_sp_rev":
            # Build all splitters downstream-to-upstream, then intermediate belts
            cmds = sinks
            for sc in reversed(stages_cmds):
                cmds.append(sc)
            cmds += ins
        tail = f"""
        V.on = {{1,1,1,1,1,1,1,1}}
        every(1, "for k = 1, 8 do if V.on[k] == 1 and rnd('f' .. k, 100) < {rate} then feed(E['in' .. math.floor((k - 1) / 2)], (k - 1) % 2 + 1, 'steam-engine') end end")
        every(90, "for k = 1, 8 do if rnd('o', 4) == 0 then V.on[k] = 1 - V.on[k] end end")
        """
        return "\n".join(cmds) + "\n" + tail

    for order in ("fwd", "rev"):
        p = s.scene(make_net(order), 4000, base / f"exp4_net_{order}.jsonl", warm=300)
        count_extra_steps(p, f"net_yellow_{order}")
    for tier, belt, spl, rate in [
        ("fast", "fast-transport-belt", "fast-splitter", 12),
        ("express", "express-transport-belt", "express-splitter", 16),
        ("turbo", "turbo-transport-belt", "turbo-splitter", 20),
    ]:
        p = s.scene(make_net("fwd", belt, spl, rate), 4000, base / f"exp4_net_{tier}.jsonl", warm=300)
        count_extra_steps(p, f"net_{tier}_fwd")


def main():
    base = g3_harness.G3_BASE / "probes"
    base.mkdir(parents=True, exist_ok=True)
    s = g3_harness.server()
    if not s.alive():
        s.start(fresh=True)
    exp1_len2(s, base)
    exp2_build_order_outprio(s, base)
    exp3_two_splitter_chain(s, base)
    exp4_net4_variants(s, base)


if __name__ == "__main__":
    main()
