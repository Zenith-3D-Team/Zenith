#!/usr/bin/env python3
"""Test:
1. 2-splitter chain (free vs backed-up) and 3-splitter chain over 15,000 ticks for extra steps.
2. Clean g1=65..71 with len=2 vs len=3 (placing item 2 on previous belt so insert_at doesn't snap).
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


def check_extra(p: pathlib.Path, label: str):
    r = det.load(p)
    T = topo.Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    W = T.where()
    out_segs = {sp.outs[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
    in_segs = {sp.ins[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}
    empty_split_x = extra_split = empty_sink_x = extra_sink = jumps_179 = 0
    for i in range(1, len(r.rows)):
        prev = T.items(r.rows[i - 1])
        for u, (sg, pos) in W[i].items():
            o = W[i - 1].get(u)
            if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                seg = M.segs[sg]
                if len(prev.get(sg, [])) == 0:
                    exp_p = seg.length - 51 + (o[1] - seg.speed)
                    ex = (pos == exp_p - seg.speed)
                    if seg.end == "split":
                        empty_split_x += 1
                        if ex:
                            extra_split += 1
                    else:
                        empty_sink_x += 1
                        if ex:
                            extra_sink += 1
            elif o and o[0] == sg and o[1] - pos > 8:
                jumps_179 += 1
    print(f"  {label:28s}: split_empty={empty_split_x:4d} extra={extra_split:3d} ({100*extra_split/max(1,empty_split_x):5.1f}%) | sink_empty={empty_sink_x:4d} extra={extra_sink:2d} | j179={jumps_179}")


def test_chains(s: det.Server, base: pathlib.Path):
    print("\n=== Chain topology tests (15,000 ticks, warm=0) ===")
    feed_lua = """
    V.on = {1, 1, 1, 1}
    every(1, "for k = 1, 4 do if V.on[k] == 1 and rnd('f' .. k, 100) < 8 then feed(k <= 2 and E.ia or E.ib, (k - 1) % 2 + 1, 'steam-engine') end end")
    every(90, "for k = 1, 4 do if rnd('o', 4) == 0 then V.on[k] = 1 - V.on[k] end end")
    """
    # 1. 2-splitter free (infinity sinks)
    lua_2free = """
    run(0, -1, 5, "e", "transport-belt", "ia") run(0, 0, 5, "e", "transport-belt", "ib")
    put("splitter", 5.5, 0, "e", {centre=true})
    run(6, -1, 2, "e") run(6, 0, 2, "e")
    put("splitter", 8.5, 0, "e", {centre=true})
    run(9, -1, 2, "e") run(9, 0, 2, "e")
    sink(11, -1, "e", "infinity") sink(11, 0, "e", "infinity")
    """ + feed_lua
    check_extra(s.scene(lua_2free, 15000, base / "chain_2free.jsonl", warm=0), "2-splitter free")

    # 2. 2-splitter backed up (1-slot chests cleared at random)
    lua_2back = """
    run(0, -1, 5, "e", "transport-belt", "ia") run(0, 0, 5, "e", "transport-belt", "ib")
    put("splitter", 5.5, 0, "e", {centre=true})
    run(6, -1, 2, "e") run(6, 0, 2, "e")
    put("splitter", 8.5, 0, "e", {centre=true})
    run(9, -1, 2, "e") run(9, 0, 2, "e")
    local _, c1 = sink(11, -1, "e", "chest", nil, "box1") c1.get_inventory(defines.inventory.chest).set_bar(2)
    local _, c2 = sink(11, 0, "e", "chest", nil, "box2") c2.get_inventory(defines.inventory.chest).set_bar(2)
    every(15, "if rnd('d', 5) < 2 then E.box1.get_inventory(defines.inventory.chest).clear() end if rnd('d', 5) < 2 then E.box2.get_inventory(defines.inventory.chest).clear() end")
    """ + feed_lua
    check_extra(s.scene(lua_2back, 15000, base / "chain_2back.jsonl", warm=0), "2-splitter backed")

    # 3. 3-splitter chain free
    lua_3free = """
    run(0, -1, 5, "e", "transport-belt", "ia") run(0, 0, 5, "e", "transport-belt", "ib")
    put("splitter", 5.5, 0, "e", {centre=true})
    run(6, -1, 2, "e") run(6, 0, 2, "e")
    put("splitter", 8.5, 0, "e", {centre=true})
    run(9, -1, 2, "e") run(9, 0, 2, "e")
    put("splitter", 11.5, 0, "e", {centre=true})
    run(12, -1, 2, "e") run(12, 0, 2, "e")
    sink(14, -1, "e", "infinity") sink(14, 0, "e", "infinity")
    """ + feed_lua
    check_extra(s.scene(lua_3free, 15000, base / "chain_3free.jsonl", warm=0), "3-splitter free")

    # 4. 2x2 diamond (2 splitters -> cross -> 2 splitters, like first 2 stages of net4!)
    lua_2x2 = """
    for y = 0, 3 do run(0, y, 4, "e", "transport-belt", "in" .. y) end
    put("splitter", 4.5, 1, "e", {centre=true})
    put("splitter", 4.5, 3, "e", {centre=true})
    for y = 0, 3 do run(5, y, 2, "e") end
    put("transport-belt", 7, 0, "e")
    put("splitter", 7.5, 2, "e", {centre=true})
    put("transport-belt", 7, 3, "e")
    for y = 0, 3 do run(8, y, 2, "e") sink(10, y, "e", "infinity") end
    V.on = {1,1,1,1,1,1,1,1}
    every(1, "for k = 1, 8 do if V.on[k] == 1 and rnd('f' .. k, 100) < 8 then feed(E['in' .. math.floor((k - 1) / 2)], (k - 1) % 2 + 1, 'steam-engine') end end")
    every(90, "for k = 1, 8 do if rnd('o', 4) == 0 then V.on[k] = 1 - V.on[k] end end")
    """
    check_extra(s.scene(lua_2x2, 15000, base / "chain_2x2_diamond.jsonl", warm=0), "3-splitter diamond")


def test_clean_gap67(s: det.Server, base: pathlib.Path):
    print("\n=== EXP 1c: exact gap g1=65..72 WITHOUT insert_at snapping ===")
    base_lua = """
    run(0, -1, 4, "e", "transport-belt", "ia")
    run(0, 0, 4, "e", "transport-belt", "ib")
    local sp = put("splitter", 4.5, 0, "e", {centre = true, name = "sp"})
    sp.splitter_output_priority = "right"
    run(5, -1, 4, "e", "transport-belt", "oa")
    run(5, 0, 4, "e", "transport-belt", "ob")
    sink(9, -1, "e", "infinity", nil, "box_alt")
    for i = 0, 3 do
      local l = S.find_entity("transport-belt", {5.5 + i, 0.5}).get_transport_line(1)
      for p = 0, 3 do l.insert_at(p * 0.25, {name = "iron-plate", count = 1}) end
    end
    local spl_p = sp.get_transport_line(7)
    spl_p.insert_at(0, {name = "iron-plate", count = 1})
    spl_p.insert_at(0.25, {name = "iron-plate", count = 1})
    """
    # Place item 1 at belt x=3.5 pos=0.9 (230/256 on belt 4, or wait: belt x=2.5 back is pos 0.996 = 255/256,
    # Wait: belt x=3.5 has pos 0..1 (179..435 from sp_in front).
    # Put item 1 on belt x=3.5 at pos 0 (=179 from front -> arrives at 3 -> 0 in 23 ticks!).
    # Put item 2 on belt x=2.5 at pos (256 - 64)?? No: belt x=2.5 covers 435..691!
    # Wait: 179 + 64 = 243 is STILL on belt x=3.5! What if item 1 is at belt x=3.5 pos 200/256 (=379 from front -> 47*8+3!),
    # then 379 + g1 is 443..451, which is on belt x=2.5 (435..691) at pos (443-435)/256 = (g1 - 56)/256!
    # Verify: 379 = 179 + 200. Belt x=2.5 starts at 435. 379 + 67 = 446 -> 446 - 435 = 11/256 on belt x=2.5!
    # Check if insert_at on belt x=2.5 snaps when item 1 is on belt x=3.5!
    for n_items in (2, 3):
        for g1 in (64, 65, 66, 67, 68, 71, 72):
            pos2_256 = (379 + g1) - 435  # 8..16
            setup = base_lua + f"""
            local l4 = S.find_entity("transport-belt", {{3.5, -0.5}}).get_transport_line(1)
            local l3 = S.find_entity("transport-belt", {{2.5, -0.5}}).get_transport_line(1)
            l4.insert_at(200/256, {{name = "iron-plate", count = 1}})
            l3.insert_at({pos2_256}/256, {{name = "iron-plate", count = 1}})
            """
            if n_items == 3:
                setup += 'S.find_entity("transport-belt", {1.5, -0.5}).get_transport_line(1).insert_at(0.1, {name = "iron-plate", count = 1})\n'
            p = s.scene(setup, 70, base / f"exp1c_n{n_items}_g{g1}.jsonl", warm=0, speed=1)
            r = det.load(p)
            T = topo.Topo(r)
            sp = predict.wire(T, model.Model(T))[0]
            in_id = sp.ins[0][0].id
            al_id = sp.outs[0][0].id
            r0 = T.items(r.rows[0]).get(in_id, [])
            init_gap = r0[1][0] - r0[0][0] if len(r0) >= 2 else None
            t_zero = t_cross = al_pos = None
            prev_in = None
            for i in range(len(r.rows)):
                row = T.items(r.rows[i])
                its = row.get(in_id, [])
                if its and its[0][0] == 0 and t_zero is None:
                    t_zero = i
                if row.get(al_id) and t_cross is None:
                    t_cross = i
                    al_pos = row[al_id][0][0]
                    prev_in = [(x[0], x[1] % 1000) for x in T.items(r.rows[i - 1]).get(in_id, [])]
            print(f"  n={n_items} req_g1={g1} init_gap={init_gap}: t_zero={t_zero} t_cross={t_cross} al_pos={al_pos} prev_in={prev_in}")


def main():
    base = g3_harness.G3_BASE / "probes"
    base.mkdir(parents=True, exist_ok=True)
    s = g3_harness.server()
    if not s.alive():
        s.start(fresh=True)
    test_clean_gap67(s, base)
    test_chains(s, base)


if __name__ == "__main__":
    main()
