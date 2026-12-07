#!/usr/bin/env python3
"""How long does a splitter side stay right with no reads? (belt/split-quiet, docs/BELT-DETERMINISM.md section 13)

    python tools/belt_live/split_quiet.py [--suite <dir of suite.py's recordings>] [--only name,...] [--starts 0,1500,...]

For each recorded layout of tools/belt_live/suite.json (suite.py made the recordings: every item's place every tick, the
game's own), predict.py's model runs from ONE observation, taken at each of --starts ticks into the recording, with
each side's two turns learned from its first lone crossing, and no read after that. Per splitter side: how many of
its crossings the model had right before its first wrong one (and how many ticks that was), and what was wrong
(the output, or the tick by how much). A side with no wrong crossing is counted with the crossings and ticks it ran.
The whole network runs unread here, the belts between the splitters too, so this is the worst case for a side: in the
bridge the belts round it are still read. Writes <out>/results.json and prints a table."""
from __future__ import annotations

import argparse
import collections
import json
import pathlib
import statistics
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--suite", default=str(ROOT / "art-src" / "belt-det" / "suite"))
    ap.add_argument("--only", default="")
    ap.add_argument("--starts", default="0,1500,3000,4500,6000,7500,9000")
    ap.add_argument("--out", default=str(ROOT / "art-src" / "split-quiet"))
    a = ap.parse_args()
    cases = json.loads((HERE / "suite.json").read_text())
    only = {v for v in a.only.split(",") if v}
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    starts = [int(v) for v in a.starts.split(",")]
    results = {}
    for name, c in cases.items():
        rec = pathlib.Path(a.suite) / (name + ".jsonl")
        if (only and name not in only) or not rec.is_file() or not name.startswith(("sp_", "net_")):
            continue
        runs = []
        for st in starts:
            cmd = [sys.executable, str(HERE / "predict.py"), str(rec), "--explain", "0", "--json", "--skip", str(st)] + c.get("args", [])
            r = subprocess.run(cmd, capture_output=True, text=True)
            try:
                j = json.loads(r.stdout.strip().splitlines()[-1])
            except (ValueError, IndexError):
                print(name, st, "FAILED", r.stderr[-300:])
                continue
            if j["ticks"] < 1500:
                continue
            runs.append({"start": st, "ticks": j["ticks"], "crossings": j["crossings"], "exact": j["crossings_exact"],
                         "output": j["crossings_output"], "sides": j["sides"]})
        results[name] = {"what": c["what"], "runs": runs}
        (out / "results.json").write_text(json.dumps(results, indent=1))
        # one line a layout: every (start, side) as one trial
        ok_n, ok_t, bad_n, bad_t, causes, wrong, total = [], [], [], [], collections.Counter(), 0, 0
        for run in runs:
            for sd in run["sides"].values():
                total += sd["n"]
                wrong += sd["wrong"]
                if sd["first"]:
                    bad_n.append(sd["first"]["crossing"] - 1)
                    bad_t.append(sd["first"]["ticks"])
                    cz = sd["first"]["cause"]
                    causes["output" if cz == "output" else ("not crossed" if cz.startswith("not") else "tick")] += 1
                else:
                    ok_n.append(sd["n"])
                    ok_t.append(sd["last_tick"])
        trials = len(ok_n) + len(bad_n)
        line = "%-11s %-62s sides x starts %3d: never wrong %3d (ran %s crossings, %s ticks, median)" % (
            name, c["what"][:62], trials, len(ok_n), int(statistics.median(ok_n)) if ok_n else "-", int(statistics.median(ok_t)) if ok_t else "-")
        if bad_n:
            line += "; first wrong after %d / %d / %d crossings right (min / median / max), %d / %d / %d ticks; cause %s" % (
                min(bad_n), int(statistics.median(bad_n)), max(bad_n), min(bad_t), int(statistics.median(bad_t)), max(bad_t), dict(causes))
        line += "; crossings wrong %d of %d (%.2f%%)" % (wrong, total, 100.0 * wrong / max(1, total))
        results[name]["line"] = line
        print(line, flush=True)
    (out / "results.json").write_text(json.dumps(results, indent=1))


if __name__ == "__main__":
    main()
