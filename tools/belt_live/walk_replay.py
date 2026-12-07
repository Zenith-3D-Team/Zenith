#!/usr/bin/env python3
"""The client's belt simulation (client/tests/belt_sim_replay.gd, headless) on det.py recordings, with the walk and
the side-load switches off and on: item-ticks not where the game has them, free-running from the first tick.

    python tools/belt_live/walk_replay.py <folder of .jsonl recordings> [name ...] [--ticks N] [--native]
        [--extra=--split-wake=off] [--cols off,walk,all] [--late 2,4,6,10 [--late-where side|split|both]]

Columns: off (today), walk (--belt-sim-walk=on), all (walk + --belt-sim-side-rule=on --belt-sim-side-limit=on), and
side (the two side switches without the walk), all-block (all, a late read still aged as one block: --walk-age=off).
--late: one table per delay, the lanes at the side-loads and in front of the splitters read from the recording every 6
ticks and given to the simulation that many ticks late (belt_sim_replay.gd --late-reads); 0 = reads on time.
state: all + --belt-sim-split-state=on; state-reset: that with the replay's --split-reset (a recording that starts
as its splitters are built). --cross: each cell also says how many of the game's crossings the simulation made into
the same output on the same tick, and a line under a state column's row what it marked unpredicted.
--gd by default (belt_sim.gd); --native the C++ twin.
Headless arithmetic on recordings; nothing is drawn.
"""
from __future__ import annotations

import argparse
import os
import pathlib
import re
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(ROOT / "tools"))
import check  # noqa: E402
import det  # noqa: E402

COLS = {"off": [], "walk": ["--belt-sim-walk=on"],
        "all": ["--belt-sim-walk=on", "--belt-sim-side-rule=on", "--belt-sim-side-limit=on"],
        "side": ["--belt-sim-side-rule=on", "--belt-sim-side-limit=on"],
        "walk+rule": ["--belt-sim-walk=on", "--belt-sim-side-rule=on"],
        "walk+limit": ["--belt-sim-walk=on", "--belt-sim-side-limit=on"],
        "all-block": ["--belt-sim-walk=on", "--belt-sim-side-rule=on", "--belt-sim-side-limit=on", "--walk-age=off"],
        "state": ["--belt-sim-walk=on", "--belt-sim-side-rule=on", "--belt-sim-side-limit=on", "--belt-sim-split-state=on"],
        "state-reset": ["--belt-sim-walk=on", "--belt-sim-side-rule=on", "--belt-sim-side-limit=on",
                        "--belt-sim-split-state=on", "--split-reset"]}
LINE = re.compile(r"mode free: (\d+) item-ticks where the game has them, (\d+) not")
CROSS = re.compile(r"crossings: (\d+) in the game; same output (\d+), same output and tick (\d+)")
UNPRED = re.compile(r"unpredicted: (.*)")


def replay(godot, js, flags, ticks, native, log):
    cmd = [godot, "--headless", "--audio-driver", "Dummy", "--path", str(ROOT / "client"), "--log-file", str(log),
           "-s", "res://tests/belt_sim_replay.gd", "--", str(js), "--native" if native else "--gd"] + flags
    if ticks:
        cmd.append("--ticks=%d" % ticks)
    r = subprocess.run(cmd, capture_output=True, text=True)
    m = LINE.search(r.stdout)
    if "SCRIPT ERROR" in r.stdout or "SCRIPT ERROR" in r.stderr:
        return "error"
    if not m:
        return None
    x = CROSS.search(r.stdout)
    u = UNPRED.search(r.stdout)
    return (int(m.group(2)), int(m.group(1)) + int(m.group(2)),
            (int(x.group(1)), int(x.group(2)), int(x.group(3))) if x else None, u.group(1).strip() if u else "")


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("folder")
    ap.add_argument("names", nargs="*")
    ap.add_argument("--ticks", type=int, default=0)
    ap.add_argument("--native", action="store_true")
    ap.add_argument("--extra", default="")
    ap.add_argument("--cols", default="off,walk,all")
    ap.add_argument("--late", default="")
    ap.add_argument("--late-where", default="both")
    ap.add_argument("--cross", action="store_true")
    a = ap.parse_args()
    godot = check.godot_path()
    if not godot:
        raise SystemExit("Godot not found (GODOT, PATH, winget)")
    folder = pathlib.Path(a.folder).resolve()
    recs = sorted(folder.glob("*.jsonl"))
    if a.names:
        recs = [r for r in recs if r.stem in a.names]
    cols = [c for c in a.cols.split(",") if c in COLS]
    logs = ROOT / "art-src" / "walk" / "logs"
    logs.mkdir(parents=True, exist_ok=True)
    delays = [int(x) for x in a.late.split(",") if x != ""] or [None]
    for delay in delays:
        extra = a.extra.split()
        if delay is not None:
            extra += ["--late-reads=%d" % delay, "--late-where=%s" % a.late_where]
            print("reads %d ticks late (%s)" % (delay, a.late_where))
        print("%-12s %10s  %s" % ("recording", "item-ticks", "  ".join("%18s" % c for c in cols)))
        for rec in recs:
            js = rec.with_suffix(".json")
            if not js.is_file() or js.stat().st_mtime < rec.stat().st_mtime:
                det.load(rec).to_sim(js)
            out, total, notes = [], 0, []
            for c in cols:
                sc = replay(godot, js, COLS[c] + extra, a.ticks, a.native, logs / ("replay_%s_%s_%d.log" % (rec.stem, c.replace("+", "_"), os.getpid())))
                if not isinstance(sc, tuple):
                    out.append("%18s" % (sc or "failed"))
                    continue
                total = sc[1]
                cell = "%9d %7.3f%%" % (sc[0], 100.0 * sc[0] / max(1, sc[1]))
                if a.cross and sc[2]:
                    cell += " x %d/%d out %d" % (sc[2][2], sc[2][0], sc[2][1])
                out.append(cell)
                if a.cross and sc[3]:
                    notes.append("    %s: %s" % (c, sc[3]))
            print("%-12s %10d  %s" % (rec.stem, total, "  ".join(out)), flush=True)
            for n in notes:
                print(n, flush=True)


if __name__ == "__main__":
    main()
