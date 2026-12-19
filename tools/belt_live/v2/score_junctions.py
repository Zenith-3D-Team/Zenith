#!/usr/bin/env python3
"""Baseline of the rules at splitters and side-loads against the game (belt v2 stage 2, plan 6.1 a).

For the splitter, side-load and line-into-line scenes of the G2 corpus (git-ignored, found like corpus.py does)
runs tools/belt_live/predict.py (model.py wired with `predict.wire`) free-running and stepped a tick at a time,
and for the two `splitter_out_prio_*_full_*` scenes also g3_eval's CandSplitter (baseline, cand_2clause,
cand_refined). Prints one table; `--json PATH` keeps the numbers. This is the number the C++ must equal.

    python tools/belt_live/v2/score_junctions.py [--only a,b] [--json out.json] [--markdown]
"""
from __future__ import annotations

import argparse
import json
import pathlib
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
BELT_LIVE = HERE.parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(BELT_LIVE))

import corpus  # noqa: E402

CATEGORIES = ("splitter", "side_load", "line_into_line")
FULL_PRIO = ("splitter_out_prio_left_full_yellow", "splitter_out_prio_right_full_turbo")
VARIANTS = ("baseline", "cand_2clause", "cand_refined")


def run_predict(path: pathlib.Path, mode: str) -> dict:
    p = subprocess.run(
        [sys.executable, str(BELT_LIVE / "predict.py"), str(path), "--mode", mode, "--json", "--explain", "0"],
        capture_output=True, text=True, encoding="utf-8", check=False)
    for line in reversed(p.stdout.strip().splitlines()):
        if line.startswith("{"):
            return json.loads(line)
    return {"error": (p.stderr or p.stdout).strip()[-300:]}


def run_cand(path: pathlib.Path) -> dict:
    import g3_eval  # noqa: E402  (imports det, topo, model: only when needed)
    out = {}
    for v in VARIANTS:
        tick_ok, out_ok, n = g3_eval.eval_outprio_freerun(path, v)
        out[v] = {"tick_ok": tick_ok, "out_ok": out_ok, "crossings": n}
    return out


def pct(a: int, b: int) -> str:
    return "-" if not b else f"{100.0 * a / b:.2f}%"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--only", default="", help="comma-separated scene names")
    ap.add_argument("--json", default="", help="write the numbers here")
    ap.add_argument("--markdown", action="store_true", help="table as markdown")
    a = ap.parse_args()
    only = {x.strip() for x in a.only.split(",") if x.strip()}
    idx = corpus.load_index()
    cdir = corpus.default_corpus_dir()
    rows = []
    for e in idx["scenes"]:
        if e["category"] not in CATEGORIES or (only and e["scene"] not in only):
            continue
        path = corpus.resolve_scene_path(e, cdir)
        if not path.is_file():
            print(f"missing {path}", file=sys.stderr)
            continue
        row = {"scene": e["scene"], "category": e["category"], "free": run_predict(path, "free"),
               "step": run_predict(path, "step")}
        if e["scene"] in FULL_PRIO:
            row["cand"] = run_cand(path)
        rows.append(row)
    sep = " | " if a.markdown else "  "
    head = ["scene", "free wrong/item-ticks", "free cross exact", "free joins", "step wrong/item-ticks", "step cross exact"]
    print(sep.join(head))
    for r in rows:
        f, s = r["free"], r["step"]
        if "error" in f or "error" in s:
            print(sep.join([r["scene"], "ERROR " + str(f.get("error") or s.get("error"))]))
            continue
        print(sep.join([
            r["scene"], f"{f['wrong']}/{f['item_ticks']}", f"{f['crossings_exact']}/{f['crossings']} ({pct(f['crossings_exact'], f['crossings'])})",
            str(f["joins"]), f"{s['wrong']}/{s['item_ticks']}", f"{s['crossings_exact']}/{s['crossings']} ({pct(s['crossings_exact'], s['crossings'])})"]))
        for v, c in (r.get("cand") or {}).items():
            print(f"    {v}: tick+output {c['tick_ok']}/{c['crossings']} ({pct(c['tick_ok'], c['crossings'])}), output {c['out_ok']}")
    if a.json:
        pathlib.Path(a.json).write_text(json.dumps(rows, indent=1), encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
