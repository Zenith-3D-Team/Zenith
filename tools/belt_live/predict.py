#!/usr/bin/env python3
"""Predicts a det.py recording from its first tick with model.py and says how far the game agrees.

    python tools/belt_live/predict.py rec.jsonl [--order front|...] [--learn N] [--explain K]

Given from the game: items appearing at a line's back (loaders, script feeds) and what a loader into a chest
took (sinks). Everything else is the model's: every item's place every tick, and every splitter crossing
(which output, which tick) and side-load join (which tick, where).

A splitter side's output turn is taken from the first crossing the game shows on it (the state can't be
read): `--learn N` lets the model look at the game for the first N ticks only (default: until every side
that ever crosses has crossed once is reported, but looked up whenever needed).
"""
from __future__ import annotations

import argparse
import collections
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import det  # noqa: E402
import model  # noqa: E402
import topo  # noqa: E402


FAR_LIMIT = [63]


def wire(T, M):
    """Splitters, sinks and side-loads of a recording's segments. Returns (splitters, info)."""
    r = T.rec
    L = r.lanes
    by_unit = collections.defaultdict(dict)
    for j, m in enumerate(L, 1):
        if m[2] == "splitter":
            by_unit[m[0]][m[5]] = T.seg_of[j].id
    sps = []
    for unit, ls in by_unit.items():
        ins = {((k - 1) // 2, (k - 1) % 2): ls[k] for k in (1, 2, 3, 4) if k in ls}
        outs = {((k - 5) // 2, (k - 5) % 2): ls[k] for k in (5, 6, 7, 8) if k in ls}
        sp = M.splitter(unit, ins, outs)
        m = next(m for m in L if m[0] == unit)
        pr = m[12] if len(m) > 12 and m[12] else None
        if pr:
            sp.set_prio(pr[0], pr[1], pr[2])
        sps.append(sp)
    sides = []
    for s in T.segs:
        f = L[s.lanes[0] - 1]
        if f[2] == "loader-1x1" or f[2] == "loader":
            if f[3] == "input":
                M.sink(s.id)
            continue
        if M.segs[s.id].end != "dead":
            continue
        # a line that ends beside another belt's lane: a side-load
        fx, fy = f[7]
        best = None
        for j, m in enumerate(L, 1):
            if m[0] == f[0] or m[2] not in ("transport-belt", "underground-belt"):
                continue
            if (m[2] == "underground-belt" and m[5] > 2) or (m[2] == "transport-belt" and m[6] != 256):
                continue  # (an underground's hidden lanes; a curve's)
            ex, ey = m[7]
            nx, ny = m[9]
            vx, vy = ex - nx, ey - ny
            n2 = vx * vx + vy * vy
            if not n2:
                continue
            u = ((fx - nx) * vx + (fy - ny) * vy) / n2
            if not 0.05 < u < 0.95:
                continue
            px, py = nx + vx * u, ny + vy * u
            d = ((fx - px) ** 2 + (fy - py) ** 2) ** 0.5
            if d < 140 and (best is None or d < best[0]):
                best = (d, j, abs(ex - fx) if abs(vx) > abs(vy) else abs(ey - fy))
        if best:
            sides.append((s.id, best[1], best[2], best[0]))
    # the lane of a side belt further from the main lane's back (nearer its front) has N one less, limit 61
    by_main = collections.defaultdict(list)
    for sid, j, at, d in sides:
        ms = T.seg_of[j]
        by_main[(ms.id, j)].append((ms.off[j] + at, sid))
    for (mid, j), lst in by_main.items():
        lst.sort()
        for n, (N, sid) in enumerate(lst):
            m = L[j - 1]
            # (onto an underground exit the lane that gets in is the one nearer the front, alone or not)
            if (len(lst) > 1 and n == 0) or (m[2] == "underground-belt" and m[3] == "output"):
                M.side(sid, mid, N - 1, FAR_LIMIT[0])
            else:
                M.side(sid, mid, N, 63, T.seg_of[j].off[j] if m[2] == "underground-belt" else -1)
    return sps


def static_order(M):
    return _order(M)


def _order(M):
    """Each segment after the segments its items go on into (main lines before side lines, a splitter's
    outputs before its inputs)."""
    order, seen = [], set()

    def visit(s):
        if s.id in seen:
            return
        seen.add(s.id)
        if s.end == "side":
            visit(s.main)
        elif s.end == "split":
            sp, h, sd = s.split
            for hh in (0, 1):
                if sp.outs[hh][sd] is not None:
                    visit(sp.outs[hh][sd])
            # (both inputs of the side wait for the outputs of the other's splitter too: they are stepped together)
        order.append(s)

    for s in sorted(M.segs.values(), key=lambda s: s.id):
        visit(s)
    return order


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("rec")
    ap.add_argument("--explain", type=int, default=5)
    ap.add_argument("--ticks", type=int, default=0)
    ap.add_argument("--skip", type=int, default=0, help="start from the recording's tick N (after a build's first ticks)")
    ap.add_argument("--mode", default="free", choices=["free", "step"])
    ap.add_argument("--json", action="store_true", help="a last line of JSON with the numbers")
    ap.add_argument("--learn", type=int, default=-1, help="free mode: for the first N ticks every tick starts from the game's "
                    "state and each splitter side's turns are taken from the game's lone crossings (default: until every "
                    "side that ever crosses has shown one)")
    a = ap.parse_args()
    r = det.load(a.rec)
    if a.skip:
        r.ticks, r.rows = r.ticks[a.skip:], r.rows[a.skip:]
    T = topo.V2Topo(r)
    M = model.Model(T)
    sps = wire(T, M)
    for sp in sps:
        sp.out_turn = [None, None]
    order = static_order(M)
    W = T.where()
    n = len(r.rows) if not a.ticks else min(len(r.rows), a.ticks + 1)
    M.load(T.items(r.rows[0]))
    for row in r.rows:
        for its in row.values():
            for uid, pos, cnt, nid in its:
                M.kind[uid] = r.names[nid - 1]
    M.game_next = None
    seg_ids = list(M.segs)
    right = wrong = 0
    first_bad = None
    shown = 0
    out_segs = {sp.outs[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
    game_x = {}   # uid -> (tick, unit, side, out half) the game's crossings
    in_segs = {sp.ins[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}
    # the game's crossings per tick index: {(unit, side): [(in half, out half)]}
    gx = collections.defaultdict(lambda: collections.defaultdict(list))
    ever = set()
    for i in range(1, n):
        for u, (sg, p) in W[i].items():
            o = W[i - 1].get(u)
            if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                sp, sd, h = out_segs[sg]
                gx[i][(sp.unit, sd)].append((in_segs[o[0]][2], h))
                ever.add((sp.unit, sd))
    known = set()
    learn_until = a.learn if a.learn >= 0 else None
    learned_at = None
    by_unit = {sp.unit: sp for sp in sps}
    for i in range(1, n):
        now = r.ticks[i]
        syncing = (learn_until is None and known != ever) or (learn_until is not None and i <= learn_until)
        learning = a.mode == "free" and syncing
        if a.mode == "step" or learning:
            M.load(T.items(r.rows[i - 1]))
        if a.mode == "free" and not learning and learned_at is None:
            learned_at = i
            M.load(T.items(r.rows[i - 1]))  # the one observation the prediction starts from
            right = wrong = 0
            first_bad = None
            for sp in sps:
                sp.log = []
            game_x.clear()
        gn = W[i]
        M.game_next = gn
        have = set()
        done = set()
        for s in order:
            if s.id in done:
                continue
            if s.end == "split":
                # a splitter side's two inputs together, the one an item didn't cross from last first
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
        for s in M.segs.values():
            s.items.sort()
            for it in s.items:
                have.add(it[1])
        if syncing:
            for (unit, sd), xs in gx[i].items():
                if len(xs) == 1:
                    sp = by_unit[unit]
                    sp.last_in[sd], sp.out_turn[sd] = xs[0][0], 1 - xs[0][1]
                    known.add((unit, sd))
        # the game's crossings this tick
        for u, (sg, p) in gn.items():
            o = W[i - 1].get(u)
            if o and o[0] != sg and sg in out_segs:
                sp, sd, h = out_segs[sg]
                game_x[(u, sp.unit)] = (now, sp.unit, sd, h)
        # what the game put on: items it has that were nowhere last tick
        prev = W[i - 1]
        for u, (sg, p) in gn.items():
            if u not in prev and u not in have:
                M.segs[sg].items.append([p, u, -1])
                M.segs[sg].items.sort()
        # compare
        mine = {}
        for s in M.segs.values():
            for it in s.items:
                mine[it[1]] = (s.id, it[0])
        bad = [(u, g, mine.get(u)) for u, g in gn.items() if mine.get(u) != g]
        right += len(gn) - len(bad)
        wrong += len(bad)
        if bad and first_bad is None:
            first_bad = now
        if bad and shown < a.explain:
            shown += 1
            print("tick %d: %d items off; e.g. %s" % (now, len(bad), ["%d game S%d@%d model %s" % (u % 100000, g[0], g[1], m and "S%d@%d" % m) for u, g, m in bad[:4]]))
    # crossings
    mx = {}
    for sp in sps:
        for (t, sd, half, h, u) in sp.log:
            mx[(u, sp.unit)] = (t, sp.unit, sd, h)
    same = sum(1 for u, g in game_x.items() if mx.get(u) == g)
    out_ok = sum(1 for u, g in game_x.items() if u in mx and mx[u][3] == g[3])
    late = collections.Counter((mx[u][0] - g[0]) for u, g in game_x.items() if u in mx and mx[u] != g)
    if a.mode == "free":
        print("turns learned over the first %s ticks (%d splitter sides)" % (learned_at, len(ever)))
    print("%s: %d ticks, %d item-ticks right, %d wrong (%.4f%%); first wrong tick %s (tick %d of the run)" % (
        a.mode, n - (learned_at or 1), right, wrong, 100.0 * wrong / max(1, right + wrong), first_bad,
        (first_bad - r.ticks[0]) if first_bad else -1))
    print("crossings: game %d, model %d; same output and tick %d (%.3f%%); same output %d; tick offsets of the rest %s" % (
        len(game_x), len(mx), same, 100.0 * same / max(1, len(game_x)), out_ok, dict(late.most_common(6))))
    # side-load joins: the tick an item first shows on a main segment having been on a side segment
    side_ids = {s.id: s.main.id for s in M.segs.values() if s.end == "side"}
    joins = sum(1 for i in range((learned_at or 1), n) for u, (sg, p) in W[i].items()
                if (W[i - 1].get(u) or (None,))[0] in side_ids and side_ids[W[i - 1][u][0]] == sg)
    # (split_quiet) Each splitter side on its own: its crossings in the game's order, and the first one the model has
    # otherwise (which crossing of that side, how many ticks after the one observation, and why).
    sides = {}
    t_start = r.ticks[learned_at or 1]
    for (u, unit), g in sorted(game_x.items(), key=lambda kv: (kv[1][0], kv[0][0])):
        sd = sides.setdefault("%d:%d" % (unit, g[2]), {"n": 0, "first": None, "wrong": 0, "last_tick": 0})
        sd["n"] += 1
        sd["last_tick"] = g[0] - t_start
        m = mx.get((u, unit))
        if m != g:
            sd["wrong"] += 1
            if sd["first"] is None:
                cause = "not crossed in the model" if m is None else ("output" if m[3] != g[3] else "tick %+d" % (m[0] - g[0]))
                sd["first"] = {"crossing": sd["n"], "ticks": g[0] - t_start, "cause": cause}
    if a.json:
        import json
        print(json.dumps({"mode": a.mode, "ticks": n - (learned_at or 1), "item_ticks": right + wrong, "wrong": wrong,
                          "first_wrong": (first_bad - r.ticks[0]) if first_bad else None, "learned_at": learned_at,
                          "crossings": len(game_x), "crossings_exact": same, "crossings_output": out_ok, "joins": joins,
                          "splitter_sides": len(ever), "sides": sides}))
    return wrong


if __name__ == "__main__":
    main()
