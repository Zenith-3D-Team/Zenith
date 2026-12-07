#!/usr/bin/env python3
"""Inspect baseline recordings for G3:
1. Output-priority full-output decisions (crossed to overflow vs waited).
2. Extra-step events in splitter networks.
"""
from __future__ import annotations

import argparse
import collections
import pathlib
import sys

HERE = pathlib.Path(__file__).resolve().parent
BELT_LIVE = HERE.parent
sys.path.insert(0, str(BELT_LIVE))

import det  # noqa: E402
import model  # noqa: E402
import predict  # noqa: E402
import topo  # noqa: E402


def inspect_outprio(rec_path: pathlib.Path, max_print: int = 40):
    r = det.load(rec_path)
    T = topo.Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    W = T.where()

    out_segs = {}
    in_segs = {}
    for sp in sps:
        for h in (0, 1):
            for sd in (0, 1):
                if sp.outs[h][sd] is not None:
                    out_segs[sp.outs[h][sd].id] = (sp, sd, h)
                if sp.ins[h][sd] is not None:
                    in_segs[sp.ins[h][sd].id] = (sp, sd, h)

    events = []
    # Track last crossing per (unit, sd) and hypothetical out_turn
    hyp_out_turn = {(sp.unit, sd): 0 for sp in sps for sd in (0, 1)}
    last_in = {(sp.unit, sd): None for sp in sps for sd in (0, 1)}
    last_x_tick = {(sp.unit, sd): -999 for sp in sps for sd in (0, 1)}
    last_x_out = {(sp.unit, sd): None for sp in sps for sd in (0, 1)}

    for i in range(1, len(r.rows)):
        now = r.ticks[i]
        prev_items = T.items(r.rows[i - 1])
        curr_items = T.items(r.rows[i])
        prev_w = W[i - 1]
        curr_w = W[i]

        # Step outputs in model just to know where output items stand AFTER output step
        M.load(prev_items)
        gn = curr_w
        # Also record crossings in this tick
        tick_crossings = []
        for u, (sg, p) in curr_w.items():
            o = prev_w.get(u)
            if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                sp, sd, out_h = out_segs[sg]
                _, _, in_h = in_segs[o[0]]
                tick_crossings.append((sp, sd, in_h, out_h, u, o[1], p))

        # Check every input segment whose front item was within speed of end
        for sp in sps:
            if sp.out_prio is None or sp.filter is not None:
                continue
            prio_h = sp.out_prio
            alt_h = 1 - prio_h
            for sd in (0, 1):
                prio_seg = sp.outs[prio_h][sd]
                alt_seg = sp.outs[alt_h][sd]
                if prio_seg is None or alt_seg is None:
                    continue
                # Step prio and alt outputs in model to see post-step room
                M.step_seg(M.segs[prio_seg.id], now, gn)
                M.step_seg(M.segs[alt_seg.id], now, gn)
                prio_post = M.segs[prio_seg.id].items
                alt_post = M.segs[alt_seg.id].items
                prio_last_post = prio_post[-1][0] if prio_post else None
                alt_last_post = alt_post[-1][0] if alt_post else None

                # Check each input half
                candidates = []
                for in_h in (0, 1):
                    in_seg = sp.ins[in_h][sd]
                    if in_seg is None:
                        continue
                    its = prev_items.get(in_seg.id, [])
                    if not its:
                        continue
                    front_pos, front_uid, _, _ = its[0]
                    if front_pos >= in_seg.speed:
                        continue
                    new = front_pos - in_seg.speed
                    at_prio = prio_seg.length - model.SPLIT_IN + new
                    if prio_post:
                        at_prio = max(at_prio, prio_last_post + model.GAP)
                    at_alt = alt_seg.length - model.SPLIT_IN + new
                    if alt_post:
                        at_alt = max(at_alt, alt_last_post + model.GAP)
                    prio_has_room = at_prio < prio_seg.length
                    alt_has_room = at_alt < alt_seg.length

                    # Find actual outcome for front_uid
                    nxt = curr_w.get(front_uid)
                    if nxt is None:
                        outcome = "vanished"
                    elif nxt[0] == prio_seg.id:
                        outcome = "prio"
                    elif nxt[0] == alt_seg.id:
                        outcome = "alt"
                    elif nxt[0] == in_seg.id:
                        outcome = f"wait@{nxt[1]}"
                    else:
                        outcome = f"other:{nxt[0]}@{nxt[1]}"

                    if not prio_has_room and alt_has_room:
                        gap1 = (its[1][0] - front_pos) if len(its) > 1 else None
                        gap2 = (its[2][0] - its[1][0]) if len(its) > 2 else None
                        other_in = sp.ins[1 - in_h][sd]
                        other_its = prev_items.get(other_in.id, []) if other_in else []
                        other_front = other_its[0][0] if other_its else None
                        prio_pre = prev_items.get(prio_seg.id, [])
                        prio_last_pre = prio_pre[-1][0] if prio_pre else None
                        prio_moved = (prio_last_pre - prio_last_post) if (prio_last_pre is not None and prio_last_post is not None) else None
                        events.append({
                            "tick": now,
                            "unit": sp.unit,
                            "sd": sd,
                            "in_h": in_h,
                            "uid": front_uid,
                            "old": front_pos,
                            "n_in": len(its),
                            "gap1": gap1,
                            "gap2": gap2,
                            "other_front": other_front,
                            "prio_last_pre": prio_last_pre,
                            "prio_last_post": prio_last_post,
                            "prio_moved": prio_moved,
                            "alt_last_post": alt_last_post,
                            "at_prio": at_prio,
                            "at_alt": at_alt,
                            "last_in": last_in[(sp.unit, sd)],
                            "hyp_turn": hyp_out_turn[(sp.unit, sd)],
                            "dt_last_x": now - last_x_tick[(sp.unit, sd)],
                            "last_x_out": last_x_out[(sp.unit, sd)],
                            "outcome": outcome,
                            "n_tick_x": sum(1 for x in tick_crossings if x[0] == sp and x[1] == sd),
                        })
                    candidates.append((in_h, outcome))

        # Update tracking from actual crossings this tick
        for sp, sd, in_h, out_h, u, oldp, newp in tick_crossings:
            last_in[(sp.unit, sd)] = in_h
            hyp_out_turn[(sp.unit, sd)] = 1 - out_h
            last_x_tick[(sp.unit, sd)] = now
            last_x_out[(sp.unit, sd)] = out_h

    print(f"=== {rec_path.name}: total prio-full & alt-room events = {len(events)} ===")
    by_outcome = collections.Counter(e["outcome"] for e in events)
    print("Outcomes:", dict(by_outcome))

    # Breakdown by old == 0 vs old > 0, and gap1 == 64 vs > 64 vs None
    tbl = collections.Counter()
    for e in events:
        at_end = "old==0" if e["old"] == 0 else "old>0"
        g1 = "none" if e["gap1"] is None else ("<=64" if e["gap1"] <= 64 else ">64")
        oth = "oth_ready" if (e["other_front"] is not None and e["other_front"] < 8) else "oth_no"
        out_c = "ALT" if e["outcome"] == "alt" else ("WAIT" if e["outcome"].startswith("wait") else e["outcome"])
        tbl[(at_end, g1, oth, out_c)] += 1
    print("\nBreakdown (old, gap1, other_in_ready, outcome):")
    for k, v in sorted(tbl.items()):
        print(f"  {k}: {v}")

    print(f"\nFirst {max_print} events:")
    for e in events[:max_print]:
        print(
            f"t={e['tick']:5d} sd={e['sd']} in={e['in_h']} old={e['old']:2d} g1={str(e['gap1']):>4s} "
            f"oth={str(e['other_front']):>4s} pr_post={str(e['prio_last_post']):>4s}(mv={str(e['prio_moved']):>3s}) "
            f"alt_post={str(e['alt_last_post']):>4s} li={e['last_in']} ht={e['hyp_turn']} "
            f"dt={e['dt_last_x']:3d} lx={e['last_x_out']} -> {e['outcome']}"
        )


def inspect_extrastep(rec_path: pathlib.Path, max_print: int = 40):
    r = det.load(rec_path)
    T = topo.Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    order = predict.static_order(M)
    W = T.where()

    out_segs = {sp.outs[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
    in_segs = {sp.ins[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}

    diffs = []
    for i in range(1, len(r.rows)):
        now = r.ticks[i]
        M.load(T.items(r.rows[i - 1]))
        gn = W[i]
        M.game_next = gn

        # Sync splitter turns to game crossings so step-mode doesn't fail on unknown turns
        for sp in sps:
            sp.out_turn = [None, None]
            sp.last_in = [None, None]

        # Learn turns from game crossings on this tick if needed
        # Actually, let's first check what crossings happen on tick i
        gx_side = collections.defaultdict(list)
        for u, (sg, p) in gn.items():
            o = W[i - 1].get(u)
            if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                sp, sd, out_h = out_segs[sg]
                in_h = in_segs[o[0]][2]
                gx_side[(sp.unit, sd)].append((in_h, out_h, u))

        done = set()
        for s in order:
            if s.id in done:
                continue
            if s.end == "split":
                sp, h, sd = s.split
                f = sp.first_input(sd, M)
                for hh in (f, 1 - f):
                    x = sp.ins[hh][sd]
                    if x is not None and x.id not in done:
                        done.add(x.id)
                        M.step_seg(x, now, gn)
                continue
            done.add(s.id)
            M.step_seg(s, now, gn)

        # Add new inputs at back
        prev = W[i - 1]
        have = {it[1] for s in M.segs.values() for it in s.items}
        for u, (sg, p) in gn.items():
            if u not in prev and u not in have:
                M.segs[sg].items.append([p, u, -1])
                M.segs[sg].items.sort()

        mine = {it[1]: (s.id, it[0]) for s in M.segs.values() for it in s.items}
        bad = [(u, g, mine.get(u)) for u, g in gn.items() if mine.get(u) != g]
        if bad:
            # Group by segment
            by_seg = collections.defaultdict(list)
            for u, g, m in bad:
                by_seg[g[0]].append((u, g[1], m, prev.get(u)))
            for sg_id, lst in by_seg.items():
                prev_cnt = len(T.items(r.rows[i - 1]).get(sg_id, []))
                diffs.append((now, sg_id, prev_cnt, lst))

    print(f"=== {rec_path.name}: step-mode diff events = {len(diffs)} ===")
    for now, sg_id, prev_cnt, lst in diffs[:max_print]:
        s = M.segs[sg_id]
        sample = [(u % 100000, f"game@{gp}", f"model={m}", f"prev={pr}") for u, gp, m, pr in lst[:4]]
        print(f"t={now:5d} S{sg_id}(len={s.length},end={s.end},prev_n={prev_cnt}) n_bad={len(lst)}: {sample}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("rec")
    ap.add_argument("--mode", choices=["outprio", "extrastep"], required=True)
    ap.add_argument("--max-print", type=int, default=40)
    a = ap.parse_args()
    p = pathlib.Path(a.rec)
    if a.mode == "outprio":
        inspect_outprio(p, a.max_print)
    else:
        inspect_extrastep(p, a.max_print)


if __name__ == "__main__":
    main()
