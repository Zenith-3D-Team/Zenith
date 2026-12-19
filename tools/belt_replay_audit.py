"""Rescore stationary Belt v2 saves without modifying live reports or their verdicts.

Use the project's Python environment (NumPy required). Each argument is a capture
directory. The two clocks and both view limits always use identical sampled frames.
"""
import argparse
import concurrent.futures
import json
import math
from pathlib import Path
import statistics

import belt_truth_compare as C


def _rect(bounds):
    if not bounds or len(bounds) != 4 or not all(math.isfinite(x) for x in bounds):
        raise ValueError("missing or invalid bounds")
    x, y, u, v = bounds
    if u <= x or v <= y:
        raise ValueError("empty bounds")
    return x, y, u, v


def shared_window(an, clocks, at):
    """Only trim capture edges. Never filter a bad camera or a missing frame out of the middle."""
    x, y, u, v = _rect(an.rects["save"])
    if not (x <= at[0] <= u and y <= at[1] <= v):
        raise ValueError("station outside requested region")
    shared, lag, live = [], [], []
    for f, t, view, _, _ in an.frames:
        g, presented = clocks.get(f, (None, None))
        if presented is None or not math.isfinite(presented):
            raise ValueError("missing points_tick")
        if not an.t_lo <= presented <= an.t_hi - 1:
            continue
        left, top, right, bottom = _rect(view)
        if not (left <= x and top <= y and right >= u and bottom >= v):
            raise ValueError(f"camera misses requested region at frame {f}")
        if shared and f != shared[-1] + 1:
            raise ValueError(f"non-contiguous frames at {f}")
        shared.append(f)
        lag.append(t - presented)
        if g is not None and math.isfinite(g):
            live.append(g - presented)
    if len(shared) < C.JOINT_MIN_FRAMES:
        raise ValueError("no usable shared frame interval")
    return dict(first=shared[0], last=shared[-1], samples=len(shared),
                reference_lag=statistics.median(lag),
                live_lag=statistics.median(live) if live else None, live_samples=len(live))


def rescore(path):
    if not C.USE_NP:
        raise ValueError("NumPy required for full-lane gap diagnostics")
    info = json.loads((path / "run.json").read_text(encoding="utf-8"))
    station = info["stations"]["save"]
    if station.get("walk") or len(info["rects"]) != 1 or len(info.get("segments", [])) != 1:
        raise ValueError("requires a single stationary save")
    report = json.loads((path / "report.json").read_text(encoding="utf-8"))
    if not report.get("valid") or not report.get("rows") or not all(r.get("valid") for r in report["rows"]):
        raise ValueError("invalid original timing")
    clocks = {}
    frames, rewrites, *_ = C.read_client(path / "client_draw.jsonl", compact=True, point_clocks=clocks)
    lanes = C.Lanes(json.loads((path / "bt_save_lanes.json").read_text(encoding="utf-8")), ["save"])
    ticks, items, _ = C.read_truth(path / "bt_save_truth.jsonl", compact=True)
    an = C.Analysis(lanes, ticks, items, frames, rewrites, info["rects"], ["save"], settle_s=0)
    window = shared_window(an, clocks, station["at"])
    scores = C.matched_bus_diagnostic(an, ticks, clocks, detailed=True)
    if not scores or scores["frames"] != window["samples"]:
        raise ValueError("frame mismatch")
    if any(not scores[k]["game_items"] for k in ("view", "inner", "aligned", "draw")):
        raise ValueError("no game items in comparison")
    receipt = report.get("belt_recovery", {})
    return dict(capture=path.name, source_status="PASS" if report.get("pass") else "FAIL",
                capture_id=receipt.get("capture"), mode=receipt.get("mode"), match_key=receipt.get("match_key"),
                at=station["at"], rect=an.rects["save"], window=window, **scores)


def audit(path):
    try:
        return rescore(path)
    except (ValueError, KeyError, IndexError, TypeError, OSError) as exc:
        return dict(capture=path.name, error=str(exc))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("captures", type=Path, nargs="+")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("-j", type=int, default=1)
    args = parser.parse_args()
    with concurrent.futures.ProcessPoolExecutor(max_workers=args.j) as pool:
        results = []
        for record in pool.map(audit, args.captures):
            print(record["capture"], record.get("error", record.get("frames")), flush=True)
            results.append(record)
    with args.out.open("x", encoding="utf-8") as stream:
        json.dump(dict(diagnostic_only=True, results=results), stream, allow_nan=False, indent=2)
    return int(any("error" in r for r in results))


if __name__ == "__main__":
    raise SystemExit(main())
