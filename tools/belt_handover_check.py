"""Check the far-item mask and handover coverage against actual V2 frames on a walking capture.

Record with belt_truth.py --client-log frames (or full item/coverage log) --out DIR and
--client-arg=--belt-lanes-dump=DIR/far.jsonl (absolute path). Both logs use Godot's
microsecond clock. Run: python tools/belt_handover_check.py DIR.

Checks:
1. Square mismatches between presented near square and far cut (== 0).
2. Empty handover bands where an icon-bearing belt has near == 0 and far == 0 (== 0).
3. Double renders where a belt tile has near > 0 and far > 0 simultaneously (== 0).
"""
from __future__ import annotations

import argparse
from bisect import bisect_right
import json
import math
from pathlib import Path
from typing import Iterable


def records(path: Path) -> Iterable[dict]:
    if not path.exists():
        return
    with path.open("rb") as stream:
        for line in stream:
            # The client can stop while writing its final line.
            if not line.endswith(b"\n"):
                break
            yield json.loads(line)


def _near_tiles_from_k(kinds: list) -> set[tuple[int, int]]:
    tiles: set[tuple[int, int]] = set()
    for entry in kinds or []:
        if len(entry) < 4:
            continue
        pts = entry[3]
        for idx in range(0, len(pts) - 1, 2):
            tiles.add((int(pts[idx]) // 256, int(pts[idx + 1]) // 256))
    return tiles


def evaluate_coverage_frame(row: dict) -> tuple[int, int, int]:
    """Return (square_mismatch, empty_bands, double_renders) for a frame with `coverage`."""
    cov = row.get("coverage")
    if not isinstance(cov, dict):
        return 0, 0, 0
    cut = cov.get("cut") or []
    presented = cov.get("presented") or row.get("square") or []
    mismatch = 0
    if len(cut) >= 3 and len(presented) >= 3 and presented[2] >= 0:
        if max(abs(float(a) - float(b)) for a, b in zip(presented[:3], cut[:3])) > 0.001:
            mismatch = 1
    if len(cut) < 4:
        return mismatch, 0, 0
    cx, cy, near_r, far_r = (float(cut[0]), float(cut[1]), float(cut[2]), float(cut[3]))
    origin = cov.get("origin") or []
    far_rows = cov.get("far_rows") or []
    if len(origin) < 2 or len(far_rows) < 20 or far_r <= 0.0:
        return mismatch, 0, 0
    ox, oy = int(origin[0]), int(origin[1])
    near_tiles = _near_tiles_from_k(row.get("k") or [])
    empty_bands = 0
    double_renders = 0
    for ry in range(20):
        bits = int(far_rows[ry])
        if bits == 0:
            continue
        ty = oy + ry
        for rx in range(20):
            if ((bits >> rx) & 1) == 0:
                continue
            tx = ox + rx
            dx = abs((tx + 0.5) - cx)
            dy = abs((ty + 0.5) - cy)
            far_drawn = (near_r < 0.0 or max(dx, dy) >= near_r) and math.hypot(dx, dy) <= far_r
            near_drawn = (tx, ty) in near_tiles
            if near_drawn and far_drawn:
                double_renders += 1
            elif not near_drawn and not far_drawn:
                empty_bands += 1
    return mismatch, empty_bands, double_renders


def _frame_stamp_us(row: dict) -> int | None:
    if "us_t" in row:
        return int(row["us_t"])
    cov = row.get("coverage")
    if isinstance(cov, dict) and "u" in cov:
        return int(cov["u"])
    tp = row.get("tp")
    if isinstance(tp, list) and tp:
        return int(tp[0])
    return None


def compare(directory: Path, allow_stationary: bool = False) -> int:
    times: list[int] = []
    masks: list[list[float]] = []
    end = -1
    for row in records(directory / "far.jsonl"):
        end = int(row["u"])
        if "p" in row:
            times.append(end)
            masks.append([float(v) for v in row["p"][:3]])

    checked = mismatches = moves = empty_bands = double_renders = 0
    previous = worst = None
    for row in records(directory / "client_draw.jsonl"):
        cov = row.get("coverage")
        shown = None
        if "square" in row and float(row["square"][2]) >= 0:
            shown = [float(v) for v in row["square"][:3]]
        elif isinstance(cov, dict) and isinstance(cov.get("presented"), list) and len(cov["presented"]) >= 3:
            if float(cov["presented"][2]) >= 0:
                shown = [float(v) for v in cov["presented"][:3]]

        cov_m, cov_empty, cov_double = evaluate_coverage_frame(row)
        empty_bands += cov_empty
        double_renders += cov_double

        stamp = _frame_stamp_us(row)
        if shown is not None and times and stamp is not None:
            i = bisect_right(times, stamp) - 1
            if i < 0 or stamp > end:
                continue
            mask = masks[i]
            if previous is not None and shown[:2] != previous[:2]:
                moves += 1
            previous = shown
            checked += 1
            delta = max(abs(x - y) for x, y in zip(shown, mask))
            if delta > 0.001 or cov_m > 0:
                mismatches += 1
                if worst is None or delta > worst[0]:
                    worst = (delta, row.get("f"), shown, mask)
        elif isinstance(cov, dict) and shown is not None:
            if previous is not None and shown[:2] != previous[:2]:
                moves += 1
            previous = shown
            checked += 1
            if cov_m > 0:
                mismatches += 1

    print(
        f"{checked} overlapping frames, {moves} centre changes, "
        f"{mismatches} mismatches, {empty_bands} empty bands, {double_renders} double renders"
    )
    if worst:
        print(f"Worst frame {worst[1]} near {worst[2]} far {worst[3]}")
    if not checked or (not allow_stationary and not moves):
        print("INVALID - need overlapping frame and lane logs with movement")
        return 2
    return int(mismatches > 0 or empty_bands > 0 or double_renders > 0)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--allow-stationary", action="store_true")
    ns = parser.parse_args()
    raise SystemExit(compare(ns.directory, allow_stationary=ns.allow_stationary))
