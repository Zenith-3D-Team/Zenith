#!/usr/bin/env python3
"""Splitter input priority on backed-up belts, measured in the game (task lt-v2-prio).

Records, on a scratch headless Factorio 2.1 server (tools/belt_live/det.py with its own data folder
art-src/belt-v2/inprio/ and ports 38110 / 38111, never the owner's saves or server), every lane every tick for
these layouts, each with input priority none, left and right from the start, and toggled mid-run
(none -> left -> right -> none, each change a mark in the recording):

  dead    two input belts, both packed, into a splitter with no output belts (Belt Lab's
          splitter_priority_deadend after its output belt is mined): a full dead end
  drain   the same with output belts into chests that a script empties now and then (backed up, moving)
  tj      the drain layout with a side-load T-junction onto the right input belt, all three fed (backed up)
  slow    output belts with no chests, one front item taken now and then (outputs full, one slot freed at a time)

--prios also takes seq / seq2: ten changes 300 ticks apart (none, left, right in two orders).

    python tools/belt_live/v2/inprio_measure.py [--only dead,tj] [--ticks 900] [--keep]

Recordings go to art-src/belt-v2/inprio/<layout>_<prio>.jsonl (git-ignored). Score them against the Lines
engine with tools/belt_live/lines_replay.py --predict <rec> (marks changing the priority become set_side_config events).
"""
from __future__ import annotations

import argparse
import json
import pathlib
import re
import sys

HERE = pathlib.Path(__file__).resolve().parent
BELT_LIVE = HERE.parent
TOOLS = BELT_LIVE.parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(BELT_LIVE))
sys.path.insert(0, str(TOOLS))

import common  # noqa: E402

GAME_PORT, RCON_PORT = 38110, 38111

# Inputs ia (y -1) and ib (y 0), x 0..9 going east, each fed by an infinity chest through a loader at x -1; the
# splitter at x 10 over both rows.
BASE = r"""
run(0, -1, 10, "e", "transport-belt", "ia")
run(0, 0, 10, "e", "transport-belt", "ib")
source(-1, -1, "e", "iron-plate")
source(-1, 0, "e", "copper-plate")
local sp = put("splitter", 10.5, 0, "e", {centre = true, name = "sp"})
if P.inprio then sp.splitter_input_priority = P.inprio end
"""

OUTPUTS = r"""
run(11, -1, 4, "e", "transport-belt")
run(11, 0, 4, "e", "transport-belt")
local _, c1 = sink(15, -1, "e", "chest", nil, "box1")
local _, c2 = sink(15, 0, "e", "chest", nil, "box2")
c1.get_inventory(defines.inventory.chest).set_bar(2)
c2.get_inventory(defines.inventory.chest).set_bar(2)
every(23, "if rnd('d1', 3) == 0 then E.box1.get_inventory(defines.inventory.chest).clear() end")
every(29, "if rnd('d2', 3) == 0 then E.box2.get_inventory(defines.inventory.chest).clear() end")
"""

# output belts with no chest: a script takes one output lane's front item now and then, so the outputs stand full
# and free one slot at a time (both inputs wait for it: the order the inputs go in is seen)
SLOW = r"""
run(11, -1, 4, "e", "transport-belt", "o1")
run(11, 0, 4, "e", "transport-belt", "o2")
every(7, "local k = rnd('t', 4) if rnd('g', 3) == 0 then take_front(k < 2 and E.o1_end or E.o2_end, k % 2 + 1) end")
"""

# a side belt going north from (5, 4) onto ib's tile (5, 0): a side-load T-junction on the right input
TJ = r"""
run(5, 3, 3, "n", "transport-belt", "side")
source(5, 4, "n", "steel-plate")
"""

LAYOUTS = {
    "dead": BASE,
    "drain": BASE + OUTPUTS,
    "tj": BASE + OUTPUTS + TJ,
    "slow": BASE + SLOW,
}

# prios "seq" / "seq2": longer sequences of changes (offset from the recording's start, value)
SEQS = {
    "seq": ((300, "left"), (600, "none"), (900, "right"), (1200, "none"), (1500, "left"), (1800, "right"),
            (2100, "none"), (2400, "right"), (2700, "left"), (3000, "none")),
    "seq2": ((300, "right"), (600, "none"), (900, "left"), (1200, "none"), (1500, "right"), (1800, "left"),
             (2100, "none"), (2400, "left"), (2700, "right"), (3000, "none")),
}


def toggles(warm: int, ticks: int, seq=None) -> str:
    """none -> left -> right -> none at quarters of the recording (ticks counted from the scene's build), or `seq`."""
    q = ticks // 4
    steps = seq or ((q, "left"), (2 * q, "right"), (3 * q, "none"))
    out = []
    for k, v in steps:
        out.append("at(game.tick + %d, \"E.sp.splitter_input_priority = '%s'\")" % (warm + k, v))
    return "\n".join(out)


PRIO_RE = re.compile(r"splitter_input_priority\s*=\s*'(\w+)'")


def cut(rec: str, first: int, count: int, out: str) -> None:
    """A piece of a recording as tools/belt_sim/record.py's JSON (lines_replay.py reads it), with the priority in
    force at its first tick written into the splitter's lane records and the changes inside it kept as marks."""
    common.configure_g1_det(38100, 38101)
    import det  # noqa: E402
    r = det.load(rec)
    i0 = r.ticks.index(first)
    ticks = r.ticks[i0:i0 + count]
    prio = None
    marks = []
    for t, text in r.marks:
        m = PRIO_RE.search(str(text))
        if not m:
            continue
        if t < first:
            prio = m.group(1)
        elif t <= ticks[-1]:
            marks.append([t, text])
    lanes = json.loads(json.dumps(r.lanes))
    if prio is not None:
        for m in lanes:
            if m[2] == "splitter" and len(m) > 12 and m[12]:
                m[12][0] = prio
    rows = []
    for t, d in zip(ticks, r.rows[i0:i0 + count]):
        row = [t]
        for j in sorted(d):
            for uid, pos, cnt, nid in d[j]:
                row += [j, uid, pos, cnt, nid]
        rows.append(row)
    pathlib.Path(out).write_text(json.dumps({"sample": "tick", "lanes": lanes, "ticks": rows, "names": r.names,
                                             "rows": len(rows), "marks": marks}, separators=(",", ":")))


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--only", default="", help="layouts (dead, drain, tj, slow)")
    ap.add_argument("--prios", default="none,left,right,toggle")
    ap.add_argument("--ticks", type=int, default=900)
    ap.add_argument("--warm", type=int, default=900, help="ticks run before recording (belts back up)")
    ap.add_argument("--keep", action="store_true", help="leave the server running")
    ap.add_argument("--cut", nargs=4, metavar=("REC", "FIRST_TICK", "COUNT", "OUT"),
                    help="write a piece of a recording (no server): client/tests/data/belt_inprio_clear.json")
    a = ap.parse_args()
    if a.cut:
        cut(a.cut[0], int(a.cut[1]), int(a.cut[2]), a.cut[3])
        return 0
    det = common.configure_g1_det(38100, 38101)  # paths below replace G1's; ports too
    base = common.main_checkout() / "art-src" / "belt-v2" / "inprio"
    base.mkdir(parents=True, exist_ok=True)
    det.BASE, det.DATA, det.STATE = base, base / "scratch-data", base / "server.json"
    det.GAME_PORT, det.RCON_PORT = GAME_PORT, RCON_PORT
    srv = det.Server()
    srv.start(fresh=True)
    try:
        only = [x for x in a.only.split(",") if x] or list(LAYOUTS)
        for name in only:
            for prio in [x for x in a.prios.split(",") if x]:
                p = "nil" if prio in ("none", "toggle") or prio in SEQS else "'%s'" % prio
                pre = "P = {inprio = %s}" % p
                scene = LAYOUTS[name]
                ticks = a.ticks
                if prio == "toggle":
                    scene += "\n" + toggles(a.warm, a.ticks)
                elif prio in SEQS:
                    ticks = max(ticks, SEQS[prio][-1][0] + 300)
                    scene += "\n" + toggles(a.warm, ticks, SEQS[prio])
                out = base / ("%s_%s.jsonl" % (name, prio))
                srv.scene(scene, ticks, out, warm=a.warm, pre=pre, area="{{-3, -3}, {17, 6}}")
                print("recorded", out, flush=True)
    finally:
        if not a.keep:
            srv.stop()
    return 0


if __name__ == "__main__":
    sys.exit(main())
