#!/usr/bin/env python3
"""The tier-join rule against a belt truth recording (belt v2 stage 2, plan step 0; D6).

lines_v2.cpp `tier_join_overflow` carries an item's leftover step over a speed change at the new speed (floored; 0 ->
the new belt's whole speed). Fitted on belts only (G1: 16 tier pairs, 224 crossings). M1's bus replay had 977
item-ticks off at "crossings into turbo splitter inputs", so this tool finds every crossing between two lanes the
truth links (`outs`) and compares where the item first stands on the new lane with the rule, by the kinds of the two
lanes (belt, splitter input/output, underground, ...) and their speeds. It only reads the recording.

    python tools/belt_live/v2/tier_join_check.py [art-src/belt-fixtures/bus-stand-owner-1080/bt_save] [--show N]

Places are from the lane's front (the game's), 1/256 tile; an item leaving lane a had nw = place - speed(a) < 0.
Predicted place on lane b: len(b) + rule(nw), then never nearer than 64 to the hindmost other item of b this tick.
"""
from __future__ import annotations

import argparse
import collections
import json
import pathlib
import sys

HERE = pathlib.Path(__file__).resolve().parent
BELT_LIVE = HERE.parent
sys.path.insert(0, str(BELT_LIVE.parent))
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(BELT_LIVE))
import model  # noqa: E402
import belt_truth_compare as btc  # noqa: E402
import corpus  # noqa: E402

GAP = 64


def tier_join_overflow(nw: int, frm: int, to: int) -> int:
    """lines_v2.cpp Engine::tier_join_overflow, line for line."""
    if frm <= 0 or to <= 0 or frm == to or nw >= 0:
        return nw
    left = -nw
    entered = (left * to) // frm
    if entered == 0:
        entered = to
    return -entered


def plain(nw: int, frm: int, to: int) -> int:
    return nw


def kind(m) -> str:
    typ, li = m[6], int(m[2])
    if typ == "splitter":
        return "splitter-in" if li <= 4 else "splitter-out"
    if typ == "underground-belt":
        return "ug-hidden" if li > 2 else "ug"
    if typ == "transport-belt":
        return "belt"
    return typ


def run(base: pathlib.Path, show: int = 0) -> dict:
    meta = json.loads(base.with_name(base.name + "_lanes.json").read_text())
    lines = {int(m[0]): m for m in meta["lines"]}
    outs = {j: set(o) for j, o in enumerate(meta["outs"], 1) if o}
    ticks, _first, _names = btc.read_truth(base.with_name(base.name + "_truth.jsonl.gz"))
    ts = sorted(ticks)
    spd = {j: round(float(m[5]) * 256) for j, m in lines.items()}
    ln = {j: round(float(m[4]) * 256) for j, m in lines.items()}
    prev = {}
    stats = collections.defaultdict(lambda: collections.Counter())
    samples = collections.defaultdict(list)
    for t in ts:
        row = ticks[t]
        cur = {uid: (int(j), round(p * 256)) for j, uid, p in row}
        by_lane = collections.defaultdict(list)
        for uid, (j, p) in cur.items():
            by_lane[j].append((p, uid))
        for uid, (j, p) in cur.items():
            o = prev.get(uid)
            if not o or o[0] == j or j not in outs.get(o[0], ()):
                continue
            a, b = o[0], j
            nw = o[1] - spd[a]
            key = (kind(lines[a]), kind(lines[b]), spd[a], spd[b])
            hind = max([q for q, u in by_lane[b] if u != uid], default=None)
            res = {}
            for name, rule in (("rule", tier_join_overflow), ("plain", plain)):
                # (a splitter's inside crossing, input -> output, lands SPLIT_IN further in: model.py's rule, not a tier join)
                inner = key[0] == "splitter-in" and key[1] == "splitter-out"
                at = ln[b] - (model.SPLIT_IN if inner else 0) + rule(nw, spd[a], spd[b])
                if hind is not None:
                    at = max(at, hind + GAP)
                res[name] = at
            c = stats[key]
            c["n"] += 1
            c["rule_ok"] += res["rule"] == p
            c["plain_ok"] += res["plain"] == p
            c["blocked"] += hind is not None and res["rule"] == hind + GAP
            if res["rule"] != p and len(samples[key]) < show:
                samples[key].append(f"t={t} u={uid} nw={nw} game={p} rule={res['rule']} plain={res['plain']} hind={hind} len_b={ln[b]}")
        prev = cur
    return {"stats": stats, "samples": samples}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("base", nargs="?", default="")
    ap.add_argument("--show", type=int, default=0)
    ap.add_argument("--json", default="")
    a = ap.parse_args()
    base = pathlib.Path(a.base) if a.base else corpus.main_checkout() / "art-src" / "belt-fixtures" / "bus-stand-owner-1080" / "bt_save"
    r = run(base, a.show)
    tot = collections.Counter()
    print(f"{'from':13s} {'to':13s} {'sp_a':>5s} {'sp_b':>5s} {'cross':>7s} {'rule ok':>8s} {'plain ok':>9s} {'blocked':>8s}")
    for key in sorted(r["stats"], key=lambda k: (k[0] + k[1], k[2], k[3])):
        c = r["stats"][key]
        tag = "" if key[2] == key[3] else "  (tier change)"
        print(f"{key[0]:13s} {key[1]:13s} {key[2]:5d} {key[3]:5d} {c['n']:7d} {c['rule_ok']:8d} {c['plain_ok']:9d} {c['blocked']:8d}{tag}")
        for s in r["samples"][key]:
            print("     " + s)
        tot.update(c)
    print(f"TOTAL cross {tot['n']} rule ok {tot['rule_ok']} plain ok {tot['plain_ok']}")
    if a.json:
        pathlib.Path(a.json).write_text(json.dumps({"|".join(map(str, k)): dict(v) for k, v in r["stats"].items()}, indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
