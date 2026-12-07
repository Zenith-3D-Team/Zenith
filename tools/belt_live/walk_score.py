#!/usr/bin/env python3
"""tools/belt_sim/sim.py (the client's rules in Python) scored on det.py recordings, with and without the walk
and the side-load corrections: item-ticks not where the game has them, free-running from the first tick.

    python tools/belt_live/walk_score.py <folder of .jsonl recordings> [name ...] [--ticks N] [--extra "--split-wake"]

Columns: block (today's rules), walk (--walk), walk + side (--walk --side-rule --side-limit), and each side
switch alone on top of the walk. Headless arithmetic on recordings; nothing is drawn.
"""
from __future__ import annotations

import argparse
import pathlib
import re
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import det  # noqa: E402

SIM = HERE.parent / "belt_sim" / "sim.py"
COLS = [("block", []), ("walk", ["--walk"]), ("walk+limit", ["--walk", "--side-limit"]), ("walk+rule", ["--walk", "--side-rule"]),
        ("walk+side", ["--walk", "--side-rule", "--side-limit"]), ("side only", ["--side-rule", "--side-limit"])]
LINE = re.compile(r"mode (\w+): (\d+) item-ticks where the game has them, (\d+) not")


def score(js, flags, mode="free", ticks=0):
    cmd = [sys.executable, str(SIM), str(js), "--mode", mode] + flags + (["--ticks", str(ticks)] if ticks else [])
    r = subprocess.run(cmd, capture_output=True, text=True)
    m = LINE.search(r.stdout)
    if not m:
        return None
    return int(m.group(3)), int(m.group(2)) + int(m.group(3))


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("folder")
    ap.add_argument("names", nargs="*")
    ap.add_argument("--ticks", type=int, default=0)
    ap.add_argument("--mode", default="free", choices=["free", "step"])
    ap.add_argument("--extra", default="", help="more sim.py switches for every column")
    ap.add_argument("--cols", default="", help="only these columns (comma-separated names)")
    a = ap.parse_args()
    folder = pathlib.Path(a.folder)
    recs = sorted(folder.glob("*.jsonl"))
    if a.names:
        recs = [r for r in recs if r.stem in a.names]
    cols = [c for c in COLS if not a.cols or c[0] in a.cols.split(",")]
    print("%-12s %10s  %s" % ("recording", "item-ticks", "  ".join("%18s" % c[0] for c in cols)))
    for rec in recs:
        js = rec.with_suffix(".json")
        if not js.is_file() or js.stat().st_mtime < rec.stat().st_mtime:
            det.load(rec).to_sim(js)
        out, total = [], 0
        for name, flags in cols:
            sc = score(js, flags + a.extra.split(), a.mode, a.ticks)
            if sc is None:
                out.append("%18s" % "failed")
                continue
            total = sc[1]
            out.append("%9d %7.3f%%" % (sc[0], 100.0 * sc[0] / max(1, sc[1])))
        print("%-12s %10d  %s" % (rec.stem, total, "  ".join(out)), flush=True)


if __name__ == "__main__":
    main()
