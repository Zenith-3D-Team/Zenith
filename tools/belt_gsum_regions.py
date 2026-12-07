#!/usr/bin/env python3
"""The client's lane-group summary compares (`--belt-verify-summary-log=detail`, belt_groups.gd: `[belt-gsum-r] tick gid
cause outcome x y n ours/theirs lanes L` lines) by belt truth track region (tools/belt_truth_track.py REGIONS, a group by
its front lane's first point) and outcome, from one or more client logs (a belt_truth.py run folder's godot.log).

    python tools/belt_gsum_regions.py <godot.log> [...] [--json out.json]

Counts only what the client logged; a summary is late when the simulation had passed its tick (never a mismatch).
"""
from __future__ import annotations

import argparse
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import belt_truth_track as T  # noqa: E402

OUTCOMES = ("agree", "agree_read", "mismatch", "mismatch_read", "late", "unknown", "nogroup")


def region_of(x, y):
    for name, (_, (x0, y0, x1, y1), _) in T.REGIONS.items():
        if x0 - 1 <= x <= x1 + 1 and y0 - 1 <= y <= y1 + 1:
            return name
    return "other"


def tally(paths):
    out = {}
    for p in paths:
        for line in pathlib.Path(p).read_text(encoding="utf-8", errors="replace").splitlines():
            if not line.startswith("[belt-gsum-r] "):
                continue
            w = line.split()
            try:
                cause, what, x, y = w[3], w[4], float(w[5]), float(w[6])
            except (IndexError, ValueError):
                continue
            r = out.setdefault(region_of(x, y), {}).setdefault(cause, {})
            r[what] = r.get(what, 0) + 1
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("logs", nargs="+")
    ap.add_argument("--json", default="")
    a = ap.parse_args()
    t = tally(a.logs)
    print("%-16s %-6s %7s %7s %7s %7s %6s  %s" % ("region", "kind", "n", "agree%", "mism%", "of them", "late%", "detail"))
    for region in sorted(t):
        for cause in sorted(t[region]):
            c = t[region][cause]
            n = sum(c.values())
            compared = sum(c.get(k, 0) for k in ("agree", "agree_read", "mismatch", "mismatch_read"))
            agree = c.get("agree", 0) + c.get("agree_read", 0)
            mism = c.get("mismatch", 0) + c.get("mismatch_read", 0)
            pct = lambda v, d: (100.0 * v / d) if d else 0.0
            print("%-16s %-6s %7d %6.1f%% %6.1f%% %7d %5.1f%%  %s" % (
                region, cause, n, pct(agree, compared), pct(mism, compared), compared, pct(c.get("late", 0), n),
                " ".join("%s=%d" % (k, c[k]) for k in OUTCOMES if c.get(k))))
    if a.json:
        pathlib.Path(a.json).write_text(json.dumps(t, indent=1))


if __name__ == "__main__":
    main()
