#!/usr/bin/env python3
"""What keeps and what loses a splitter's hidden turns: one splitter recorded in phases with something done
to it between them (tools/belt_live/det.py's server must be up).

    python tools/belt_live/events.py [--ticks 1500] [--out art-src/belt-det/events]

Per phase boundary and lane side: the turn the last crossings before it leave (the next item's output: the
half the last item didn't take; the next input to go first: the one that didn't cross last), and what the
first crossings after it show. "kept" when they agree.
"""
from __future__ import annotations

import argparse
import collections
import pathlib
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import det  # noqa: E402
import topo  # noqa: E402

SCENE = r"""
run(0, -1, 10, "e", "transport-belt", "ia")
run(0, 0, 10, "e", "transport-belt", "ib")
put("splitter", 10.5, 0, "e", {centre = true, name = "sp"})
run(11, -1, 6, "e", "transport-belt", "oa")
run(11, 0, 6, "e", "transport-belt", "ob")
sink(17, -1, "e")
sink(17, 0, "e")
V.rate = 9
V.feed = 1
every(1, "if V.feed == 1 then for k = 1, 4 do if rnd('f' .. k, 100) < V.rate then feed(k <= 2 and E.ia or E.ib, (k - 1) % 2 + 1, 'iron-plate') end end end")
"""

REBUILD = ("local p, d = E.sp.position, E.sp.direction E.sp.destroy() "
           "E.sp = S.create_entity({name = 'splitter', position = p, direction = d, force = game.forces.player})")
ACTIONS = [
    ("nothing (control)", ""),
    ("a belt built far away", "put('transport-belt', 60, 60, 'e')"),
    ("a belt built and removed behind an input belt", "local b = put('transport-belt', -1, -1, 'e') b.destroy()"),
    ("an input belt extended at its back (kept)", "put('transport-belt', -1, 0, 'e')"),
    ("an output belt's tile replaced by a faster belt", "put('fast-transport-belt', 13, -1, 'e', {fast_replace = true})"),
    ("output priority set and cleared", "E.sp.splitter_output_priority = 'left' E.sp.splitter_output_priority = 'none'"),
    ("input priority set and cleared", "E.sp.splitter_input_priority = 'right' E.sp.splitter_input_priority = 'none'"),
    ("filter set and cleared", "E.sp.splitter_filter = {name = 'copper-plate'} E.sp.splitter_filter = nil"),
    ("the splitter rotated four times (back as it was)", "for i = 1, 4 do E.sp.rotate() end"),
    ("the splitter upgraded to a fast splitter", "local p, d = E.sp.position, E.sp.direction E.sp = S.create_entity({name = 'fast-splitter', "
     "position = p, direction = d, force = game.forces.player, fast_replace = true, spill = false})"),
    ("the splitter removed and built again", REBUILD),
    ("the splitter removed and built again (2)", REBUILD),
    ("the splitter removed and built again (3)", REBUILD),
    ("feeds stopped for the whole phase before (lines empty, asleep)", "V.feed = 1"),
]


def crossings(path):
    """[(tick, side, in half, out half)] in order, and per side the splitter's segments."""
    r = det.load(path)
    T = topo.Topo(r)
    unit = next(m[0] for m in r.lanes if m[2] == "splitter")
    sl = {m[5]: T.seg_of[j].id for j, m in enumerate(r.lanes, 1) if m[0] == unit}
    ins = {sl[k]: ((k - 1) // 2, (k - 1) % 2) for k in (1, 2, 3, 4)}
    outs = {sl[k]: ((k - 5) // 2, (k - 5) % 2) for k in (5, 6, 7, 8)}
    W = T.where()
    xs = []
    for i in range(1, len(W)):
        for u, (sg, p) in W[i].items():
            o = W[i - 1].get(u)
            if o and sg in outs and o[0] in ins:
                xs.append((r.ticks[i], outs[sg][1], ins[o[0]][0], outs[sg][0]))
    return xs


def state_after(xs, side):
    """(out turn, last input) the crossings leave on a side, None where a tick with two crossings hides it."""
    turn = last_in = None
    by_tick = collections.defaultdict(list)
    for t, sd, hi, ho in xs:
        if sd == side:
            by_tick[t].append((hi, ho))
    for t in sorted(by_tick):
        v = by_tick[t]
        if len(v) == 1:
            turn, last_in = 1 - v[0][1], v[0][0]
        elif turn is not None:
            first = next((x for x in v if x[1] == turn), None)
            last_in = (1 - first[0]) if first else None
        else:
            last_in = None
    return turn, last_in


def first_shown(xs, side, turn, last_in):
    """Whether a phase's first crossings on a side are what (turn, last_in) says: (verdict text, kept or None)."""
    by_tick = collections.defaultdict(list)
    for t, sd, hi, ho in xs:
        if sd == side:
            by_tick[t].append((hi, ho))
    if not by_tick:
        return "no crossing", None
    v = by_tick[min(by_tick)]
    if len(v) == 1:
        hi, ho = v[0]
        if turn is None:
            return "first item took output %d from input %d (turn not known before)" % (ho, hi), None
        return "first item took output %d from input %d" % (ho, hi), ho == turn
    took = {hi: ho for hi, ho in v}
    if turn is None or last_in is None:
        return "two crossed at once: input 0 -> output %s, input 1 -> output %s (turns not known before)" % (took.get(0), took.get(1)), None
    return "two crossed at once: input 0 -> output %s, input 1 -> output %s" % (took.get(0), took.get(1)), took.get(1 - last_in) == turn


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--ticks", type=int, default=1500)
    ap.add_argument("--out", default=str(det.BASE / "events"))
    a = ap.parse_args()
    s = det.Server()
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    s.lua("game.speed = 1")
    s.lua("surface(true)")
    s.lua(det.HELPERS)
    s.lua(SCENE)
    n = a.ticks
    stamp = int(time.time())
    names = ["ev_%d_%d.jsonl" % (stamp, k) for k in range(len(ACTIONS))]
    lines = ["local t0 = game.tick + 400"]
    for k, (label, code) in enumerate(ACTIONS):
        extra = ""
        if k + 1 < len(ACTIONS) and ACTIONS[k + 1][0].startswith("feeds stopped"):
            extra = " V.feed = 0"
        lines.append('at(t0 + %d, [[%s%s record("%s", %d)]])' % (k * n, code, extra, names[k], n - 1))
    s.lua("\n".join(lines))
    s.lua("game.speed = 60")
    so = det.DATA / "script-output"
    deadline = time.time() + len(ACTIONS) * n / 60.0 * 3 + 300
    while not (so / (names[-1] + ".done")).exists():
        if time.time() > deadline:
            raise SystemExit("no recording")
        time.sleep(1)
    s.lua("game.speed = 1")
    time.sleep(0.5)
    prev = None
    print("%-62s %-6s %s" % ("between phases", "side", "turns before -> shown after"))
    for k, (label, code) in enumerate(ACTIONS):
        src = so / names[k]
        dst = out / ("phase%02d.jsonl" % k)
        dst.unlink(missing_ok=True)
        src.replace(dst)
        (so / (names[k] + ".done")).unlink(missing_ok=True)
        xs = crossings(dst)
        for side in (0, 1):
            turn, last_in = state_after(prev, side) if prev is not None else (None, None)
            text, kept = first_shown(xs, side, turn, last_in)
            print("%-62s %-4d turn before: next output %s, last input %s -> %s: %s" % (
                label if prev is not None else "(scene built)", side, turn, last_in, text,
                "-" if kept is None else "KEPT" if kept else "LOST"))
        prev = xs


if __name__ == "__main__":
    main()
