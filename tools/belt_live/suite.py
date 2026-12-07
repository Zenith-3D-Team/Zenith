#!/usr/bin/env python3
"""Records the layouts of tools/belt_live/suite.json on the scratch server and predicts each from one
observation (predict.py): `python tools/belt_live/suite.py [--ticks 12000] [--only name,...] [--no-record]`.
Writes art-src/belt-det/suite/<name>.jsonl and results.json; prints one line a layout."""
from __future__ import annotations

import argparse
import json
import pathlib
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import det  # noqa: E402


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--ticks", type=int, default=12000)
    ap.add_argument("--only", default="")
    ap.add_argument("--no-record", action="store_true")
    a = ap.parse_args()
    cases = json.loads((HERE / "suite.json").read_text())
    only = {v for v in a.only.split(",") if v}
    out = det.BASE / "suite"
    out.mkdir(parents=True, exist_ok=True)
    res_path = out / "results.json"
    results = json.loads(res_path.read_text()) if res_path.is_file() else {}
    s = None if a.no_record else det.Server()
    for name, c in cases.items():
        if only and name not in only:
            continue
        rec = out / (name + ".jsonl")
        if not a.no_record:
            scene = (HERE / "scenes" / (c["scene"] + ".lua")).read_text()
            s.scene(scene, a.ticks, rec, warm=c.get("warm", 500), pre="P = " + c["P"])
        cmd = [sys.executable, str(HERE / "predict.py"), str(rec), "--explain", "0", "--json"] + c.get("args", [])
        r = subprocess.run(cmd, capture_output=True, text=True)
        try:
            j = json.loads(r.stdout.strip().splitlines()[-1])
        except (ValueError, IndexError):
            print(name, "FAILED", r.stderr[-400:])
            continue
        j["what"] = c["what"]
        results[name] = j
        res_path.write_text(json.dumps(results, indent=1))
        print("%-11s ticks %5d  crossings %5d exact %5d (%.2f%%) output %5d  joins %5d  item-ticks wrong %d of %d (%.4f%%)  first wrong %s" % (
            name, j["ticks"], j["crossings"], j["crossings_exact"], 100.0 * j["crossings_exact"] / max(1, j["crossings"]),
            j["crossings_output"], j["joins"], j["wrong"], j["item_ticks"], 100.0 * j["wrong"] / max(1, j["item_ticks"]), j["first_wrong"]), flush=True)


if __name__ == "__main__":
    main()
