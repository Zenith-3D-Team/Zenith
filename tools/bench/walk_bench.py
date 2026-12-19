#!/usr/bin/env python3
"""walk_bench.py: how smooth walking is, measured as a player has it (walk-stutter task 1).

One live run: a headless Factorio server on a copy of the bus save, the client windowed (muted) running the
stutter probe's walk (route `fast`: two laps round where it joined at the character's own speed), and a short
summary of the walk's frames. Nothing else is recorded: no `--belt-capture`, no `--belt-draw-dump`, no
screenshots (each of those cost the earlier walks real frame time and gigabytes of disk). With the render thread
on its own the probe reads nothing of the renderer's on the main thread (stutter_probe.gd, walk-t1), so the
numbers are the game's, not the probe's.

    python tools/bench/walk_bench.py [--worktree <checkout>] [--save <bus save>] [--at=-62,-26]
        [--profile shipped|bare | --bare] [--render-thread separate|safe] [--camera top|free|<yaw>,<pitch>,<dist>[,ortho]]
        [--view window|4k-dlss] [--exe <Zenith.exe>] [--ports 35620,35621,35622] [--out <dir>] [--dry-run]
    python tools/bench/walk_bench.py --summarize <probe.json>     (the summary of a kept run again)
    python tools/bench/walk_bench.py --route fly --mock --headless [--fly-speed 128]   (cam-spike F0, no Factorio)

Prints frame, main-thread and render-wait p50 / p90 / p99 / max, the render thread's lag, the 100-300 ms stalls
(how many and how far apart: the earlier walks had one about every 1.3 s) and the worst 10 frames' parts; writes
`summary.json` (not the frames) beside the probe's own `probe.json` in the run folder.

- frame: the probe's frame-to-frame time. render wait: the frame's `flush` (the end of `_process` to the
  renderer's pre-draw) less its deferred calls (`ap_deferred`, which run first in it): navigation and the
  engine's sync, which waits for the render thread. main: the frame less that wait (every script, deferred
  calls, freed nodes, physics, the draw call: the main thread's own time). rt lag: how long after the end of a
  frame's scripts the render thread reached a stamp queued then (`rt_lag`, only with the render thread on its
  own). `summary.json` keeps the engine's conditions too: the driver and method, the render thread, the worker
  pool's cap, the 3D scaling, and the client's "Upscaling:" lines (whether DLSS really ran or fell back).
- `--view window` (default): 1920x1080 windowed (1600x900 before), the walk's ortho test camera (`--camera top`, --size tiles high).
  `--view 4k-dlss`: the owner's target view: 3840x2160 full screen, NVIDIA DLSS at 66% render scale, the
  player's OK for DLSS given for this run (`--dlss-consent=yes`), no fps cap and no vsync, the normal angled view
  (`--camera free`), the render thread on its own. DLSS needs an exported build with our template and our
  Streamline build (`tools/release/package.py --windows-template ... --ship-nvidia`): pass `--exe`. Everything goes
  in the run's own settings file, never the player's.
- `--exe <Zenith.exe>`: run an exported build (its own pack and add-ons, as packaged: no `--profile`); its
  folder's `server/` and `mod/` start the server, as a release zip carries them. `--driver d3d12|vulkan` pins
  the renderer (`--rendering-driver`); otherwise the build's or the player's choice, recorded. The default runs the checkout's
  client with Godot's console build (`--godot`).
- `--route fly` (cam-spike F0): the camera taken as the Cinematic camera's free camera has it and flown (level at
  `--fly-speed` tiles a second, a climb to 300 tiles, a half-turn up there, down, back, a 1,500-tile blend, the
  1.4 s glide back, a 400-tile cut, the hand-back). The summary adds a table by leg: frame, main, render wait and
  "scripts" (the frame less the engine's pre/after-process parts, the R&D's measure) p50/p90/p99/max, the camera's
  speed, cuts, level-of-detail switches and cross-fade copies, new surfaces and MultiMesh nodes a second, pipelines
  compiled in frames over 16.7 ms, the main thread's CPU ms in its slowest frames, and Terrain Elevation's
  `[te-timers]` lines (`--te-timers` is passed). `--mock`: against `tools/mock_server.py --busy` instead of a
  Factorio server (nothing of the player's started). `--headless`: no window (main-thread numbers only; every
  renderer cost is missing).
- It stops the client it starts and every factorio.exe started from the server root's folders (as
  belt_view_check's stop_server does: use a server root no other live run uses); `--lock <file>` waits for other
  live runs holding it.
"""
from __future__ import annotations

import argparse
import json
import math
import pathlib
import shutil
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(ROOT / "tools"))

VIEWS = ("window", "4k-dlss")
STALL_MIN_MS, STALL_MAX_MS = 100.0, 300.0
# The settings file's [graphics] lines per view (settings.gd keys; strings quoted as ConfigFile writes them).
VIEW_SETTINGS = {
    "window": ['window_mode="windowed"', 'resolution="1920x1080"'],
    "4k-dlss": ['window_mode="fullscreen"', 'resolution="3840x2160"', 'upscaler="dlss"', "render_scale=0.66",
                "dlss_consent=true", "fps_cap=0", "vsync=false", "render_thread=true"],
}
VIEW_ARGS = {"window": [], "4k-dlss": ["--dlss-consent=yes"]}
VIEW_CAMERA = {"window": "top", "4k-dlss": "free"}


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    import test_profile
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--worktree", default=str(ROOT), help="the checkout whose client runs (default this one)")
    ap.add_argument("--exe", default="", help="an exported Zenith.exe to run instead of the checkout's client")
    ap.add_argument("--godot", default="", help="Godot's console build for the checkout's client")
    ap.add_argument("--server-root", default="", help="the folder whose server/ and mod/ start Factorio "
                    "(default: the exe's folder with --exe, else the worktree)")
    ap.add_argument("--save", default="", help="the bus save (copied; default <server root>/server/saves/Zenith Test Nauvis.zip, the standard save, or zt.zip where it is missing)")
    ap.add_argument("--at", default="-62,-26", help="where the character starts (the bus)")
    ap.add_argument("--surface", default="", help="the surface the character is put on with --at (e.g. nauvis: a save "
                    "left on a space platform); default: the one it is on")
    ap.add_argument("--route", default="fast", help="the stutter probe's route (stutter_probe.gd ROUTES)")
    ap.add_argument("--warmup", type=float, default=70.0, help="the probe's warm-up, s after the world is ready")
    ap.add_argument("--render-thread", choices=("separate", "safe"), default="separate")
    ap.add_argument("--driver", choices=("", "d3d12", "vulkan"), default="", help="pin the renderer (--rendering-driver)")
    ap.add_argument("--join-timeout", type=float, default=240.0, help="s the client may take to join (shader warm-up)")
    ap.add_argument("--view", choices=VIEWS, default="window")
    ap.add_argument("--camera", default="", help="top (the walk's ortho test camera), free (the normal angled view), "
                    "or the client's <yaw>,<pitch>,<distance>[,ortho]; default: the view's")
    ap.add_argument("--size", type=float, default=60.0, help="tiles the top camera frames top to bottom")
    ap.add_argument("--hold60", choices=("on", "off"), default="on")
    ap.add_argument("--ports", default="35620,35621,35622", help="UDP, game and RCON ports (the client gets UDP+3)")
    ap.add_argument("--timeout", type=float, default=600.0, help="s the client may take from start to its own quit")
    ap.add_argument("--client-arg", action="append", default=[], help="another client argument (after --)")
    ap.add_argument("--engine-arg", action="append", default=[], help="another engine argument (before --)")
    ap.add_argument("--client-setting", action="append", default=[], help="another [graphics] line, key=value")
    ap.add_argument("--lock", default="")
    ap.add_argument("--out", default="", help="run folder (default art-src/bench/walk/<time>)")
    ap.add_argument("--dry-run", action="store_true", help="print the client's command and settings, run nothing")
    ap.add_argument("--summarize", default="", help="summarize a kept probe.json, no run")
    ap.add_argument("--fly-speed", type=float, default=0.0, help="route fly: the level legs' tiles a second (probe default 64)")
    ap.add_argument("--mock", action="store_true", help="against tools/mock_server.py --busy, no Factorio")
    ap.add_argument("--headless", action="store_true", help="no window (Godot's --headless): main-thread numbers only")
    ap.add_argument("--diagnostic", action="store_true", help="explicit short/diagnostic run (relaxed duration check; never qualifies production targets)")
    test_profile.add_arguments(ap)
    a = ap.parse_args(argv)
    a.port_list = [int(p) for p in a.ports.split(",")]
    if len(a.port_list) != 3:
        ap.error("--ports takes three ports: UDP, game, RCON")
    a.at_xy = tuple(float(v) for v in a.at.split(","))
    a.camera = a.camera or ("free" if a.route == "fly" else VIEW_CAMERA[a.view])  # (fly: the normal angled view taken)
    if a.view == "4k-dlss" and a.render_thread != "separate":
        ap.error("--view 4k-dlss runs with the render thread on its own")
    if a.exe and (a.profile or a.bare):
        ap.error("--exe runs an exported build as packaged: no --profile/--bare")
    return a


# [meta] lines: full_screen_resolution set, so settings.gd's one-time cleanup (_full_screen_resolution_once) never
# drops the run's resolution in full screen.
# ssao_off: without it settings.gd's one-time SSAO migration turns ssao off in every run's file (run_matrix.ps1
# has it too), so a --client-setting ssao=true never reached the client.
META_LINES = ["full_screen_resolution=true", "ssao_off=true"]


def write_settings(path: pathlib.Path, a) -> None:
    """The run's own settings file: belt_view_check's (Belt updates automatic, --hold60), the view's lines, then
    the [meta] lines above added to its [meta] section (the file's last)."""
    import belt_view_check as bvc
    bvc.settings_file(path, "automatic", a.hold60, settings_lines(a))
    text = path.read_text()
    if "[meta]" not in text:
        text += "\n[meta]\n\n"
    path.write_text(text.rstrip("\n") + "\n" + "".join(line + "\n" for line in META_LINES))
    import cfg_check
    cfg_check.require_valid(path)


def settings_lines(a) -> list[str]:
    """The run's own settings file's [graphics] lines past the belt ones: the view's, then --client-setting."""
    return list(VIEW_SETTINGS[a.view]) + list(a.client_setting)


def camera_value(a) -> str | None:
    if a.camera == "free":
        return None
    if a.camera == "top":
        return "0,85,%.2f,ortho" % (a.size / 0.65)  # belt_view_check.camera_arg's (camera_rig.gd's ortho size)
    return a.camera


def client_command(a, exe: str, out: pathlib.Path, cfg: pathlib.Path, profile_args: list[str]) -> list[str]:
    """Engine arguments (muted, a log file in the run folder, the render thread) then the client's after --."""
    ports = a.port_list
    cmd = [exe]
    if not a.exe:
        cmd += ["--path", str(pathlib.Path(a.worktree) / "client")]
    if getattr(a, "headless", False):
        cmd.append("--headless")
    cmd += ["--audio-driver", "Dummy", "--log-file", str((out / "godot.log").resolve()),
            "--render-thread", a.render_thread, *(["--rendering-driver", a.driver] if a.driver else []), *a.engine_arg, "--",
            "--factorio-port=%d" % ports[0], "--port=%d" % (ports[0] + 3), "--settings-file=%s" % cfg, *profile_args]
    cam = camera_value(a)
    if cam:
        cmd.append("--camera=%s" % cam)
    cmd += ["--sky=@0", "--stutter-probe=%s@%s" % (out / "probe.json", a.route), "--probe-warmup=%d" % int(a.warmup)]
    if getattr(a, "fly_speed", 0.0):
        cmd.append("--probe-fly-speed=%g" % a.fly_speed)
    if a.route == "fly":
        cmd.append("--te-timers")
    cmd += VIEW_ARGS[a.view] + list(a.client_arg)
    return cmd


# --- the summary ------------------------------------------------------------------------------------------

# Expected nominal route durations (seconds) from stutter_probe.gd ROUTES for incomplete-run detection.
EXPECTED_ROUTE_SECONDS = {
    "busy": 60.0,
    "bus": 63.0,
    "short": 6.0,
    "fast": 86.0,
    "sway": 21.0,
    "stand": 30.0,
    "stand12": 12.0,
    "busystand": 33.0,
    "join": 90.0,
    "stand75": 75.0,
    "stand120": 120.0,
    "fight": 150.0,
    "shot": 10.0,
    "pan": 36.0,
    "turn": 26.0,
    "laps": 52.0,
    "fly": 39.9,
}

NONNEGATIVE_PHASE_KEYS = (
    "flush", "draw", "present", "pre_process", "after_process",
    "ap_deferred", "rt_lag", "cpu",
)


def _is_finite_number(v: object) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(float(v))


def validate_probe(
    probe: object,
    *,
    route: str = "",
    info: dict | None = None,
    diagnostic: bool = False,
) -> dict:
    """Validate probe payload and run state; never silently accept empty, malformed, non-finite, or incomplete runs."""
    reasons: list[str] = []
    details: dict = {}
    if not isinstance(probe, dict):
        return {
            "valid": False,
            "status": "INVALID",
            "reasons": ["MALFORMED_PROBE"],
            "diagnostic": bool(diagnostic),
            "valid_frames": 0,
            "invalid_frames": 0,
            "details": {"error": f"probe root must be dict, got {type(probe).__name__}"},
        }

    if probe.get("incomplete"):
        reasons.append("INCOMPLETE_PROBE")
        details["probe_incomplete"] = probe.get("incomplete")

    run_info = info or {}
    if run_info.get("client_quit") is False:
        reasons.append("CLIENT_TIMEOUT")
    exit_code = run_info.get("client_exit_code")
    if exit_code is not None and exit_code != 0:
        reasons.append("CLIENT_NONZERO_EXIT")
        details["client_exit_code"] = exit_code

    raw_frames = probe.get("frames")
    if not isinstance(raw_frames, list):
        reasons.append("MALFORMED_FRAMES")
        return {
            "valid": False,
            "status": "INVALID",
            "reasons": reasons,
            "diagnostic": bool(diagnostic),
            "valid_frames": 0,
            "invalid_frames": 0,
            "details": details,
        }
    if len(raw_frames) == 0:
        reasons.append("EMPTY_FRAMES")
        return {
            "valid": False,
            "status": "INVALID",
            "reasons": reasons,
            "diagnostic": bool(diagnostic),
            "valid_frames": 0,
            "invalid_frames": 0,
            "details": details,
        }

    valid_frames = 0
    invalid_frames = 0
    non_finite_count = 0
    invalid_timing_count = 0
    malformed_row_count = 0
    total_ms = 0.0
    recorded_legs: set[int] = set()

    for row in raw_frames:
        if not isinstance(row, list) or not row:
            malformed_row_count += 1
            invalid_frames += 1
            continue
        frame_val = row[0]
        if not _is_finite_number(frame_val):
            non_finite_count += 1
            invalid_frames += 1
            continue
        frame_ms = float(frame_val)
        if frame_ms <= 0.0:
            invalid_timing_count += 1
            invalid_frames += 1
            continue
        if len(row) > 12 and row[12] is not None:
            if not _is_finite_number(row[12]):
                non_finite_count += 1
                invalid_frames += 1
                continue
            if float(row[12]) < 0.0:
                invalid_timing_count += 1
                invalid_frames += 1
                continue
        if len(row) > 19 and row[19] is not None and not isinstance(row[19], dict):
            malformed_row_count += 1
            invalid_frames += 1
            continue
        ph = _phases(row)
        bad_phase = False
        for k, v in ph.items():
            if isinstance(v, (int, float)) and not isinstance(v, bool):
                if not math.isfinite(float(v)):
                    non_finite_count += 1
                    bad_phase = True
                    break
                if (k.startswith("w_") or k in NONNEGATIVE_PHASE_KEYS) and float(v) < 0.0:
                    invalid_timing_count += 1
                    bad_phase = True
                    break
        if bad_phase:
            invalid_frames += 1
            continue
        if "leg" in ph and _is_finite_number(ph["leg"]):
            recorded_legs.add(int(ph["leg"]))
        valid_frames += 1
        total_ms += frame_ms

    if malformed_row_count:
        reasons.append("MALFORMED_FRAME_ROW")
    if non_finite_count:
        reasons.append("NON_FINITE_TIMING")
    if invalid_timing_count:
        reasons.append("INVALID_TIMING")
    if valid_frames == 0 and "EMPTY_FRAMES" not in reasons:
        reasons.append("NO_VALID_FRAMES")

    seconds = total_ms / 1000.0
    expected_s = probe.get("expected_seconds", probe.get("duration_s"))
    if _is_finite_number(expected_s) and float(expected_s) > 0.0:
        exp = float(expected_s)
        if not diagnostic and seconds < exp * 0.5:
            reasons.append("INCOMPLETE_DURATION")
            details["recorded_seconds"] = round(seconds, 2)
            details["expected_seconds"] = exp
    elif not diagnostic and route in EXPECTED_ROUTE_SECONDS:
        exp = EXPECTED_ROUTE_SECONDS[route]
        if seconds < exp * 0.25:
            reasons.append("INCOMPLETE_DURATION")
            details["recorded_seconds"] = round(seconds, 2)
            details["expected_seconds"] = exp

    legs = probe.get("legs")
    if isinstance(legs, list) and legs and not diagnostic:
        missing_legs = [i for i in range(len(legs)) if i not in recorded_legs]
        if missing_legs:
            reasons.append("INCOMPLETE_LEGS")
            details["missing_legs"] = missing_legs

    details["valid_frames"] = valid_frames
    details["invalid_frames"] = invalid_frames
    if malformed_row_count or non_finite_count or invalid_timing_count:
        details["malformed_rows"] = malformed_row_count
        details["non_finite_rows"] = non_finite_count
        details["invalid_timing_rows"] = invalid_timing_count

    valid = len(reasons) == 0
    return {
        "valid": valid,
        "status": "PASS" if valid else "INVALID",
        "reasons": reasons,
        "diagnostic": bool(diagnostic),
        "valid_frames": valid_frames,
        "invalid_frames": invalid_frames,
        "details": details,
    }


def pct(values: list[float], p: float) -> float:
    """The probe's percentile (stutter_probe.gd pct): the ceil(p*n)-th smallest."""
    if not values:
        return 0.0
    s = sorted(values)
    return s[min(max(int(math.ceil(p * len(s))) - 1, 0), len(s) - 1)]


def stats(values: list[float]) -> dict:
    return {"n": len(values), "p50": round(pct(values, 0.5), 2), "p90": round(pct(values, 0.9), 2),
            "p99": round(pct(values, 0.99), 2), "max": round(max(values), 2) if values else 0.0}


def _phases(row: list) -> dict:
    return row[19] if len(row) > 19 and isinstance(row[19], dict) else {}


def frame_parts(row: list) -> dict:
    """One probe frame's numbers: frame, render wait (flush less its deferred calls), main (the frame less that
    wait), rt lag (or None)."""
    ph = _phases(row)
    process = float(row[12]) if len(row) > 12 and _is_finite_number(row[12]) else 0.0
    flush_v = float(ph.get("flush", 0.0)) if _is_finite_number(ph.get("flush", 0.0)) else 0.0
    apd_v = float(ph.get("ap_deferred", 0.0)) if _is_finite_number(ph.get("ap_deferred", 0.0)) else 0.0
    wait = max(0.0, flush_v - apd_v)
    frame = float(row[0])
    rt_raw = ph.get("rt_lag")
    rt_lag = float(rt_raw) if _is_finite_number(rt_raw) else None
    rt_behind = int(ph.get("rt_behind", 0)) if _is_finite_number(ph.get("rt_behind", 0)) else 0
    return {"frame": frame, "process": process, "main": max(0.0, frame - wait), "render_wait": wait,
            "rt_lag": rt_lag, "rt_behind": rt_behind}


def worst_parts(row: list, most: int = 8) -> dict:
    """A frame's largest named parts: the probe's phases (ms, not counts) and its _process subtrees."""
    parts = {}
    for k, v in _phases(row).items():
        if isinstance(v, (int, float)) and (k.startswith("w_") or k in ("flush", "draw", "present", "pre_process",
                                                                        "after_process", "ap_deferred", "rt_lag")):
            parts[k] = float(v)
    if len(row) > 14 and isinstance(row[14], dict):
        for k, v in row[14].items():
            parts["seg:" + k] = float(v)
    top = sorted(parts.items(), key=lambda kv: -kv[1])[:most]
    return {k: round(v, 2) for k, v in top}


def summarize(probe: dict) -> dict:
    """The walk's summary from the probe's output (its `frames`, the walk; screenshot frames are apart)."""
    raw_frames = probe.get("frames", []) if isinstance(probe, dict) else []
    frames = [r for r in raw_frames if isinstance(r, list) and r and _is_finite_number(r[0]) and float(r[0]) > 0.0]
    rows = [frame_parts(r) for r in frames]
    lags = [r["rt_lag"] for r in rows if r["rt_lag"] is not None]
    # The stalls: frames of 100-300 ms, placed by the sum of the frame times before them.
    t = 0.0
    stall_at = []
    over = 0
    for r in rows:
        if STALL_MIN_MS <= r["frame"] <= STALL_MAX_MS:
            stall_at.append(t)
        elif r["frame"] > STALL_MAX_MS:
            over += 1
        t += r["frame"] / 1000.0
    gaps = [b - a for a, b in zip(stall_at, stall_at[1:])]
    worst = sorted(frames, key=lambda r: -float(r[0]))[:10]
    return {
        "frames": len(rows), "seconds": round(t, 2),
        "frame": stats([r["frame"] for r in rows]),
        "main": stats([r["main"] for r in rows]),
        "render_wait": stats([r["render_wait"] for r in rows]),
        "rt_lag": stats(lags) if lags else None,
        "rt_behind_frames": sum(r["rt_behind"] for r in rows),
        "over": {"16.7": sum(1 for r in rows if r["frame"] > 16.7), "33": sum(1 for r in rows if r["frame"] > 33.0),
                 "50": sum(1 for r in rows if r["frame"] > 50.0)},
        "stalls": {"100_300": len(stall_at), "over_300": over, "share": round(len(stall_at) / len(rows), 4) if rows else 0.0,
                   "gap_p50_s": round(pct(gaps, 0.5), 2) if gaps else None},
        "worst": [{"frame": round(float(r[0]), 2), **{k: round(v, 2) for k, v in frame_parts(r).items()
                                                      if k in ("main", "render_wait", "rt_lag") and v is not None},
                   "parts": worst_parts(r)} for r in worst],
        **({"legs": by_leg(probe), "fly_speed": probe.get("fly_speed")} if probe.get("legs") else {}),
    }


def _scripts_ms(row: list) -> float:
    """The frame less the engine's own parts before and after the scripts (the cam-spike R&D's "scripts")."""
    ph = _phases(row)
    return max(0.0, float(row[0]) - float(ph.get("pre_process", 0.0)) - float(ph.get("after_process", 0.0)))


def by_leg(probe: dict) -> list:
    """Route fly (cam-spike F0): the frames by leg (the probe's `leg` index and `legs` names)."""
    frames = [r for r in probe.get("frames", []) if isinstance(r, list) and r and _is_finite_number(r[0]) and float(r[0]) > 0.0]
    names = probe.get("legs") or []
    groups: dict = {}
    for r in frames:
        leg = _phases(r).get("leg")
        if leg is None:
            continue
        groups.setdefault(int(leg), []).append(r)
    out = []
    for leg in sorted(groups):
        rows = groups[leg]
        parts = [frame_parts(r) for r in rows]
        secs = sum(float(r[0]) for r in rows) / 1000.0 or 1e-9
        ph = [_phases(r) for r in rows]
        speeds = [float(p["cam_v"]) for p in ph if "cam_v" in p]
        slow = [r for r in rows if float(r[0]) > 16.7]
        worst = sorted(rows, key=lambda r: -float(r[0]))[:3]
        out.append({
            "leg": leg, "name": names[leg] if leg < len(names) else str(leg), "frames": len(rows), "seconds": round(secs, 2),
            "frame": stats([float(r[0]) for r in rows]), "scripts": stats([_scripts_ms(r) for r in rows]),
            "main": stats([q["main"] for q in parts]), "render_wait": stats([q["render_wait"] for q in parts]),
            "over_8": sum(1 for r in rows if _scripts_ms(r) > 8.0), "over_16_7": len(slow),
            "cam_speed": {"p50": round(pct(speeds, 0.5), 1), "max": round(max(speeds), 1) if speeds else 0.0},
            "cuts": sum(int(p.get("cut", 0)) for p in ph),
            "lod_switches_s": round(sum(int(p.get("lod_sw", 0)) for p in ph) / secs, 1),
            "lod_switches_max": max([int(p.get("lod_sw", 0)) for p in ph] or [0]),
            "fade_copies_s": round(sum(int(p.get("c_lod_fades", 0)) for p in ph) / secs, 1),
            "surfaces_s": round(sum(int(p.get("c_surfaces", 0)) for p in ph) / secs, 1),
            "mmi_s": round(sum(int(p.get("c_mmi", 0)) for p in ph) / secs, 1),
            "nodes_s": round(sum(max(0, int(p.get("nodes_delta", 0))) for p in ph) / secs, 1),
            "pipelines_in_slow": sum(int(v) for r in slow for k, v in _phases(r).items() if k.startswith("pl_")),
            "lods_ms_s": round(sum(float(p.get("w_lods", 0.0)) for p in ph) / secs, 1),
            "cut_ms_max": round(max([float(p.get("w_x_cut", 0.0)) for p in ph] or [0.0]), 2),
            "worst": [{"frame": round(float(r[0]), 2), "cpu": _phases(r).get("cpu"), "parts": worst_parts(r, 5)} for r in worst],
        })
    return out


def format_legs(legs: list) -> str:
    out = ["by leg (scripts = frame less the engine's pre/after-process parts; ms):"]
    for g in legs:
        sc = g["scripts"]
        out.append("  %-12s %5.1f s scripts p50 %5.1f p90 %5.1f p99 %5.1f max %6.1f | >8 %3d >16.7 %3d | cam %4.0f/%4.0f t/s | "
                   "cuts %d | lod sw %5.1f/s (max %d) fades %4.1f/s | surf %5.1f/s mmi %5.1f/s | pl in slow %d | cut ms %.1f" % (
                       g["name"], g["seconds"], sc["p50"], sc["p90"], sc["p99"], sc["max"], g["over_8"], g["over_16_7"],
                       g["cam_speed"]["p50"], g["cam_speed"]["max"], g["cuts"], g["lod_switches_s"], g["lod_switches_max"],
                       g["fade_copies_s"], g["surfaces_s"], g["mmi_s"], g["pipelines_in_slow"], g["cut_ms_max"]))
    return "\n".join(out)


def te_timer_lines(logs: list) -> int:
    """Terrain Elevation's `[te-timers]` lines in the client's logs (the add-on's --te-timers)."""
    n = 0
    for path in logs:
        try:
            n = max(n, pathlib.Path(path).read_text(encoding="utf-8", errors="replace").count("[te-timers]"))
        except OSError:
            continue
    return n


def engine_conditions(probe: dict, logs: list) -> dict:
    """The engine's conditions: the probe's `engine` record (driver, method, render thread, worker pool cap,
    3D scaling) and from the client's logs the renderer's start line's API (no device name) and the
    "Upscaling:" lines (DLSS through the engine hook, or what it fell back to)."""
    eng = dict(probe.get("engine") or {})
    api, upscaling = "", []
    for path in logs:
        try:
            text = pathlib.Path(path).read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        for line in text.splitlines():
            if not api and " - Using Device" in line and line.startswith(("D3D12", "Vulkan", "OpenGL", "Metal")):
                api = line.split(" - Using Device", 1)[0].strip()
            if line.startswith("Upscaling:"):
                # The runtime folder after " from " can be a user path on another PC: keep it out of summary.json.
                kept = line.strip().split(" from ", 1)[0][:200]
                if kept not in upscaling:
                    upscaling.append(kept)
    eng["api"] = api
    eng["upscaling"] = upscaling
    eng["dlss_ran"] = any("NVIDIA DLSS through the engine hook" in u for u in upscaling)
    return eng


def format_summary(s: dict) -> str:
    def line(name, st):
        return "  %-12s p50 %7.2f  p90 %7.2f  p99 %7.2f  max %8.2f ms" % (name, st["p50"], st["p90"], st["p99"], st["max"])
    out = ["walk: %d frames over %.1f s; over 16.7 ms %d, over 33 ms %d, over 50 ms %d" % (
        s["frames"], s["seconds"], s["over"]["16.7"], s["over"]["33"], s["over"]["50"]),
        line("frame", s["frame"]), line("main", s["main"]), line("render wait", s["render_wait"])]
    if s["rt_lag"]:
        out.append(line("rt lag", s["rt_lag"]) + " (%d frames still behind a frame on)" % s["rt_behind_frames"])
    else:
        out.append("  rt lag       none (the render thread isn't on its own, or --probe-render-reads=old)")
    st = s["stalls"]
    out.append("stalls of 100-300 ms: %d (%.1f%% of frames), over 300 ms: %d; median gap between them %s" % (
        st["100_300"], st["share"] * 100.0, st["over_300"], "%.2f s" % st["gap_p50_s"] if st["gap_p50_s"] is not None else "-"))
    eng = (s.get("run") or {}).get("engine") or s.get("engine")
    if eng:
        out.append("engine: %s (%s, %s), render thread %s, worker pool cap %s of %s processors, 3D scaling mode %s at %s; DLSS %s" % (
            eng.get("api") or eng.get("driver", "?"), eng.get("driver", "?"), eng.get("method", "?"), eng.get("render_thread", "?"),
            eng.get("worker_pool_max_threads", "?"), eng.get("processors", "?"), eng.get("scaling_3d_mode", "?"),
            eng.get("scaling_3d_scale", "?"), "ran" if eng.get("dlss_ran") else "did not run"))
        for u in eng.get("upscaling", []):
            out.append("  " + u)
    if s.get("legs"):
        out.append("fly speed %s tiles/s" % s.get("fly_speed"))
        out.append(format_legs(s["legs"]))
    if s.get("te_timer_lines") is not None:
        out.append("Terrain Elevation [te-timers] lines: %d" % s["te_timer_lines"])
    out.append("worst frames:")
    for w in s["worst"]:
        out.append("  %7.2f ms (main %.2f, render wait %.2f%s): %s" % (
            w["frame"], w.get("main", 0.0), w.get("render_wait", 0.0),
            ", rt lag %.2f" % w["rt_lag"] if "rt_lag" in w else "", json.dumps(w["parts"])))
    return "\n".join(out)


# --- the live run -----------------------------------------------------------------------------------------

def log_tail(paths: list, lines: int = 20) -> list[str]:
    """The last `lines` lines of the first of `paths` that has any (the client's stdout, then the engine's own log)."""
    for path in paths:
        try:
            text = pathlib.Path(path).read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        rows = [r.rstrip() for r in text.splitlines() if r.strip()]
        if rows:
            return rows[-lines:]
    return []


def record_client_end(info: dict, client, out: pathlib.Path) -> None:
    """The client ended on its own (not stopped by us): its exit code and last 20 log lines go into the run's info,
    so a quit with no probe output still says what the client printed (its `[quit] ...` line, a crash's last words)."""
    code = client.poll() if client is not None else None
    if code is None:
        return
    info["client_exit_code"] = code
    info["client_last_lines"] = log_tail([out / "client.out", out / "godot.log"])


def write_early_summary(info: dict, out: pathlib.Path, why: str) -> None:
    """summary.json for a run that ended before the walk was done: no frames, but the run's info and why."""
    (out / "summary.json").write_text(json.dumps({"incomplete": why, "run": info}, indent=1), encoding="utf-8")
    print("summary: %s" % (out / "summary.json"), flush=True)


def run_mock(a, wt: pathlib.Path, out: pathlib.Path, cmd: list, info: dict) -> None:
    """--mock: tools/mock_server.py --busy on the UDP port, then the client until it quits (or --timeout). Only the
    two processes started here are stopped (their PIDs in pids.txt)."""
    import belt_view_check as bvc
    import test_profile
    mock = subprocess.Popen([sys.executable, str(wt / "tools" / "mock_server.py"), "--busy", "--port", str(a.port_list[0])],
                            stdout=open(out / "mock.out", "w"), stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, cwd=str(wt))
    (out / "pids.txt").write_text("%d mock\n" % mock.pid)
    client = None
    try:
        time.sleep(3)
        t_client = time.time()
        client = subprocess.Popen(cmd, cwd=str(wt), stdout=open(out / "client.out", "w", encoding="utf-8", errors="replace"),
                                  stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
        with open(out / "pids.txt", "a") as f:
            f.write("%d client\n" % client.pid)
        while client.poll() is None:
            time.sleep(1)
            if time.time() - t_client > a.timeout:
                print("the client didn't finish in %.0f s: stopped" % a.timeout, flush=True)
                break
        info["client_quit"] = client.poll() is not None
        record_client_end(info, client, out)
        info["seconds"] = round(time.time() - t_client)
        if not a.exe:
            # (owner: every measured run has the Zenith pack; the client's own [profile] line says what it had)
            test_profile.require_zenith_in_log(out / "godot.log", getattr(a, "allow_no_zenith_pack", False))
    finally:
        if client is not None and client.poll() is None:
            bvc.kill_tree(client.pid)
        if mock.poll() is None:
            mock.terminate()
            try:
                mock.wait(10)
            except subprocess.TimeoutExpired:
                mock.kill()


def format_cmd_line(cmd: list) -> str:
    """Format a subprocess command vector with Windows-safe quoting for cmd.txt logs."""
    return subprocess.list2cmdline([str(x) for x in cmd])


def run(a) -> int:
    import belt_view_check as bvc
    import test_profile
    wt = pathlib.Path(a.worktree).resolve()
    out = pathlib.Path(a.out) if a.out else test_profile.main_checkout(ROOT) / "art-src" / "bench" / "walk" / time.strftime("%Y%m%d-%H%M%S")
    out = out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    server_root = pathlib.Path(a.server_root or (pathlib.Path(a.exe).resolve().parent if a.exe else wt)).resolve()
    if a.exe:
        exe = str(pathlib.Path(a.exe).resolve())
        profile = {"line": "exported build as packaged: %s" % pathlib.Path(exe).parent.name, "args": [], "profile": "exe"}
    else:
        exe = bvc.godot_exe(a.godot)
        profile = test_profile.for_tool(test_profile.chosen(a), wt)
    cfg = out / "settings.cfg"
    write_settings(cfg, a)
    cmd = client_command(a, exe, out, cfg, list(profile["args"]))
    (out / "cmd.txt").write_text(format_cmd_line(cmd), encoding="utf-8")
    print(profile["line"], flush=True)
    if a.mock and not a.dry_run:
        tel = None
        try:
            import test_telemetry  # noqa: E402
            tel = test_telemetry.start_telemetry(
                f"walk_bench.py --route {a.route} --mock",
                f"walk_bench:{a.route}:mock",
                checks=["mock_run", "summarize"],
                repo=wt,
                profile=str(profile.get("profile") or "exe"),
                execution="headless" if a.headless else "mock",
            )
        except Exception:
            tel = None
        rc = 1
        try:
            info = {"profile": test_profile.record(profile) if not a.exe else profile["line"], "view": "headless" if a.headless else a.view,
                    "render_thread": a.render_thread, "camera": camera_value(a) or "free", "route": a.route, "server": "mock --busy",
                    "exe": "exported" if a.exe else "source", "diagnostic": bool(getattr(a, "diagnostic", False))}
            run_mock(a, wt, out, cmd, info)
            if tel is not None:
                try:
                    tel.mark_done("mock_run", current="summarize")
                except Exception:
                    pass
            rc = finish(a, out, info)
            if tel is not None:
                try:
                    tel.mark_done("summarize")
                except Exception:
                    pass
            return rc
        finally:
            if tel is not None:
                try:
                    tel.finish(ok=(rc == 0), status="PASS" if rc == 0 else "INVALID")
                except Exception:
                    pass
    if a.dry_run:
        print("server root: %s" % server_root)
        print("settings.cfg:\n" + cfg.read_text())
        print("client: " + " ".join(cmd))
        return 0
    saves = server_root / "server" / "saves"
    save_src = pathlib.Path(a.save) if a.save else next(
        (saves / n for n in ("Zenith Test Nauvis.zip", "zt.zip") if (saves / n).exists()), saves / "zt.zip")
    if not save_src.exists():
        raise SystemExit("no save at %s: pass --save <the bus save>" % save_src)
    save = server_root / "server" / "saves" / "walkbench.zip"
    save.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(save_src, save)
    bvc.sync_mod(server_root)
    probe = out / "probe.json"
    probe.unlink(missing_ok=True)
    lock = bvc.Lock(a.lock, "walk_bench %s" % wt)
    client = server = None
    info = {"profile": test_profile.record(profile) if not a.exe else profile["line"], "view": a.view,
            "render_thread": a.render_thread, "camera": camera_value(a) or "free", "route": a.route, "at": list(a.at_xy),
            "exe": "exported" if a.exe else "source", "save": save_src.name, "diagnostic": bool(getattr(a, "diagnostic", False))}
    tel = None
    try:
        import test_telemetry  # noqa: E402
        tel = test_telemetry.start_telemetry(
            f"walk_bench.py --route {a.route}",
            f"walk_bench:{a.route}",
            checks=["server_start", "join", a.route, "summarize"],
            repo=wt,
            profile=str(profile.get("profile") or "exe"),
            execution="headless" if getattr(a, "headless", False) else "window",
        )
    except Exception:
        tel = None
    rc = 1
    t0 = time.time()
    lock.acquire()
    try:
        try:
            server = bvc.start_server(server_root, save, a.port_list, out)
            bvc.teleport(server_root, a.port_list[2], a.at_xy, a.surface)
            if tel is not None:
                try:
                    tel.mark_done("server_start", current="join")
                except Exception:
                    pass
            print("server up in %.0f s; client starting (%s view, render thread %s)" % (time.time() - t0, a.view, a.render_thread), flush=True)
            t_client = time.time()
            client = subprocess.Popen(cmd, cwd=str(wt), stdout=open(out / "client.out", "w", encoding="utf-8", errors="replace"),
                                      stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
            # Joined: the bridge's /f3d-status names the client's port (belt_view_check's wait without a capture);
            # then the character goes to the walk's start again (the bridge takes it over on joining).
            port_text = "client on port %d" % (a.port_list[0] + 3)
            while port_text not in bvc.rc_quiet(server_root, a.port_list[2], "/f3d-status"):
                if client.poll() is not None:
                    record_client_end(info, client, out)
                    write_early_summary(info, out, "the client stopped before joining")
                    raise SystemExit("FAIL: the client stopped before joining (exit code %s): see %s" % (info.get("client_exit_code"), out / "client.out"))
                if time.time() - t_client > a.join_timeout:
                    raise SystemExit("FAIL: the client didn't join in %.0f s (--join-timeout)" % a.join_timeout)
                time.sleep(1)
            bvc.teleport(server_root, a.port_list[2], a.at_xy, a.surface)
            at = bvc.puppet_at(server_root, a.port_list[2])
            info["joined_s"] = round(time.time() - t_client, 1)
            info["at_joined"] = list(at) if at else None
            info["surface"] = bvc.puppet_surface(server_root, a.port_list[2])
            print("joined after %.0f s; character at %s on %s" % (info["joined_s"], at, info["surface"]), flush=True)
            if tel is not None:
                try:
                    tel.mark_done("join", current=a.route)
                except Exception:
                    pass
            while client.poll() is None:
                time.sleep(1)
                if time.time() - t_client > a.timeout:
                    print("the client didn't finish in %.0f s: stopped" % a.timeout, flush=True)
                    break
            info["client_quit"] = client.poll() is not None
            record_client_end(info, client, out)
            info["seconds"] = round(time.time() - t_client)
            if tel is not None:
                try:
                    tel.mark_done(a.route, current="summarize")
                except Exception:
                    pass
        finally:
            if client is not None and client.poll() is None:
                bvc.kill_tree(client.pid)
            bvc.stop_server(server_root)
            if server is not None:
                bvc.kill_tree(server.pid)
            for _ in range(30):
                try:
                    save.unlink(missing_ok=True)
                    break
                except PermissionError:
                    time.sleep(1)
            lock.release()
        rc = finish(a, out, info)
        if tel is not None:
            try:
                tel.mark_done("summarize")
            except Exception:
                pass
        return rc
    finally:
        if tel is not None:
            try:
                tel.finish(ok=(rc == 0), status="PASS" if rc == 0 else "INVALID")
            except Exception:
                pass


def finish(a, out: pathlib.Path, info: dict) -> int:
    probe = out / "probe.json"
    is_diag = bool(getattr(a, "diagnostic", False) or getattr(a, "mock", False) or getattr(a, "headless", False))
    if not probe.exists():
        if "client_last_lines" not in info:
            info["client_last_lines"] = log_tail([out / "client.out", out / "godot.log"])
        write_early_summary(info, out, "the walk wasn't finished: the stutter probe wrote nothing")
        print("INVALID: the stutter probe wrote nothing (client exit code %s): see %s" % (info.get("client_exit_code"), out / "client.out"))
        return 1
    try:
        data = json.loads(probe.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        if "client_last_lines" not in info:
            info["client_last_lines"] = log_tail([out / "client.out", out / "godot.log"])
        val = {"valid": False, "status": "INVALID", "reasons": ["MALFORMED_PROBE"], "diagnostic": bool(getattr(a, "diagnostic", False)),
               "valid_frames": 0, "invalid_frames": 0, "details": {"error": str(exc)}}
        (out / "summary.json").write_text(json.dumps({"status": "INVALID", "valid": False, "validation": val, "incomplete": "malformed probe.json", "run": info}, indent=1), encoding="utf-8")
        print("INVALID: malformed probe.json (%s): %s" % (exc, probe))
        print("summary: %s" % (out / "summary.json"))
        return 1

    val = validate_probe(data, route=getattr(a, "route", ""), info=info, diagnostic=bool(getattr(a, "diagnostic", False)))
    valid = bool(val["valid"])
    qualifies_production = bool(valid and not is_diag)
    if isinstance(data, dict) and isinstance(data.get("frames"), list):
        s = summarize(data)
    else:
        s = {"frames": 0, "seconds": 0.0, "frame": stats([]), "main": stats([]), "render_wait": stats([]),
             "rt_lag": None, "rt_behind_frames": 0, "over": {"16.7": 0, "33": 0, "50": 0},
             "stalls": {"100_300": 0, "over_300": 0, "share": 0.0, "gap_p50_s": None}, "worst": []}
    info["engine"] = engine_conditions(data if isinstance(data, dict) else {}, [out / "client.out", out / "godot.log"])
    if a.route == "fly":
        s["te_timer_lines"] = te_timer_lines([out / "client.out", out / "godot.log"])
    s["status"] = val["status"]
    s["valid"] = valid
    s["diagnostic"] = bool(getattr(a, "diagnostic", False))
    s["qualifies_production"] = qualifies_production
    s["validation"] = val
    if not valid:
        s["invalid_reasons"] = val["reasons"]
    s["run"] = info
    (out / "summary.json").write_text(json.dumps(s, indent=1), encoding="utf-8")
    try:  # headline numbers for the Agent Board's plan conditions (art-src/check-logs/metrics.jsonl)
        import test_telemetry  # noqa: E402
        fr, ov = s.get("frame") or {}, s.get("over") or {}
        if fr.get("n", 0) > 0:
            exec_mode = "headless" if getattr(a, "headless", False) else ("mock" if getattr(a, "mock", False) else "window")
            server_mode = "mock" if getattr(a, "mock", False) else "factorio"
            eng_rec = info.get("engine") or {}
            prov = test_telemetry.git_provenance(pathlib.Path(getattr(a, "worktree", ROOT)))
            env_meta = {
                "server": server_mode,
                "execution": exec_mode,
                "view": "headless" if getattr(a, "headless", False) else a.view,
                "profile": (info.get("profile") or {}).get("profile") if isinstance(info.get("profile"), dict) else str(info.get("profile") or ""),
                "route": a.route,
                "driver": str(eng_rec.get("driver") or getattr(a, "driver", "") or ""),
                "exe": info.get("exe", "source"),
                "render_thread": a.render_thread,
            }
            metric_prefix = (
                "walk_bench.%s" % a.route
                if qualifies_production
                else "walk_bench.diag.%s.%s.%s" % (a.route, server_mode, exec_mode)
            )
            test_telemetry.record_metrics(
                metric_prefix,
                {"frame_p99_ms": fr.get("p99"), "frame_max_ms": fr.get("max"),
                 "frames_over_16_7": ov.get("16.7"), "frames_over_33": ov.get("33")},
                valid=qualifies_production if metric_prefix == f"walk_bench.{a.route}" else valid,
                qualifies_production=qualifies_production,
                status=val["status"],
                env=env_meta,
                commit=str(prov.get("commit") or ""),
                dirty=prov.get("dirty"),
                branch=str(prov.get("branch") or ""),
                how="walk_bench, %s, %s, %s" % (server_mode, exec_mode, out.name),
            )
    except Exception:
        pass
    print(format_summary(s))
    if not valid:
        print("INVALID: walk benchmark rejected (%s)" % ", ".join(val["reasons"]))
    elif not qualifies_production:
        print("DIAGNOSTIC: valid non-production run (diagnostic/mock/headless)")
    print("summary: %s" % (out / "summary.json"))
    return 0 if valid else 1


def main(argv: list[str] | None = None) -> int:
    a = parse_args(argv)
    if a.summarize:
        path = pathlib.Path(a.summarize)
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
            print(f"INVALID: malformed probe JSON ({exc}): {path}")
            return 1
        val = validate_probe(data, route="", diagnostic=bool(getattr(a, "diagnostic", False)))
        s = summarize(data) if isinstance(data, dict) else {"frames": 0, "seconds": 0.0, "frame": stats([]), "main": stats([]), "render_wait": stats([]), "rt_lag": None, "rt_behind_frames": 0, "over": {"16.7": 0, "33": 0, "50": 0}, "stalls": {"100_300": 0, "over_300": 0, "share": 0.0, "gap_p50_s": None}, "worst": []}
        s["engine"] = engine_conditions(data if isinstance(data, dict) else {}, [path.parent / "client.out", path.parent / "godot.log"])
        s["status"] = val["status"]
        s["valid"] = val["valid"]
        s["validation"] = val
        print(format_summary(s))
        if not val["valid"]:
            print("INVALID: probe rejected (%s)" % ", ".join(val["reasons"]))
            return 1
        return 0
    return run(a)


if __name__ == "__main__":
    sys.exit(main())
