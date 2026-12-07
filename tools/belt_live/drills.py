#!/usr/bin/env python3
"""Mining drills against their belts, from scenes/drills.lua's two files (the drills' progress, productivity
progress and status every tick; the lanes' recording): `python tools/belt_live/drills.py <folder>` with
drills.txt, lanes.jsonl, info.json and status.json in it. Per drill: the progress step a tick and whether a
wrap carries its rest, the tick an item shows on the belt against the wrap, where it shows (lane and place),
the productivity bar's items, and what a taken spot does."""
from __future__ import annotations

import collections
import json
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import det  # noqa: E402


def main():
    d = pathlib.Path(sys.argv[1])
    info = {r[0]: r for r in json.loads((d / "info.json").read_text())}
    status = json.loads((d / "status.json").read_text())
    prog = collections.defaultdict(list)
    for line in (d / "drills.txt").read_text().split("\n"):
        f = line.split()
        if len(f) == 5:
            prog[f[1]].append((int(f[0]), float(f[2]), float(f[3]), int(f[4])))
    r = det.load(d / "lanes.jsonl")
    # every item's first sight: uid -> (tick, lane, pos, name), and whether it was at a line's back (a feeder's)
    first = {}
    seen_prev = set()
    for t, row in zip(r.ticks, r.rows):
        now = set()
        for j, its in row.items():
            for uid, pos, cnt, nid in its:
                now.add(uid)
                if uid not in first:
                    first[uid] = (t, j, pos, r.names[nid - 1], cnt)
    t_rec0 = r.ticks[0]
    for name, rows in prog.items():
        unit, dx, dy = info[name][1], info[name][2], info[name][3]
        # the lanes whose middle is within a tile of the drop position
        near = []
        for j, m in enumerate(r.lanes, 1):
            mx, my = m[8][0] / 256.0, m[8][1] / 256.0
            if abs(mx - dx) < 0.75 and abs(my - dy) < 0.75:
                near.append(j)
        steps = collections.Counter()
        wraps, bwraps = [], []
        for (t0, p0, b0, s0), (t1, p1, b1, s1) in zip(rows, rows[1:]):
            if p1 < p0:
                wraps.append((t1, p0, p1))
            else:
                steps[round(p1 - p0, 9)] += 1
            if b1 < b0:
                bwraps.append((t1, b0, b1))
        st = collections.Counter(status.get(str(x[3]), str(x[3])) for x in rows)
        step = max(steps, key=steps.get) if steps else 0
        print("== %s: status %s" % (name, dict(st)))
        print("   progress steps a tick: %s" % {k: v for k, v in steps.most_common(4)})
        # does the wrap carry the rest? p_after == p_before + step - 1
        carry = collections.Counter()
        for t, a, b in wraps:
            carry[round(b - (a + step - 1.0), 7)] += 1
        print("   wraps %d; progress after a wrap minus (before + step - 1): %s; progress just before a wrap: min %.6f max %.6f" % (
            len(wraps), dict(carry.most_common(4)), min((a for t, a, b in wraps), default=0), max((a for t, a, b in wraps), default=0)))
        # items first seen on the near lanes, not at a line's back edge (those are a feeder's)
        mine = sorted((v[0], v[1], v[2], v[3], v[4]) for u, v in first.items() if v[1] in near and v[3] == "iron-ore" and v[0] > t_rec0)
        lag = collections.Counter(); place = collections.Counter()
        wt = [t for t, a, b in wraps if t > t_rec0] + [10 ** 12]
        bt = [t for t, a, b in bwraps if t > t_rec0]
        used = set()
        for t, j, pos, nm, cnt in mine:
            # the latest wrap (main or productivity) at or before this tick
            cand = [(t - w, "ore") for w in wt if w <= t] + [(t - w, "productivity") for w in bt if w <= t]
            if cand:
                dt, kind = min(cand)
                lag[(kind, dt)] += 1
            m = r.lanes[j - 1]
            place[(m[1], m[3], "line %d" % m[5], pos)] += 1
        print("   items first seen near its drop: %d; ticks after the wrap's read: %s" % (len(mine), dict(sorted(lag.items(), key=lambda kv: -kv[1])[:8])))
        print("   where (piece, shape, line, place in 1/256): %s" % dict(place.most_common(6)))
        print("   productivity: wraps %d, step %s" % (len(bwraps), collections.Counter(round(b1 - b0, 9) for (_, _, b0, _), (_, _, b1, _) in zip(rows, rows[1:]) if b1 >= b0).most_common(3)))


if __name__ == "__main__":
    main()
