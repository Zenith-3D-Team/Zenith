#!/usr/bin/env python3
"""Headless unit tests for tools/bench/far_shots.py (no Factorio or Godot window started).

Covers CLI parsing & refusals, isolated settings.cfg generation, --dry-run commands (verifying
--audio-driver Dummy, absolute --log-file before --, --sky=@0, 1920x1080, Zenith model pack args,
and fixed camera specs at 160/320/480 tiles), side-by-side PNG stitching on synthetic PNGs, diff
maps, and pixel match/mismatch/size-mismatch metrics.
"""
from __future__ import annotations

import contextlib
import io
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import time
from unittest import mock

import numpy as np
from PIL import Image

TOOLS = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS))
sys.path.insert(0, str(TOOLS / "bench"))

import belt_view_check as bvc  # noqa: E402
import cfg_check  # noqa: E402
import far_shots as fs  # noqa: E402
import test_profile  # noqa: E402

failures: list[str] = []


def check(name: str, ok: bool, detail: str = "") -> None:
    print(("ok   " if ok else "FAIL ") + name + (f": {detail}" if detail and not ok else ""), flush=True)
    if not ok:
        failures.append(name)


def refused(argv: list[str]) -> bool:
    try:
        with contextlib.redirect_stderr(io.StringIO()):
            fs.parse_args(argv)
    except SystemExit as e:
        return e.code != 0
    return False


def make_synthetic_png(path: pathlib.Path, size: tuple[int, int], seed: int = 0) -> np.ndarray:
    """Create a deterministic patterned RGB PNG so left/right regions are visually distinct."""
    w, h = size
    y = np.linspace(0, 200, h, dtype=np.int16)[:, None]
    x = np.linspace(0, 200, w, dtype=np.int16)[None, :]
    r = (x + seed * 17) % 256
    g = (y + seed * 31) % 256
    b = ((x + y) // 2 + seed * 13) % 256
    arr = np.stack([r.repeat(h, axis=0), g.repeat(w, axis=1), b], axis=2).astype(np.uint8)
    path.parent.mkdir(parents=True, exist_ok=True)
    Image.fromarray(arr, mode="RGB").save(path)
    return arr


def test_cli_and_settings(tmp: pathlib.Path) -> None:
    a = fs.parse_args([])
    check(
        "defaults: spots 160, 320, 480 at yaw 0 pitch 25 perspective",
        [(sp.label, sp.camera_arg()) for sp in a.spots] == [
            ("160", "0,25,160"),
            ("320", "0,25,320"),
            ("480", "0,25,480"),
        ],
        str([(sp.label, sp.camera_arg()) for sp in a.spots]),
    )
    check(
        "defaults: noon sky, clean shot, clear weather, settle 65s, freeze speed, 1920x1080, bench ports, bus coords",
        a.daytime == "0"
        and not a.no_clean_shot
        and not a.no_clear_weather
        and a.settle == 65.0
        and fs.DEFAULT_SETTLE == 65.0
        and a.freeze_mode == "speed"
        and a.resolution == "1920x1080"
        and a.port_list == [36510, 36511, 36512]
        and a.client_udp_port == 36513
        and a.at_xy == (-62.0, -26.0),
        str((a.daytime, a.settle, a.no_clear_weather, a.freeze_mode, a.resolution, a.port_list, a.at_xy)),
    )
    a_custom_settle = fs.parse_args(["--settle", "30"])
    check(
        "custom --settle overrides 65s default",
        a_custom_settle.settle == 30.0,
        str(a_custom_settle.settle),
    )

    geoms = [sp.geometry() for sp in a.spots]
    check(
        "geometry scales monotonically across 160, 320, 480 tiles",
        geoms[0]["eye_height_tiles"] < geoms[1]["eye_height_tiles"] < geoms[2]["eye_height_tiles"]
        and geoms[0]["center_width_tiles"] < geoms[1]["center_width_tiles"] < geoms[2]["center_width_tiles"]
        and geoms[0]["ground_far_tiles"] < geoms[1]["ground_far_tiles"] < geoms[2]["ground_far_tiles"],
        str(geoms),
    )

    custom = fs.parse_args([
        "--spot", "near=45,30,160",
        "--spot", "far=0,20,480,ortho",
        "--view-radius", "12",
        "--distant-horizon", "128",
        "--no-freeze-game",
        "--client-setting", "view_radius=15",
        "--client-setting", "shadows=medium",
    ])
    check(
        "custom --spot overrides --distances and supports ortho",
        [(sp.label, sp.camera_arg()) for sp in custom.spots] == [("near", "45,30,160"), ("far", "0,20,480,ortho")]
        and custom.freeze_mode == "off",
        str([(sp.label, sp.camera_arg()) for sp in custom.spots]),
    )
    cfg_path = tmp / "settings_custom.cfg"
    fs.write_settings(cfg_path, custom)
    cfg_txt = cfg_path.read_text(encoding="utf-8")
    check(
        "settings.cfg valid, 1920x1080 windowed, deduped view_radius=15, quoted shadows, meta lines",
        cfg_check.check_text(cfg_txt) == []
        and 'window_mode="windowed"' in cfg_txt
        and 'resolution="1920x1080"' in cfg_txt
        and "view_radius=15" in cfg_txt
        and cfg_txt.count("view_radius=") == 1
        and "distant_horizon=128" in cfg_txt
        and 'shadows="medium"' in cfg_txt
        and "full_screen_resolution=true" in cfg_txt
        and "ssao_off=true" in cfg_txt,
        cfg_txt,
    )

    check("refused: --side-by-side combined with --compare", refused(["--side-by-side", "a", "b", "--compare"]))
    check("refused: invalid --ports count", refused(["--ports", "36510,36511"]))
    check("refused: non-integer --ports", refused(["--ports", "abc,36511,36512"]))
    check("refused: duplicate --ports", refused(["--ports", "36510,36510,36512"]))
    check("refused: out-of-range --ports", refused(["--ports", "0,36511,36512"]))
    check("refused: invalid --at format", refused(["--at", "12"]))
    check("refused: non-numeric --at", refused(["--at", "foo,bar"]))
    check("refused: NaN --at", refused(["--at", "nan,0"]))
    check("refused: invalid --resolution", refused(["--resolution", "1080p"]))
    check("refused: zero --resolution", refused(["--resolution", "0x1080"]))
    check("refused: bad --spot projection", refused(["--spot", "bad=0,25,160,persp"]))
    check("refused: NaN --spot distance", refused(["--spot", "bad=0,25,nan"]))
    check("refused: inf --spot pitch", refused(["--spot", "bad=0,inf,160"]))
    check("refused: <=0 --distances", refused(["--distances", "160,0,480"]))
    check("refused: negative --distances", refused(["--distances", "-10,320"]))
    check("refused: NaN --distances", refused(["--distances", "160,nan,480"]))
    check("refused: inf --distances", refused(["--distances", "160,inf,480"]))
    check("refused: non-finite --yaw", refused(["--yaw", "nan"]))
    check("refused: --pitch below 2 (ZeroDivisionError guard)", refused(["--pitch", "0"]))
    check("refused: --pitch above 85", refused(["--pitch", "86"]))
    check("refused: --spot pitch below 2", refused(["--spot", "flat=0,0,160"]))
    check("refused: --client-port colliding with --ports", refused(["--ports", "36510,36511,36512", "--client-port", "36511"]))
    check("refused: non-finite --daytime", refused(["--daytime", "inf"]))
    check("refused: duplicate --spot labels", refused(["--spot", "s=0,25,160", "--spot", "s=0,25,320"]))
    check("refused: --exe with --profile", refused(["--exe", "Zenith.exe", "--profile", "bare"]))


def test_commands_and_dry_run(tmp: pathlib.Path) -> None:
    a = fs.parse_args(["--driver", "vulkan", "--client-arg=--far-ring=off"])
    out = tmp / "cmd_test"
    out.mkdir()
    cfg = out / "settings.cfg"
    fs.write_settings(cfg, a)

    for expected_dist in ("160", "320", "480"):
        sp = next(s for s in a.spots if s.label == expected_dist)
        cmd, sched, probe = fs.spot_client_command(
            a, sp, "godot.exe", TOOLS.parent, out, cfg, ["--models-dir=/pack/zenith", "--pack-cache=/pack/cache"],
        )
        sep = cmd.index("--")
        before, after = cmd[:sep], cmd[sep + 1:]
        log_idx = before.index("--log-file")
        log_val = pathlib.Path(before[log_idx + 1])
        check(
            f"spot {expected_dist} cmd: --audio-driver Dummy, --resolution 1920x1080, abs --log-file, --path, --rendering-driver before --",
            "--audio-driver" in before
            and before[before.index("--audio-driver") + 1] == "Dummy"
            and "--resolution" in before
            and before[before.index("--resolution") + 1] == "1920x1080"
            and log_val.is_absolute()
            and log_val.name == f"spot_{expected_dist}_godot.log"
            and "--path" in before
            and "--rendering-driver" in before
            and before[before.index("--rendering-driver") + 1] == "vulkan",
            str(before),
        )
        expected_weather = f"--weather-timeline={(out / 'weather_clear.json').resolve().as_posix()}"
        check(
            f"spot {expected_dist} cmd: --camera=0,25,{expected_dist}, --sky=@0, --clean-shot, --weather-timeline, pack, probe, shots after --",
            f"--camera=0,25,{expected_dist}" in after
            and "--sky=@0" in after
            and "--clean-shot" in after
            and expected_weather in after
            and "--models-dir=/pack/zenith" in after
            and "--far-ring=off" in after
            and any(x.startswith("--stutter-probe=") and x.endswith("@stand12") for x in after)
            and "--probe-stay" in after
            and probe is not None
            and len(sched) >= 10
            and all(f"--screenshot={p.as_posix()}@{t}" in after for t, p in sched[:3]),
            str(after[:18]),
        )

    # Exported exe omits --path, --daytime game omits --sky=, --no-clean-shot omits --clean-shot & --weather-timeline, --no-probe omits probe.
    b = fs.parse_args(["--exe", "Z/Zenith.exe", "--daytime", "game", "--no-clean-shot", "--no-probe"])
    cmd_exe, _sched, probe_exe = fs.spot_client_command(b, b.spots[0], "Z/Zenith.exe", TOOLS.parent, out, cfg, [], is_exe=True)
    check(
        "exported exe + opt-outs: no --path, no --sky=, no --clean-shot, no --weather-timeline=, no --stutter-probe",
        "--path" not in cmd_exe
        and not any(x.startswith("--sky=") for x in cmd_exe)
        and "--clean-shot" not in cmd_exe
        and not any(x.startswith("--weather-timeline=") for x in cmd_exe)
        and not any(x.startswith("--stutter-probe=") for x in cmd_exe)
        and probe_exe is None,
        str(cmd_exe[:14]),
    )

    # --no-clear-weather keeps --clean-shot while omitting --weather-timeline=.
    ncw = fs.parse_args(["--no-clear-weather"])
    cmd_ncw, _s_ncw, _p_ncw = fs.spot_client_command(ncw, ncw.spots[0], "godot.exe", TOOLS.parent, out, cfg, [])
    check(
        "--no-clear-weather keeps --clean-shot and omits --weather-timeline=",
        "--clean-shot" in cmd_ncw and not any(x.startswith("--weather-timeline=") for x in cmd_ncw),
        str(cmd_ncw),
    )

    # Explicit --client-arg=--weather-timeline=... is not shadowed by an earlier weather_clear.json arg.
    custom_wt = fs.parse_args(["--client-arg=--weather-timeline=/custom/storm.json"])
    cmd_cwt, _s_cwt, _p_cwt = fs.spot_client_command(custom_wt, custom_wt.spots[0], "godot.exe", TOOLS.parent, out, cfg, [])
    wt_flags = [x for x in cmd_cwt if x.startswith("--weather-timeline=")]
    check(
        "explicit --client-arg=--weather-timeline= is not shadowed by default clear weather",
        wt_flags == ["--weather-timeline=/custom/storm.json"],
        str(wt_flags),
    )

    # Compatibility: switches.gd registers --weather-timeline so bare/non-weather runs accept it without unknown-flag noise.
    switches_txt = (TOOLS.parent / "client" / "scripts" / "switches.gd").read_text(encoding="utf-8")
    check(
        "switches.gd registers --weather-timeline for compatibility when immersive-weather is absent",
        '"--weather-timeline": true' in switches_txt,
        "missing --weather-timeline in client/scripts/switches.gd",
    )

    # Subprocess --dry-run (uses real Zenith pack if available, else --allow-no-zenith-pack).
    prof = test_profile.resolve(None, TOOLS.parent)
    extra_prof = [] if prof.get("zenith") else ["--allow-no-zenith-pack"]
    extra_prof += ["--godot", sys.executable]  # a dry run starts no engine, and not every PC has one (GitHub's)
    dry_out = tmp / "dry_single"
    r = subprocess.run(
        [sys.executable, str(TOOLS / "bench" / "far_shots.py"), "--dry-run", "--out", str(dry_out), *extra_prof],
        capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=60,
    )
    weather_file = dry_out / "weather_clear.json"
    weather_data = json.loads(weather_file.read_text(encoding="utf-8")) if weather_file.is_file() else None
    check(
        "subprocess --dry-run single capture writes open_skies weather_clear.json and passes --weather-timeline=<abs>",
        r.returncode == 0
        and "--audio-driver Dummy" in r.stdout
        and "--resolution 1920x1080" in r.stdout
        and "--log-file" in r.stdout
        and "--sky=@0" in r.stdout
        and f"--weather-timeline={weather_file.resolve().as_posix()}" in r.stdout
        and weather_data == {"before": "open_skies", "timeline": [{"at": 0, "weather": "open_skies", "over": 0}]}
        and 'resolution="1920x1080"' in r.stdout
        and "--camera=0,25,160" in r.stdout
        and "--camera=0,25,320" in r.stdout
        and "--camera=0,25,480" in r.stdout
        and ((not prof.get("zenith")) or "--models-dir=" in r.stdout),
        (r.stdout + "\n" + r.stderr)[-500:],
    )

    dry_ncw = tmp / "dry_no_clear_weather"
    r_ncw = subprocess.run(
        [sys.executable, str(TOOLS / "bench" / "far_shots.py"), "--dry-run", "--no-clear-weather", "--out", str(dry_ncw), *extra_prof],
        capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=60,
    )
    check(
        "subprocess --dry-run --no-clear-weather skips weather_clear.json and --weather-timeline=",
        r_ncw.returncode == 0
        and not (dry_ncw / "weather_clear.json").exists()
        and "--weather-timeline=" not in r_ncw.stdout,
        (r_ncw.stdout + "\n" + r_ncw.stderr)[-300:],
    )

    dry_cmp = tmp / "dry_compare"
    rc = subprocess.run(
        [
            sys.executable, str(TOOLS / "bench" / "far_shots.py"),
            "--compare", "--dry-run",
            "--label-a", "switch-off", "--client-arg-a=--far-ring=off",
            "--label-b", "switch-on", "--client-arg-b=--far-ring=on",
            "--out", str(dry_cmp), *extra_prof,
        ],
        capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=60,
    )
    check(
        "subprocess --compare --dry-run prints both A and B commands cleanly",
        rc.returncode == 0
        and "[switch-off]" in rc.stdout
        and "[switch-on]" in rc.stdout
        and "--far-ring=off" in rc.stdout
        and "--far-ring=on" in rc.stdout
        and (dry_cmp / "run_a" / "settings.cfg").exists()
        and (dry_cmp / "run_b" / "settings.cfg").exists(),
        (rc.stdout + "\n" + rc.stderr)[-500:],
    )


def test_images_and_side_by_side(tmp: pathlib.Path) -> None:
    dir_a = tmp / "run_a"
    dir_b_same = tmp / "run_b_same"
    dir_b_diff = tmp / "run_b_diff"
    dir_b_size = tmp / "run_b_size"
    for d in (dir_a, dir_b_same, dir_b_diff, dir_b_size):
        d.mkdir(parents=True, exist_ok=True)

    # Build 3 synthetic spots (160, 320, 480) in run_a and matching copies in run_b_same.
    arrays_a: dict[str, np.ndarray] = {}
    for idx, dist in enumerate(("160", "320", "480")):
        arr = make_synthetic_png(dir_a / f"spot_{dist}.png", (160, 90), seed=idx + 1)
        arrays_a[dist] = arr
        if dist == "160":
            # Exact identical copy.
            Image.fromarray(arr, mode="RGB").save(dir_b_same / f"spot_{dist}.png")
        elif dist == "320":
            # Tiny +/-1 jitter on all pixels: mean_abs_diff == 1.0 <= 1.5, pct_pixels_gt_2 == 0.0 <= 1.0%.
            noisy = np.clip(arr.astype(np.int16) + 1, 0, 255).astype(np.uint8)
            Image.fromarray(noisy, mode="RGB").save(dir_b_same / f"spot_{dist}.png")
        else:
            # Small localized 5-value bump on < 0.5% of pixels (e.g. 50 of 14400 px = 0.35%).
            slight = arr.copy()
            slight[0:5, 0:10, 0] = np.clip(slight[0:5, 0:10, 0].astype(np.int16) + 5, 0, 255).astype(np.uint8)
            Image.fromarray(slight, mode="RGB").save(dir_b_same / f"spot_{dist}.png")

        # Mismatched copy: big bright block on 160/320/480.
        changed = arr.copy()
        changed[10:40, 20:80, :] = 250  # 1800 / 14400 = 12.5% pixels altered strongly
        Image.fromarray(changed, mode="RGB").save(dir_b_diff / f"spot_{dist}.png")

        # Different resolution for size mismatch handling.
        make_synthetic_png(dir_b_size / f"spot_{dist}.png", (120, 80), seed=idx + 1)

    (dir_a / "capture.json").write_text(json.dumps({
        "spots": [
            {"label": "160", "camera": "0,25,160"},
            {"label": "320", "camera": "0,25,320"},
            {"label": "480", "camera": "0,25,480"},
        ]
    }), encoding="utf-8")

    # 1. Matching runs via CLI --side-by-side --expect-match --diff-map
    out_match = tmp / "out_match"
    rm = subprocess.run(
        [
            sys.executable, str(TOOLS / "bench" / "far_shots.py"),
            "--side-by-side", str(dir_a), str(dir_b_same),
            "--out", str(out_match),
            "--label-a", "build1", "--label-b", "build1_repeat",
            "--expect-match", "--diff-map",
        ],
        capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=60,
    )
    metrics_m = json.loads((out_match / "metrics.json").read_text(encoding="utf-8"))
    check(
        "--side-by-side matching dirs with --expect-match exits 0 and all_match=True",
        rm.returncode == 0
        and metrics_m["all_match"] is True
        and metrics_m["status"] == "PASS"
        and list(metrics_m["spots"].keys()) == ["160", "320", "480"],
        str((rm.returncode, metrics_m)),
    )
    check(
        "exact 160 metrics: mean_abs_diff==0, pct_pixels_gt_2==0, max_abs_diff==0, match==True",
        metrics_m["spots"]["160"]["mean_abs_diff"] == 0.0
        and metrics_m["spots"]["160"]["pct_pixels_gt_2"] == 0.0
        and metrics_m["spots"]["160"]["max_abs_diff"] == 0
        and metrics_m["spots"]["160"]["match"] is True,
        str(metrics_m["spots"]["160"]),
    )
    check(
        "within-tolerance 320 & 480 metrics match cleanly",
        metrics_m["spots"]["320"]["match"] is True
        and metrics_m["spots"]["320"]["pct_pixels_gt_2"] == 0.0
        and metrics_m["spots"]["480"]["match"] is True
        and 0.0 < metrics_m["spots"]["480"]["pct_pixels_gt_2"] < 1.0,
        str((metrics_m["spots"]["320"], metrics_m["spots"]["480"])),
    )

    # Verify stitched side-by-side PNG layout and exact pasted pixels.
    for dist in ("160", "320", "480"):
        comp = out_match / f"side_by_side_{dist}.png"
        dmap = out_match / f"diff_{dist}.png"
        check(f"side_by_side_{dist}.png and diff_{dist}.png written", comp.exists() and dmap.exists())
        with Image.open(comp) as im:
            cw, ch = im.size
            comp_arr = np.asarray(im.convert("RGB"))
        header_h = 62
        divider_w = 4
        left_slice = comp_arr[header_h:header_h + 90, 0:160]
        right_slice = comp_arr[header_h:header_h + 90, 160 + divider_w:160 + divider_w + 160]
        expected_right = np.asarray(Image.open(dir_b_same / f"spot_{dist}.png").convert("RGB"))
        check(
            f"side_by_side_{dist}.png size and left/right pixels exact",
            (cw, ch) == (160 + divider_w + 160, header_h + 90)
            and np.array_equal(left_slice, arrays_a[dist])
            and np.array_equal(right_slice, expected_right),
            f"size={(cw, ch)}",
        )

    # 2. Mismatched runs: without --expect-match exits 0 (normal A/B compare), with --expect-match exits 1.
    out_diff = tmp / "out_diff"
    rd = subprocess.run(
        [
            sys.executable, str(TOOLS / "bench" / "far_shots.py"),
            "--side-by-side", str(dir_a), str(dir_b_diff),
            "--out", str(out_diff), "--diff-map",
        ],
        capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=60,
    )
    metrics_d = json.loads((out_diff / "metrics.json").read_text(encoding="utf-8"))
    check(
        "--side-by-side differing dirs (normal A/B) exits 0 and reports match=False",
        rd.returncode == 0
        and metrics_d["all_match"] is False
        and metrics_d["status"] == "DIFF"
        and all(not v["match"] and v["pct_pixels_gt_2"] > 10.0 for v in metrics_d["spots"].values()),
        str(metrics_d),
    )
    with Image.open(out_diff / "diff_160.png") as dim:
        darr = np.asarray(dim.convert("RGB"))
    check("diff_160.png highlights changed pixels non-zero and leaves untouched pixels zero",
          int(darr[20, 40].max()) > 0 and int(darr[0, 0].max()) == 0)

    rd_fail = subprocess.run(
        [
            sys.executable, str(TOOLS / "bench" / "far_shots.py"),
            "--side-by-side", str(dir_a), str(dir_b_diff),
            "--out", str(tmp / "out_diff_fail"), "--expect-match",
        ],
        capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=60,
    )
    check("--side-by-side differing dirs with --expect-match exits 1", rd_fail.returncode == 1, str(rd_fail.returncode))

    # 3. Size mismatch handled gracefully without crashing.
    out_size = tmp / "out_size"
    rep_size = fs.compare_directories(dir_a, dir_b_size, out_size, label_a="160x90", label_b="120x80")
    check(
        "size mismatch produces composite and marks size_match=False, match=False",
        rep_size["all_match"] is False
        and all(not v["size_match"] and not v["match"] for v in rep_size["spots"].values())
        and (out_size / "side_by_side_160.png").exists(),
        str(rep_size),
    )
    check(
        "make_diff_map returns None on size mismatch",
        fs.make_diff_map(dir_a / "spot_160.png", dir_b_size / "spot_160.png", out_size / "diff_mismatch.png") is None
        and not (out_size / "diff_mismatch.png").exists(),
    )

    # 4. Exact threshold boundaries & RGBA inputs.
    rgba_a = tmp / "rgba_a.png"
    rgba_b = tmp / "rgba_b.png"
    arr_rgba = np.full((20, 20, 4), [100, 120, 140, 255], dtype=np.uint8)
    Image.fromarray(arr_rgba, mode="RGBA").save(rgba_a)
    arr_rgba_b = arr_rgba.copy()
    arr_rgba_b[:, :, :3] += 2  # mean_abs_diff == 2.0, pct_pixels_gt_2 == 0.0
    arr_rgba_b[:, :, 3] = 128  # alpha difference must be ignored after RGB conversion
    Image.fromarray(arr_rgba_b, mode="RGBA").save(rgba_b)
    m_bound_ok = fs.compare_images(rgba_a, rgba_b, max_mean_diff=2.0, max_pct_gt_2=0.0)
    m_bound_fail = fs.compare_images(rgba_a, rgba_b, max_mean_diff=1.99, max_pct_gt_2=0.0)
    check(
        "compare_images handles RGBA and exact mean_abs_diff boundary cleanly",
        m_bound_ok["mean_abs_diff"] == 2.0
        and m_bound_ok["pct_pixels_gt_2"] == 0.0
        and m_bound_ok["match"] is True
        and m_bound_fail["match"] is False,
        str((m_bound_ok, m_bound_fail)),
    )


def test_freeze_poller_and_lifecycle(tmp: pathlib.Path) -> None:
    # 1. pace_of excludes post-t_settled frozen rows (game.speed=0.01 -> ~0.6 UPS) while catching low settled UPS.
    rows_ok = [{"t": 100.0 + i * 2.0, "tick": 1000 + i * 120, "rate": 0} for i in range(15)]
    for j in range(1, 6):
        rows_ok.append({"t": 130.0 + j * 2.0, "tick": 1000 + 14 * 120 + j, "rate": 0})
    pace_ok = bvc.pace_of(rows_ok, 100.0, 130.0)
    rows_slow = [{"t": 100.0 + i * 2.0, "tick": 1000 + i * 80, "rate": 2} for i in range(15)]
    pace_slow = bvc.pace_of(rows_slow, 100.0, 130.0)
    check(
        "pace_of excludes post-freeze rows after t_settled (60 UPS valid) and catches slow settle (<59.5 UPS)",
        pace_ok is not None
        and pace_ok["ups"] >= fs.DEFAULT_MIN_UPS
        and pace_slow is not None
        and pace_slow["ups"] < fs.DEFAULT_MIN_UPS,
        str((pace_ok, pace_slow)),
    )

    # 2. _shot_confirmed_ready edge cases: missing, tiny, stale mtime, corrupt PNG, valid PNG with OK log.
    shot_dir = tmp / "shot_ready"
    shot_dir.mkdir()
    client_out = shot_dir / "client.out"
    client_out.write_text("", encoding="utf-8")
    t_ready = time.time()
    missing = shot_dir / "missing.png"
    check("_shot_confirmed_ready rejects missing file", not fs._shot_confirmed_ready(missing, client_out, t_ready))

    tiny = shot_dir / "tiny.png"
    tiny.write_bytes(b"12345")
    check("_shot_confirmed_ready rejects tiny file (<100 bytes)", not fs._shot_confirmed_ready(tiny, client_out, t_ready - 5.0))

    corrupt = shot_dir / "corrupt.png"
    corrupt.write_bytes(b"\x89PNG" + b"\x00" * 200)
    client_out.write_text(f"screenshot {corrupt.as_posix()}: OK\n", encoding="utf-8")
    check("_shot_confirmed_ready rejects corrupt PNG bytes", not fs._shot_confirmed_ready(corrupt, client_out, t_ready - 5.0))

    valid_png = shot_dir / "valid.png"
    make_synthetic_png(valid_png, (32, 32), seed=3)
    os.utime(valid_png, (t_ready - 10.0, t_ready - 10.0))
    client_out.write_text(f"screenshot {valid_png.as_posix()}: OK\n", encoding="utf-8")
    check("_shot_confirmed_ready rejects stale pre-t_ready PNG", not fs._shot_confirmed_ready(valid_png, client_out, t_ready))

    os.utime(valid_png, (t_ready + 1.0, t_ready + 1.0))
    check("_shot_confirmed_ready accepts valid post-t_ready PNG with OK log", fs._shot_confirmed_ready(valid_png, client_out, t_ready))

    # 3. _read_profile_line enforces Zenith pack for source builds and rejects built-in-only logs.
    log_zenith = shot_dir / "zenith.log"
    log_zenith.write_text("[profile] packs: Zenith (420), Built-in (12); add-ons: none\n", encoding="utf-8")
    log_no_zenith = shot_dir / "no_zenith.log"
    log_no_zenith.write_text("[profile] packs: Built-in (12); add-ons: none\n", encoding="utf-8")
    got_line = fs._read_profile_line(log_zenith, is_exe=False, allow_no_zenith=False)
    rejected_no_zenith = False
    try:
        fs._read_profile_line(log_no_zenith, is_exe=False, allow_no_zenith=False)
    except SystemExit:
        rejected_no_zenith = True
    check(
        "_read_profile_line accepts Zenith [profile] and rejects log missing Zenith pack",
        "Zenith (420)" in got_line and rejected_no_zenith,
        str((got_line, rejected_no_zenith)),
    )

    # 4. Mocked capture_spot lifecycle: speed freeze/unfreeze on success & error, pause unfreeze on error, cleanup.
    class FakeProc:
        def __init__(self, pid: int = 424242) -> None:
            self.pid = pid
            self.killed = False

        def poll(self):
            return 0 if self.killed else None

    def run_mock_spot(
        freeze_mode: str,
        fail_shot: bool,
        fail_freeze_attempts: int = 0,
    ) -> tuple[list[str], list[str], dict, list[int], bool, dict | None]:
        rcon_cmds: list[str] = []
        events: list[str] = []
        popen_kwargs_seen: dict = {}
        killed_pids: list[int] = []
        poller_stopped = [False]
        freeze_failures_left = [fail_freeze_attempts]
        spot_out = tmp / f"mock_{freeze_mode}_{'fail' if fail_shot else 'ok'}_{fail_freeze_attempts}"
        spot_out.mkdir(parents=True, exist_ok=True)
        cfg = spot_out / "settings.cfg"
        a = fs.parse_args(["--settle", "0", "--freeze-mode", freeze_mode, "--freeze-rest", "0", "--no-probe"])
        fs.write_settings(cfg, a)
        sp = a.spots[0]
        (spot_out / f"spot_{sp.label}_godot.log").write_text(
            "[profile] packs: Zenith (420); add-ons: none\n", encoding="utf-8"
        )
        proc = FakeProc(pid=5150)

        class FakeSrv:
            def rcon(self, cmd_str: str, timeout: float = 10.0) -> str:
                rcon_cmds.append(cmd_str)
                events.append(cmd_str)
                if freeze_failures_left[0] > 0:
                    freeze_failures_left[0] -= 1
                    raise OSError("simulated freeze RCON error")
                return ""

        class FakePoller:
            def __init__(self, _srv, _out, every=2.0) -> None:
                self._started_at = time.time()

            def start(self):
                return self

            def stop(self):
                poller_stopped[0] = True
                events.append("poller.stop")
                base = self._started_at - 10.0
                return [{"t": base + i * 0.5, "tick": 1000 + i * 30, "rate": 0} for i in range(40)]

        def fake_popen(_cmd, **kwargs):
            popen_kwargs_seen.update(kwargs)
            return proc

        def fake_wait_join(_a, _sp, _cl, _srv, _co, _gl, _tc):
            return time.time() - 5.0

        def fake_wait_shot(_a, _sp, _cl, scheduled, _co, _pre, _tr):
            if fail_shot:
                raise SystemExit("simulated shot timeout")
            chosen = scheduled[0][1]
            make_synthetic_png(chosen, (64, 36), seed=7)
            return chosen

        def fake_kill_tree(pid: int) -> None:
            killed_pids.append(pid)
            proc.killed = True

        result = None
        srv = FakeSrv()
        with (
            mock.patch.object(fs.subprocess, "Popen", side_effect=fake_popen),
            mock.patch.object(fs, "ScratchTickPoller", FakePoller),
            mock.patch.object(bvc, "kill_tree", side_effect=fake_kill_tree),
            mock.patch.object(fs, "_wait_for_join", side_effect=fake_wait_join),
            mock.patch.object(fs, "_wait_for_settled_shot", side_effect=fake_wait_shot),
            mock.patch.object(fs.time, "sleep"),
        ):
            try:
                result = fs.capture_spot(a, sp, "godot.exe", TOOLS.parent, srv, spot_out, cfg, [])
            except SystemExit:
                if not fail_shot:
                    raise
        return rcon_cmds, events, popen_kwargs_seen, killed_pids, poller_stopped[0], result

    cmds_ok, events_ok, popen_ok, killed_ok, stopped_ok, res_ok = run_mock_spot("speed", fail_shot=False)
    expected_cnw = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    check(
        "capture_spot (speed, success): stops poller BEFORE freeze, passes CREATE_NO_WINDOW, restores game.speed=1, kills client, PASS",
        cmds_ok == ["/sc game.speed = 0.01", "/sc game.speed = 1"]
        and events_ok == ["poller.stop", "/sc game.speed = 0.01", "/sc game.speed = 1"]
        and (expected_cnw == 0 or popen_ok.get("creationflags") == expected_cnw)
        and killed_ok == [5150]
        and stopped_ok is True
        and res_ok is not None
        and res_ok["ups_ok"] is True
        and res_ok["freeze_ok"] is True
        and res_ok["status"] == "PASS"
        and pathlib.Path(res_ok["screenshot"]).exists()
        and not (pathlib.Path(res_ok["screenshot"]).parent / "_tmp_160").exists(),
        str((cmds_ok, events_ok, popen_ok.get("creationflags"), killed_ok, stopped_ok, res_ok)),
    )

    cmds_err, events_err, _popen_err, killed_err, stopped_err, _ = run_mock_spot("speed", fail_shot=True)
    check(
        "capture_spot (speed, error): poller stopped before freeze, finally restores game.speed=1, kills client",
        cmds_err == ["/sc game.speed = 0.01", "/sc game.speed = 1"]
        and events_err == ["poller.stop", "/sc game.speed = 0.01", "/sc game.speed = 1"]
        and killed_err == [5150]
        and stopped_err is True,
        str((cmds_err, events_err, killed_err, stopped_err)),
    )

    cmds_pause, events_pause, _popen_pause, killed_pause, stopped_pause, _ = run_mock_spot("pause", fail_shot=True)
    check(
        "capture_spot (pause, error): poller stopped before pause, finally restores game.tick_paused=false, kills client",
        cmds_pause == ["/sc game.tick_paused = true", "/sc game.tick_paused = false"]
        and events_pause == ["poller.stop", "/sc game.tick_paused = true", "/sc game.tick_paused = false"]
        and killed_pause == [5150]
        and stopped_pause is True,
        str((cmds_pause, events_pause, killed_pause, stopped_pause)),
    )

    # 4a. Freeze-on retry once on transient OSError, and if both fail: freeze_ok=False and skip unfreeze.
    cmds_f_retry, _, _, _, _, res_f_retry = run_mock_spot("speed", fail_shot=False, fail_freeze_attempts=1)
    check(
        "capture_spot retries freeze-on once and sets freeze_ok=True, then unfreezes cleanly",
        cmds_f_retry == ["/sc game.speed = 0.01", "/sc game.speed = 0.01", "/sc game.speed = 1"]
        and res_f_retry is not None
        and res_f_retry["freeze_ok"] is True,
        str((cmds_f_retry, res_f_retry)),
    )
    cmds_f_fail, _, _, _, _, res_f_fail = run_mock_spot("speed", fail_shot=False, fail_freeze_attempts=2)
    check(
        "capture_spot records freeze_ok=False when both freeze-on attempts fail and does not send unfreeze",
        cmds_f_fail == ["/sc game.speed = 0.01", "/sc game.speed = 0.01"]
        and res_f_fail is not None
        and res_f_fail["freeze_ok"] is False,
        str((cmds_f_fail, res_f_fail)),
    )

    # 4b. _set_freeze retries unfreeze on transient OSError (attempt 1 fails, attempt 2 succeeds).
    retry_calls: list[str] = []

    class FlakySrv:
        def rcon(self, cmd_str: str, timeout: float = 10.0) -> str:
            retry_calls.append(cmd_str)
            if len(retry_calls) == 1:
                raise OSError("transient RCON timeout")
            return ""

    with mock.patch.object(fs.time, "sleep"):
        ok_retry = fs._set_freeze(FlakySrv(), "speed", False)
    check(
        "_set_freeze retries unfreeze on transient OSError and succeeds on attempt 2",
        ok_retry is True and retry_calls == ["/sc game.speed = 1", "/sc game.speed = 1"],
        str((ok_retry, retry_calls)),
    )

    # 4b2. ScratchServer isolation in capture_build: lock before ScratchServer & save copy, isolated save, stop+cleanup.
    import scratch_server

    build_events: list[str] = []
    srv_root = tmp / "fake_srv_root"
    (srv_root / "mod" / "factorio-3d-bridge").mkdir(parents=True)
    (srv_root / "server" / "saves").mkdir(parents=True)
    src_save = srv_root / "server" / "saves" / "zt.zip"
    src_save.write_bytes(b"FAKEZIP")
    scratch_dir = tmp / "isolated_scratch_data"
    scratch_created: list[dict] = []

    class FakeLock:
        def __init__(self, _path, _who) -> None:
            pass

        def acquire(self) -> None:
            build_events.append("lock.acquire")

        def release(self) -> None:
            build_events.append("lock.release")

    class FakeScratchServer:
        def __init__(self, **kwargs) -> None:
            build_events.append("ScratchServer.__init__")
            scratch_created.append(dict(kwargs))
            self.data_dir = scratch_dir
            self.saves_dir = scratch_dir / "saves"
            self.save_path = self.saves_dir / "scratch.zip"
            self.rcon_cmds: list[str] = []

        def start(self, wait_timeout: float = 30.0) -> None:
            build_events.append("srv.start")
            assert self.save_path.is_file(), "save must be copied into isolated scratch dir before start"
            (self.data_dir / "stdout.log").write_text("scratch server log\n", encoding="utf-8")

        def rcon(self, cmd_str: str, timeout: float = 5.0) -> str:
            self.rcon_cmds.append(cmd_str)
            return ""

        def stop(self) -> None:
            build_events.append("srv.stop")

        def cleanup(self) -> None:
            build_events.append("srv.cleanup")

    def fake_capture_spot(a_arg, sp_arg, _exe, _wt, srv_arg, out_arg, _cfg, _pargs, **_kw):
        build_events.append(f"capture_spot:{sp_arg.label}")
        assert isinstance(srv_arg, FakeScratchServer)
        return {"label": sp_arg.label, "camera": sp_arg.camera_arg(), "status": "PASS"}

    build_out = tmp / "build_iso_out"
    a_iso = fs.parse_args(["--distances", "160", "--worktree", str(srv_root), "--allow-no-zenith-pack"])
    with (
        mock.patch.object(scratch_server, "ScratchServer", FakeScratchServer),
        mock.patch.object(bvc, "Lock", FakeLock),
        mock.patch.object(fs, "_resolve_target", return_value=("godot.exe", srv_root, srv_root, {"line": "p", "args": [], "profile": "bare"}, False)),
        mock.patch.object(fs, "capture_spot", side_effect=fake_capture_spot),
    ):
        meta_iso = fs.capture_build(a_iso, build_out, worktree_str=str(srv_root), label="iso")
    check(
        "capture_build uses ScratchServer after lock.acquire, isolates save, writes weather_clear.json, copies stdout.log, stops+cleans up",
        meta_iso["status"] == "PASS"
        and meta_iso["clear_weather"] is True
        and meta_iso["settle_s"] == 65.0
        and (build_out / "weather_clear.json").is_file()
        and build_events == ["lock.acquire", "ScratchServer.__init__", "srv.start", "capture_spot:160", "srv.stop", "srv.cleanup", "lock.release"]
        and scratch_created[0]["mod_dir"] == srv_root / "mod" / "factorio-3d-bridge"
        and not (srv_root / "server" / "saves" / "farshots.zip").exists()
        and (build_out / "server.out").exists(),
        str((build_events, scratch_created, meta_iso["status"])),
    )

    # 4b3. ScratchTickPoller polls srv.rcon() and writes valid rows for pace_of().
    tick_val = [1000]

    class TickSrv:
        def rcon(self, cmd_str: str, timeout: float = 5.0) -> str:
            if "game.tick" in cmd_str:
                tick_val[0] += 60
                return f"{tick_val[0]}\n"
            return "[Zenith] client on port 36513 rate level 0\n"

    poll_file = tmp / "scratch_poll.jsonl"
    spoller = fs.ScratchTickPoller(TickSrv(), poll_file, every=0.05).start()
    time.sleep(0.18)
    prows = spoller.stop()
    check(
        "ScratchTickPoller collects tick & rate rows over ScratchServer.rcon()",
        len(prows) >= 2 and all(r.get("tick") is not None for r in prows) and poll_file.exists(),
        str(prows),
    )

    # 4c. _read_probe_stats filters out shot == 1 frames (~500 ms stalls) and tolerates shot: None.
    def probe_row(ms: float, shot=0) -> list:
        phases: dict = {"flush": 1.0, "ap_deferred": 0.2}
        if shot is not None and shot != 0:
            phases["shot"] = shot
        elif shot is None:
            phases["shot"] = None
        return [ms] + [0.0] * 11 + [5.0, 0.0, {}, 0, 0, 0, {}, phases, [0, 0, 0, 0]]

    probe_file = tmp / "probe_shot_filter.json"
    frames_with_shots = [probe_row(16.0) for _ in range(19)] + [probe_row(16.0, shot=None), probe_row(520.0, shot=1), probe_row(480.0, shot=1)]
    probe_file.write_text(json.dumps({"frames": frames_with_shots, "engine": {"driver": "d3d12"}}), encoding="utf-8")
    pstats = fs._read_probe_stats(probe_file, [])
    check(
        "_read_probe_stats excludes shot==1 frames, tolerates shot==None, and preserves accurate FPS/p99/max",
        pstats.get("frames") == 20
        and pstats.get("shot_frames_excluded") == 2
        and pstats.get("frame", {}).get("max") == 16.0
        and pstats.get("frame", {}).get("p99") == 16.0
        and pstats.get("fps_p50") == 62.5,
        str(pstats),
    )

    # 4d. _find_save falls back from an empty worktree server/saves/ to main checkout's server/saves/.
    fake_wt = tmp / "empty_wt"
    fake_main = tmp / "fake_main"
    (fake_wt / "server" / "saves").mkdir(parents=True)
    (fake_main / "server" / "saves").mkdir(parents=True)
    main_save = fake_main / "server" / "saves" / "Zenith Test Nauvis.zip"
    main_save.write_bytes(b"PK\x05\x06" + b"\x00" * 18)
    with mock.patch.object(test_profile, "main_checkout", return_value=fake_main):
        found_fallback = fs._find_save(fs.parse_args([]), fake_wt)
    wt_save = fake_wt / "server" / "saves" / "zt.zip"
    wt_save.write_bytes(b"PK\x05\x06" + b"\x00" * 18)
    with mock.patch.object(test_profile, "main_checkout", return_value=fake_main):
        found_local = fs._find_save(fs.parse_args([]), fake_wt)
    check(
        "_find_save falls back to main checkout when worktree server/saves/ is empty, prefers worktree save when present",
        found_fallback == main_save and found_local == wt_save,
        str((found_fallback, found_local)),
    )

    # 4e. compare_directories detects missing spots in either directory (status=FAIL, all_match=False, non-zero exit).
    miss_a = tmp / "miss_a"
    miss_b = tmp / "miss_b"
    miss_out = tmp / "miss_out"
    for dist in ("160", "320", "480"):
        make_synthetic_png(miss_a / f"spot_{dist}.png", (64, 36), seed=2)
    for dist in ("160", "320"):
        make_synthetic_png(miss_b / f"spot_{dist}.png", (64, 36), seed=2)
    rep_miss = fs.compare_directories(miss_a, miss_b, miss_out, label_a="A", label_b="B")
    r_miss_cli = subprocess.run(
        [
            sys.executable, str(TOOLS / "bench" / "far_shots.py"),
            "--side-by-side", str(miss_a), str(miss_b),
            "--out", str(tmp / "miss_out_cli"), "--expect-match",
        ],
        capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=60,
    )
    r_miss_no_expect = subprocess.run(
        [
            sys.executable, str(TOOLS / "bench" / "far_shots.py"),
            "--side-by-side", str(miss_a), str(miss_b),
            "--out", str(tmp / "miss_out_cli_no_expect"),
        ],
        capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=60,
    )
    check(
        "compare_directories records missing_spots, sets status=FAIL & all_match=False, and exits 1 with or without --expect-match",
        rep_miss["status"] == "FAIL"
        and rep_miss["all_match"] is False
        and rep_miss["missing_spots"] == {"in_a": [], "in_b": ["480"]}
        and r_miss_cli.returncode == 1
        and r_miss_no_expect.returncode == 1,
        str((rep_miss, r_miss_cli.returncode, r_miss_no_expect.returncode)),
    )

    # 5. --compare per-side settings isolation & freeze alias flags.
    a_freeze = fs.parse_args(["--freeze-game"])
    a_nofreeze = fs.parse_args(["--no-freeze-game"])
    check(
        "--freeze-game and --no-freeze-game aliases map to speed and off",
        a_freeze.freeze_mode == "speed" and a_nofreeze.freeze_mode == "off",
        str((a_freeze.freeze_mode, a_nofreeze.freeze_mode)),
    )
    cmp_a = fs.parse_args([
        "--compare",
        "--client-setting", "shadows=medium",
        "--client-setting-a", "view_radius=4",
        "--client-setting-b", "view_radius=12",
    ])
    cfg_a = tmp / "cmp_a.cfg"
    cfg_b = tmp / "cmp_b.cfg"
    fs.write_settings(cfg_a, cmp_a, cmp_a.client_setting_a)
    fs.write_settings(cfg_b, cmp_a, cmp_a.client_setting_b)
    txt_a = cfg_a.read_text(encoding="utf-8")
    txt_b = cfg_b.read_text(encoding="utf-8")
    check(
        "--compare side A and side B settings stay isolated while sharing --client-setting",
        'shadows="medium"' in txt_a and "view_radius=4" in txt_a and "view_radius=12" not in txt_a
        and 'shadows="medium"' in txt_b and "view_radius=12" in txt_b and "view_radius=4" not in txt_b,
        f"A={txt_a!r} B={txt_b!r}",
    )


def main() -> int:
    with tempfile.TemporaryDirectory() as td:
        tmp = pathlib.Path(td)
        test_cli_and_settings(tmp)
        test_commands_and_dry_run(tmp)
        test_images_and_side_by_side(tmp)
        test_freeze_poller_and_lifecycle(tmp)

    print("all passed" if not failures else f"{len(failures)} failed: {', '.join(failures)}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
