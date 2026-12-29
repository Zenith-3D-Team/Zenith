#!/usr/bin/env python3
"""Tests for Row 0.7 pop-in counters (headless, no Godot or Factorio required):
- tools/flicker_count.py --horizon-steps on synthetic PNG stacks (smooth ramp, injected whole-band steps,
  localized single-bin steps, natural frame sorting, CLI + JSON output, deterministic repeatability)
- tools/bench/walk_bench.py pop_ground_jumps aggregation (overall, out/return split, and format_summary).
"""
from __future__ import annotations

import json
import pathlib
import subprocess
import sys
import tempfile

import numpy as np
from PIL import Image

TOOLS = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS))
sys.path.insert(0, str(TOOLS / "bench"))

import flicker_count as fc  # noqa: E402
import walk_bench as wb  # noqa: E402

failures: list[str] = []


def check(name: str, ok: bool, detail: str = "") -> None:
    print(("ok   " if ok else "FAIL ") + name + (f": {detail}" if detail and not ok else ""), flush=True)
    if not ok:
        failures.append(name)


def _save_stack(folder: pathlib.Path, arrays: list[np.ndarray], fmt: str = "f%03d.png") -> None:
    folder.mkdir(parents=True, exist_ok=True)
    for i, arr in enumerate(arrays):
        u8 = np.clip(np.round(arr * 255.0), 0, 255).astype(np.uint8)
        Image.fromarray(u8, mode="L").save(folder / (fmt % i))


def _frame(ms: float, process: float, phases: dict | None = None) -> list:
    return [ms] + [0.0] * 11 + [process, 0.0, {}, 0, 0, 0, {}, phases or {}, [0, 0, 0, 0]]


def _run_flicker_tests(tmp: pathlib.Path) -> None:
    h, w = 100, 160

    # 1. Smooth brightness ramp across 30 frames (0.005/frame < 0.04 threshold): zero steps.
    smooth_dir = tmp / "smooth"
    smooth_frames = [np.full((h, w), 0.30 + 0.005 * i, dtype=np.float32) for i in range(30)]
    _save_stack(smooth_dir, smooth_frames)
    _, s_stack, _ = fc.load_stack(smooth_dir)
    s_res = fc.analyze_horizon_steps(s_stack, band="0.15,0.45", bins=16, step_threshold=0.04)
    check(
        "smooth ramp produces 0 band steps and 0 bin steps",
        s_res["frames"] == 30
        and s_res["transitions"] == 29
        and s_res["band_px"] == [15, 45]
        and s_res["band_steps"] == 0
        and s_res["bin_step_events"] == 0
        and s_res["frames_with_bin_step"] == 0
        and s_res["step_frames"] == [],
        str(s_res),
    )

    # 2. Injected whole-band brightness steps at frames 5 (+0.12) and 12 (-0.10), plus a change outside
    # the horizon band (bottom rows 70..100) at frame 8 that must NOT be counted.
    steps_dir = tmp / "band_steps"
    step_frames = []
    level = 0.40
    for i in range(20):
        if i == 5:
            level += 0.12
        elif i == 12:
            level -= 0.10
        arr = np.full((h, w), level, dtype=np.float32)
        if i >= 8:
            arr[70:, :] = 0.90  # foreground change outside 15%..45% horizon band
        step_frames.append(arr)
    _save_stack(steps_dir, step_frames)
    _, st_stack, _ = fc.load_stack(steps_dir)
    st_res = fc.analyze_horizon_steps(st_stack, band="0.15,0.45", bins=16, step_threshold=0.04)
    check(
        "injected whole-band steps counted exactly (ignores foreground outside horizon band)",
        st_res["band_steps"] == 2
        and st_res["bin_step_events"] == 32
        and st_res["frames_with_bin_step"] == 2
        and [e["frame"] for e in st_res["step_frames"]] == [5, 12],
        str(st_res),
    )

    # 3. Localized pop-in in 1 of 16 horizon bins (0.20 jump -> whole band delta = 0.0125 < 0.04,
    #    but bin step event catches the localized horizon pop!).
    local_dir = tmp / "local_bin"
    local_frames = []
    for i in range(10):
        arr = np.full((h, w), 0.35, dtype=np.float32)
        if i >= 4:
            arr[15:45, 20:30] = 0.55  # exact 3rd bin (width 160 / 16 = 10 px per bin)
        local_frames.append(arr)
    _save_stack(local_dir, local_frames)
    _, loc_stack, _ = fc.load_stack(local_dir)
    loc_res = fc.analyze_horizon_steps(loc_stack, band="0.15,0.45", bins=16, step_threshold=0.04)
    check(
        "localized single-bin horizon step caught by bin_step_events even when whole-band delta < threshold",
        loc_res["band_steps"] == 0
        and loc_res["bin_step_events"] == 1
        and loc_res["frames_with_bin_step"] == 1
        and [e["frame"] for e in loc_res["step_frames"]] == [4],
        str(loc_res),
    )

    # 4. Deterministic repeatability + CLI --horizon-steps --json output.
    json_a = tmp / "out_a.json"
    json_b = tmp / "out_b.json"
    cmd_base = [
        sys.executable, str(TOOLS / "flicker_count.py"), str(steps_dir),
        "--horizon-steps", "--horizon-band", "0.15,0.45", "--horizon-bins", "16", "--step-threshold", "0.04",
    ]
    r_a = subprocess.run(cmd_base + ["--json", str(json_a)], capture_output=True, text=True, encoding="utf-8", timeout=30)
    r_b = subprocess.run(cmd_base + ["--json", str(json_b)], capture_output=True, text=True, encoding="utf-8", timeout=30)
    data_a = json.loads(json_a.read_text(encoding="utf-8")) if json_a.exists() else {}
    data_b = json.loads(json_b.read_text(encoding="utf-8")) if json_b.exists() else {}
    check(
        "CLI --horizon-steps exits 0, writes JSON, and is 100% deterministic across repeated runs",
        r_a.returncode == 0
        and r_b.returncode == 0
        and "horizon band steps 2" in r_a.stdout
        and "bin step events 32" in r_a.stdout
        and data_a == data_b
        and data_a.get("band_steps") == 2,
        f"rc={(r_a.returncode, r_b.returncode)} out={r_a.stdout!r} err={r_a.stderr!r}",
    )

    # 5. Natural numeric frame sorting (f09.png -> f10.png -> f100.png).
    nat_dir = tmp / "nat_sort"
    nat_dir.mkdir()
    for idx in (0, 2, 10, 100):
        Image.fromarray(np.full((20, 20), idx, dtype=np.uint8), mode="L").save(nat_dir / f"f{idx}.png")
    ordered_names = [p.name for p in fc.sort_frame_files(nat_dir)]
    check("natural numeric sort orders f0, f2, f10, f100", ordered_names == ["f0.png", "f2.png", "f10.png", "f100.png"], str(ordered_names))

    # 5b. Boundary cases: empty folder, 1-frame folder, pixel-row band, bins > width.
    empty_dir = tmp / "empty"
    empty_dir.mkdir()
    r_empty = subprocess.run(
        [sys.executable, str(TOOLS / "flicker_count.py"), str(empty_dir), "--horizon-steps"],
        capture_output=True, text=True, encoding="utf-8", timeout=30,
    )
    check("empty folder exits non-zero with clear message", r_empty.returncode != 0 and "no f*.png" in r_empty.stderr,
          f"rc={r_empty.returncode} err={r_empty.stderr!r}")

    one_dir = tmp / "one_frame"
    _save_stack(one_dir, [np.full((h, w), 0.4, dtype=np.float32)])
    one_json = tmp / "one.json"
    r_one = subprocess.run(
        [sys.executable, str(TOOLS / "flicker_count.py"), str(one_dir), "--horizon-steps", "--json", str(one_json)],
        capture_output=True, text=True, encoding="utf-8", timeout=30,
    )
    one_data = json.loads(one_json.read_text(encoding="utf-8")) if one_json.exists() else {}
    check("single-frame folder exits 0 with 0 transitions and 0 steps",
          r_one.returncode == 0 and one_data.get("frames") == 1 and one_data.get("transitions") == 0
          and one_data.get("band_steps") == 0 and one_data.get("bin_step_events") == 0 and one_data.get("step_frames") == [],
          f"rc={r_one.returncode} data={one_data}")

    px_res = fc.analyze_horizon_steps(st_stack, band="15,45", bins=500, step_threshold=0.04)
    check("pixel-row horizon band matches fractional band and bins > width clamps to width",
          px_res["band_px"] == [15, 45] and px_res["bins"] == w and px_res["band_steps"] == 2,
          str(px_res))

    # 5c. Input-validation regressions: invalid --crop, --horizon-band, --step-threshold, --horizon-bins, empty stacks.
    def _cli_rejected(extra_args: list[str], label: str) -> bool:
        bad_json = tmp / f"bad_{label}.json"
        if bad_json.exists():
            bad_json.unlink()
        proc = subprocess.run(
            [sys.executable, str(TOOLS / "flicker_count.py"), str(steps_dir), *extra_args, "--json", str(bad_json)],
            capture_output=True, text=True, encoding="utf-8", timeout=30,
        )
        ok = (
            proc.returncode == 1
            and "Traceback" not in proc.stderr
            and "RuntimeWarning" not in proc.stderr
            and "error:" in proc.stderr
            and not bad_json.exists()
        )
        check(f"rejects {label} cleanly without traceback or JSON", ok,
              f"rc={proc.returncode} json_exists={bad_json.exists()} err={proc.stderr!r}")
        return ok

    # Bad --crop in both --horizon-steps and default flicker mode.
    for tag, crop_val in [
        ("crop_malformed", "1,2,3"),
        ("crop_nonint", "a,0,10,10"),
        ("crop_empty_x", "10,10,10,50"),
        ("crop_empty_y", "10,20,50,20"),
        ("crop_inverted", "50,10,10,50"),
        ("crop_negative", "-1,0,10,10"),
        ("crop_oob_partial", "0,0,999,50"),
        ("crop_oob_disjoint", "200,200,300,300"),
    ]:
        _cli_rejected(["--horizon-steps", f"--crop={crop_val}"], f"horizon_{tag}")
        _cli_rejected([f"--crop={crop_val}"], f"flicker_{tag}")

    # Bad --horizon-band values.
    for tag, band_val in [
        ("band_inverted_frac", "0.8,0.2"),
        ("band_inverted_px", "50,10"),
        ("band_zero_frac", "0.5,0.5"),
        ("band_zero_px", "20,20"),
        ("band_negative", "-0.5,-0.1"),
        ("band_oob_disjoint", "200,300"),
        ("band_oob_partial", "50,300"),
        ("band_nan", "nan,0.5"),
        ("band_inf", "0.1,inf"),
        ("band_malformed", "0.5"),
    ]:
        _cli_rejected(["--horizon-steps", f"--horizon-band={band_val}"], tag)

    # Bad --step-threshold and --horizon-bins.
    for tag, extra in [
        ("thr_nan", ["--horizon-steps", "--step-threshold=nan"]),
        ("thr_inf", ["--horizon-steps", "--step-threshold=inf"]),
        ("thr_neg", ["--horizon-steps", "--step-threshold=-0.01"]),
        ("bins_zero", ["--horizon-steps", "--horizon-bins=0"]),
        ("bins_neg", ["--horizon-steps", "--horizon-bins=-4"]),
        ("flicker_thr_nan", ["--threshold=nan"]),
        ("flicker_thr_neg", ["--threshold=-0.1"]),
    ]:
        _cli_rejected(extra, tag)

    # Direct API guard on empty spatial dimensions in analyze_horizon_steps().
    empty_dims_rejected = True
    for bad_shape in ((2, 0, 10), (2, 10, 0)):
        try:
            fc.analyze_horizon_steps(np.zeros(bad_shape, dtype=np.float32))
            empty_dims_rejected = False
        except ValueError:
            pass
    check("analyze_horizon_steps raises ValueError on zero-height or zero-width stacks", empty_dims_rejected)

    # Valid --crop still succeeds cleanly in both modes.
    valid_crop_json = tmp / "valid_crop.json"
    r_vc = subprocess.run(
        [sys.executable, str(TOOLS / "flicker_count.py"), str(steps_dir), "--horizon-steps",
         "--crop=10,10,150,90", "--horizon-band=0.15,0.45", "--json", str(valid_crop_json)],
        capture_output=True, text=True, encoding="utf-8", timeout=30,
    )
    vc_data = json.loads(valid_crop_json.read_text(encoding="utf-8")) if valid_crop_json.exists() else {}
    check("valid --crop succeeds in --horizon-steps mode",
          r_vc.returncode == 0 and vc_data.get("band_steps") == 2 and vc_data.get("band_px") == [12, 36],
          f"rc={r_vc.returncode} data={vc_data} err={r_vc.stderr!r}")


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="test_pop_counters_") as td:
        _run_flicker_tests(pathlib.Path(td))

    # 6. walk_bench.py pop_ground_jumps aggregation (overall, out/return split, format_summary).
    probe_clean = {"frames": [_frame(10.0, 5.0, {"leg": 0}), _frame(10.0, 5.0, {"leg": 2})], "legs": ["0 out", "1 turn", "2 return", "3 settle"]}
    s_clean = wb.summarize(probe_clean)
    check(
        "walk_bench pop_counters zero when no ground jumps occur",
        s_clean["pop_counters"]["ground_jumps"] == 0
        and s_clean["pop_counters"]["ground_jump_frames"] == 0
        and s_clean["pop_counters"]["ground_max_jump"] == 0.0,
        str(s_clean["pop_counters"]),
    )

    probe_jumps = {
        "frames": [
            _frame(12.0, 6.0, {"leg": 0, "pop_ground_jumps": 5, "pop_ground_max": 0.42}),
            _frame(20.0, 10.0, {"leg": 0, "after_process": 9.0, "pop_ground_jumps": 3, "pop_ground_max": 0.85}),
            _frame(10.0, 5.0, {"leg": 1}),
            _frame(12.0, 6.0, {"leg": 2, "pop_ground_jumps": 1, "pop_ground_max": 0.31}),
            _frame(10.0, 5.0, {"leg": 3}),
        ],
        "legs": ["0 out", "1 turn", "2 return", "3 settle"],
        "route_kind": "outback",
        "pop_counters": {"ground_jumps": 9, "ground_jump_frames": 3, "ground_max_jump": 0.85, "ground_threshold": 0.25},
    }
    s_jumps = wb.summarize(probe_jumps)
    pc = s_jumps["pop_counters"]
    oret = s_jumps["out_return"]
    txt = wb.format_summary(s_jumps)
    check(
        "walk_bench aggregates pop_ground_jumps across run, out/return legs, slow frames, and format_summary",
        pc["ground_jumps"] == 9
        and pc["ground_jump_frames"] == 3
        and abs(pc["ground_max_jump"] - 0.85) < 1e-6
        and oret["out"]["pop_ground_jumps"] == 8
        and oret["return"]["pop_ground_jumps"] == 1
        and s_jumps["slow_frame_breakdown"]["stamps"].get("pop_ground_jumps") == 3
        and "pop-in: ground jumps >0.25 tile: 9 (3 frames, max 0.850 tile)" in txt,
        f"pc={pc} oret={oret} txt={txt}",
    )

    print("all passed" if not failures else f"{len(failures)} failed: {', '.join(failures)}")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
