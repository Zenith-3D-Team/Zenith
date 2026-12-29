#!/usr/bin/env python3
"""Counts flicker or walking horizon brightness steps in frames saved by the client's --flicker-probe.

Flicker mode (default):
    python3 tools/flicker_count.py <folder> [--threshold 0.08] [--pan] [--crop x0,y0,x1,y1] [--heat out.png]

A pixel flickers when its brightness jumps one way and back again, three times or more over the frames
(turning moves things smoothly; flicker flips back and forth). Frames from --flicker-probe=<folder>@pan
(Factorio's view moved a pixel a frame) are lined up first with --pan.

Horizon brightness step mode (Row 0.7 pop-in counter):
    python3 tools/flicker_count.py <folder> --horizon-steps [--horizon-band 0.15,0.45] [--horizon-bins 16]
        [--step-threshold 0.04] [--json out.json]

Given ordered walking frames (e.g. --flicker-probe=<dir>@walk-60 or any ordered f*.png folder), computes
per-frame whole-band mean brightness and horizontal bin means inside the horizon band, counting sudden
frame-to-frame brightness steps |delta| > step_threshold.
"""
from __future__ import annotations

import argparse
import json
import math
import pathlib
import re
import sys

import numpy as np
from PIL import Image

_FRAME_NUM_RE = re.compile(r"(\d+)")


def sort_frame_files(folder: pathlib.Path) -> list[pathlib.Path]:
    """Return f*.png files ordered numerically (f00..f99..f100) rather than purely lexicographically."""
    def _key(p: pathlib.Path) -> tuple[int, str]:
        m = _FRAME_NUM_RE.search(p.stem)
        return (int(m.group(1)), p.name) if m else (10**9, p.name)

    return sorted(pathlib.Path(folder).glob("f*.png"), key=_key)


def parse_crop(crop: str, height: int, width: int) -> tuple[int, int, int, int]:
    """Parse and validate `--crop x0,y0,x1,y1` against frame dimensions `(height, width)`."""
    if height <= 0 or width <= 0:
        raise ValueError(f"cannot crop frame with empty dimensions ({height}, {width})")
    parts = [p.strip() for p in str(crop).split(",")]
    if len(parts) != 4:
        raise ValueError(f"invalid --crop {crop!r}: expected 4 comma-separated integers x0,y0,x1,y1")
    try:
        x0, y0, x1, y1 = (int(p) for p in parts)
    except ValueError as exc:
        raise ValueError(f"invalid --crop {crop!r}: expected 4 integers x0,y0,x1,y1") from exc
    if x0 < 0 or y0 < 0 or x0 >= x1 or y0 >= y1:
        raise ValueError(f"invalid --crop {crop!r}: require 0 <= x0 < x1 and 0 <= y0 < y1")
    if x1 > width or y1 > height:
        raise ValueError(
            f"invalid --crop {crop!r}: out of bounds for frame size {width}x{height}"
        )
    return x0, y0, x1, y1


def load_stack(
    folder: pathlib.Path,
    *,
    pan: bool = False,
    crop: str | None = None,
) -> tuple[list[pathlib.Path], np.ndarray, tuple[int, int, int, int] | None]:
    files = sort_frame_files(pathlib.Path(folder))
    if not files:
        raise SystemExit(f"no f*.png frames found in {folder}")
    frames = []
    for f in files:
        with Image.open(f) as im:
            frames.append(np.asarray(im.convert("L"), dtype=np.float32) / 255.0)
    if pan:
        # The view moved east a pixel a frame, so the ground moved left: what frame 0 shows in column
        # x, frame k shows in column x - k. Keep the ground every frame shows (frame 0's columns from n - 1).
        n = len(frames)
        if n > frames[0].shape[1]:
            raise ValueError(f"--pan requires frame width >= frame count ({frames[0].shape[1]} < {n})")
        frames = [f[:, n - 1 - k:f.shape[1] - k] for k, f in enumerate(frames)]
    stack = np.stack(frames)
    crop_box: tuple[int, int, int, int] | None = None
    if crop is not None:
        _, h, w = stack.shape
        x0, y0, x1, y1 = parse_crop(crop, h, w)
        crop_box = (x0, y0, x1, y1)
        stack = stack[:, y0:y1, x0:x1]
    return files, stack, crop_box


def parse_horizon_band(spec: str, height: int) -> tuple[int, int]:
    """Parse and validate `--horizon-band y0,y1` as normalized fractions (<= 1.0) or pixel rows (> 1.0)."""
    if height <= 0:
        raise ValueError(f"invalid frame height {height} for --horizon-band")
    parts = [p.strip() for p in str(spec).split(",")]
    if len(parts) != 2:
        raise ValueError(f"invalid --horizon-band {spec!r}: expected y0,y1")
    try:
        a, b = float(parts[0]), float(parts[1])
    except ValueError as exc:
        raise ValueError(f"invalid --horizon-band {spec!r}: expected two finite numbers y0,y1") from exc
    if not (math.isfinite(a) and math.isfinite(b)):
        raise ValueError(f"invalid --horizon-band {spec!r}: values must be finite")
    if a < 0.0 or b <= a:
        raise ValueError(f"invalid --horizon-band {spec!r}: require 0 <= y0 < y1")
    if a <= 1.0 and b <= 1.0:
        y0 = int(round(a * height))
        y1 = int(round(b * height))
    else:
        y0 = int(round(a))
        y1 = int(round(b))
    if y0 < 0 or y0 >= height or y1 > height or y1 <= y0:
        raise ValueError(
            f"invalid --horizon-band {spec!r}: resolved rows [{y0}, {y1}) empty or out of bounds for height {height}"
        )
    return y0, y1


def analyze_horizon_steps(
    stack: np.ndarray,
    *,
    band: str | tuple[float, float] = "0.15,0.45",
    bins: int = 16,
    step_threshold: float = 0.04,
) -> dict:
    """Count sudden frame-to-frame horizon brightness steps across the whole band and horizontal bins."""
    if stack.ndim != 3:
        raise ValueError(f"expected (N, H, W) stack, got shape {stack.shape}")
    n_frames, height, width = stack.shape
    if height <= 0 or width <= 0:
        raise ValueError(f"frame stack has empty spatial dimensions: {stack.shape}")
    if isinstance(bins, bool) or not isinstance(bins, int) or bins < 1:
        raise ValueError(f"invalid --horizon-bins {bins!r}: must be an integer >= 1")
    if isinstance(step_threshold, bool) or not math.isfinite(float(step_threshold)) or float(step_threshold) < 0.0:
        raise ValueError(f"invalid --step-threshold {step_threshold!r}: must be a finite number >= 0")
    thr = float(step_threshold)
    if isinstance(band, str):
        y0, y1 = parse_horizon_band(band, height)
    else:
        if len(band) != 2:
            raise ValueError(f"invalid horizon band {band!r}: expected (y0, y1)")
        y0, y1 = parse_horizon_band(f"{band[0]},{band[1]}", height)
    band_stack = stack[:, y0:y1, :]
    eff_bins = max(1, min(bins, width))

    if n_frames < 2:
        return {
            "frames": int(n_frames),
            "transitions": 0,
            "band_px": [int(y0), int(y1)],
            "bins": int(eff_bins),
            "step_threshold": thr,
            "band_steps": 0,
            "bin_step_events": 0,
            "frames_with_bin_step": 0,
            "max_band_delta": 0.0,
            "max_bin_delta": 0.0,
            "step_frames": [],
        }

    band_means = band_stack.mean(axis=(1, 2), dtype=np.float64)
    band_deltas = np.diff(band_means)
    band_abs = np.abs(band_deltas)
    band_mask = band_abs > thr

    bin_slices = np.array_split(band_stack, eff_bins, axis=2)
    bin_means = np.stack([sl.mean(axis=(1, 2), dtype=np.float64) for sl in bin_slices], axis=1)
    bin_deltas = np.diff(bin_means, axis=0)
    bin_abs = np.abs(bin_deltas)
    bin_mask = bin_abs > thr

    step_frames = []
    for idx in range(n_frames - 1):
        bins_over = int(np.sum(bin_mask[idx]))
        if bool(band_mask[idx]) or bins_over > 0:
            step_frames.append({
                "frame": idx + 1,
                "band_delta": round(float(band_deltas[idx]), 5),
                "bins_over": bins_over,
                "max_bin_delta": round(float(np.max(bin_abs[idx])), 5),
            })

    return {
        "frames": int(n_frames),
        "transitions": int(n_frames - 1),
        "band_px": [int(y0), int(y1)],
        "bins": int(eff_bins),
        "step_threshold": float(step_threshold),
        "band_steps": int(np.sum(band_mask)),
        "bin_step_events": int(np.sum(bin_mask)),
        "frames_with_bin_step": int(np.sum(np.any(bin_mask, axis=1))),
        "max_band_delta": round(float(np.max(band_abs)), 5),
        "max_bin_delta": round(float(np.max(bin_abs)), 5),
        "step_frames": step_frames,
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("folder")
    ap.add_argument("--threshold", type=float, default=0.08, help="a brightness jump (0-1) that counts (flicker mode)")
    ap.add_argument("--pan", action="store_true", help="frames from the @pan probe: line them up first")
    ap.add_argument("--crop", help="x0,y0,x1,y1: count inside this rectangle only")
    ap.add_argument("--heat", help="save the first frame with flickering pixels in magenta here")
    ap.add_argument("--horizon-steps", action="store_true",
                    help="count frame-to-frame horizon brightness steps while walking (Row 0.7)")
    ap.add_argument("--horizon-band", default="0.15,0.45",
                    help="y0,y1 vertical horizon band as fractions (default 0.15,0.45) or pixel rows")
    ap.add_argument("--horizon-bins", type=int, default=16, help="horizontal bins across the horizon band (default 16)")
    ap.add_argument("--step-threshold", type=float, default=0.04,
                    help="brightness step |delta| (0-1) that counts in --horizon-steps mode (default 0.04)")
    ap.add_argument("--json", dest="json_out", default="", help="write JSON summary to this path")
    a = ap.parse_args(argv)

    try:
        files, stack, crop_box = load_stack(pathlib.Path(a.folder), pan=a.pan, crop=a.crop)
        if a.horizon_steps:
            res = analyze_horizon_steps(
                stack,
                band=a.horizon_band,
                bins=a.horizon_bins,
                step_threshold=a.step_threshold,
            )
            y0, y1 = res["band_px"]
            print(
                f"{res['frames']} frames (band y={y0}..{y1}, {res['bins']} bins, thr={res['step_threshold']:.3f}): "
                f"horizon band steps {res['band_steps']} (max |d|={res['max_band_delta']:.4f}), "
                f"bin step events {res['bin_step_events']} across {res['frames_with_bin_step']} frames "
                f"(max bin |d|={res['max_bin_delta']:.4f})"
            )
            if a.json_out:
                out_path = pathlib.Path(a.json_out)
                out_path.parent.mkdir(parents=True, exist_ok=True)
                out_path.write_text(json.dumps(res, indent=2, allow_nan=False), encoding="utf-8")
            return 0

        if not math.isfinite(float(a.threshold)) or float(a.threshold) < 0.0:
            raise ValueError(f"invalid --threshold {a.threshold!r}: must be a finite number >= 0")
    except ValueError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    d = np.diff(stack, axis=0)
    sign = np.where(d > a.threshold, 1, np.where(d < -a.threshold, -1, 0))
    flips = np.zeros(stack.shape[1:], dtype=np.int32)
    last = np.zeros(stack.shape[1:], dtype=np.int32)
    for s in sign:
        flips += (s != 0) & (last != 0) & (s != last)
        last = np.where(s != 0, s, last)
    total = flips.size
    if a.heat:
        with Image.open(files[0]) as im0:
            first = np.asarray(im0.convert("RGB")).copy()
        if a.pan:
            first = first[:, len(files) - 1:]
        if crop_box is not None:
            x0, y0, x1, y1 = crop_box
            view = first[y0:y1, x0:x1]
        else:
            view = first[:, :flips.shape[1]]
        view[flips >= 3] = [255, 0, 255]
        Image.fromarray(np.ascontiguousarray(view)).save(a.heat)
    pct3 = float(np.mean(flips >= 3) * 100.0)
    pct1 = float(np.mean(flips >= 1) * 100.0)
    print(f"{len(files)} frames, {total} pixels: flipped back 3+ times {pct3:.2f}%, 1+ times {pct1:.2f}%")
    if a.json_out:
        out_path = pathlib.Path(a.json_out)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(json.dumps({
            "frames": len(files),
            "pixels": int(total),
            "threshold": float(a.threshold),
            "flipped_3plus_pct": round(pct3, 4),
            "flipped_1plus_pct": round(pct1, 4),
        }, indent=2, allow_nan=False), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
