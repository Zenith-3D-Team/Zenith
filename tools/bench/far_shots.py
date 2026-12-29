#!/usr/bin/env python3
"""far_shots.py: fixed-camera far-view screenshots at 160, 320 and 480 tiles, with A/B side-by-side comparison.

Extends tools/belt_view_check.py's camera pinning (`--camera=`, `--sky=@0`, isolated `settings.cfg`,
Zenith model pack via `tools/test_profile.py`, scratch Factorio server, `--lock`) to capture three
fixed perspective views framing 160, 320 and 480 tiles (5, 10 and 15 chunks) cleanly, and stitch
labelled side-by-side PNG composites plus pixel-match metrics for two builds, switches, or repeat runs.

Single build capture:
    python tools/bench/far_shots.py --out art-src/bench/far-shots/baseline
    python tools/bench/far_shots.py --view-radius 12 --out art-src/bench/far-shots/vr12 --dry-run

Repeatability check (same build shot twice, fails unless pictures match):
    python tools/bench/far_shots.py --compare --expect-match --label-a run1 --label-b run2 --out art-src/bench/far-shots/repeat

Compare two switches on the same build:
    python tools/bench/far_shots.py --compare \\
        --label-a far-ring-off --client-arg-a=--far-ring=off \\
        --label-b far-ring-on  --client-arg-b=--far-ring=on \\
        --out art-src/bench/far-shots/ab-far-ring

Compare two worktrees / builds:
    python tools/bench/far_shots.py --compare \\
        --worktree-a <wtA> --label-a main \\
        --worktree-b <wtB> --label-b feature \\
        --out art-src/bench/far-shots/ab-builds

Offline side-by-side stitch + metrics from two existing capture folders:
    python tools/bench/far_shots.py --side-by-side <dirA> <dirB> --out <outDir> [--label-a A --label-b B]
"""
from __future__ import annotations

import argparse
import dataclasses
import json
import math
import pathlib
import re
import shutil
import subprocess
import sys
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tools" / "bench"))

DEFAULT_DISTANCES = (160, 320, 480)
DEFAULT_YAW = 0.0
DEFAULT_PITCH = 25.0
DEFAULT_AT = "-62,-26"
DEFAULT_RESOLUTION = "1920x1080"
DEFAULT_PORTS = "36510,36511,36512"  # COORDINATION.md bench range 36500-36520 (bridge_load uses 36500-36502)
DEFAULT_SETTLE = 65.0
DEFAULT_SHOT_INTERVAL = 5.0
DEFAULT_FREEZE_REST = 1.0
DEFAULT_MAX_MEAN_DIFF = 1.5
DEFAULT_MAX_PCT_GT_2 = 1.0
DEFAULT_MIN_UPS = 59.5
CAMERA_FOV_DEG = 35.0  # client/scripts/player/camera_rig.gd
MIN_PITCH_DEG = 2.0
MAX_PITCH_DEG = 85.0
META_LINES = ("full_screen_resolution=true", "ssao_off=true")
# Constant cloudless Open Skies timeline for Zenith-Immersive-Weather (weather_director.gd load_timeline / weather_presets.gd).
CLEAR_WEATHER_TIMELINE = {
    "before": "open_skies",
    "timeline": [{"at": 0, "weather": "open_skies", "over": 0}],
}


@dataclasses.dataclass(frozen=True)
class Spot:
    """One fixed camera spot."""
    label: str
    yaw: float
    pitch: float
    distance: float
    ortho: bool = False

    def camera_arg(self) -> str:
        base = f"{self.yaw:g},{self.pitch:g},{self.distance:g}"
        return f"{base},ortho" if self.ortho else base

    def geometry(self, aspect: float = 16.0 / 9.0) -> dict:
        """Perspective framing footprint on flat ground (tiles) for documentation and capture.json."""
        p_rad = math.radians(self.pitch)
        eye_h = self.distance * math.sin(p_rad)
        horiz = self.distance * math.cos(p_rad)
        half_fov = CAMERA_FOV_DEG * 0.5
        bottom_deg = min(89.5, self.pitch + half_fov)
        top_deg = self.pitch - half_fov
        near_ground = eye_h / math.tan(math.radians(bottom_deg))
        far_ground = (eye_h / math.tan(math.radians(top_deg))) if top_deg > 0.25 else None
        center_width = 2.0 * self.distance * math.tan(math.radians(half_fov)) * aspect
        return {
            "distance_tiles": round(self.distance, 2),
            "yaw_deg": round(self.yaw, 2),
            "pitch_deg": round(self.pitch, 2),
            "ortho": self.ortho,
            "eye_height_tiles": round(eye_h, 2),
            "horizontal_offset_tiles": round(horiz, 2),
            "ground_near_tiles": round(near_ground, 2),
            "ground_far_tiles": round(far_ground, 2) if far_ground is not None else None,
            "center_width_tiles": round(center_width, 2),
        }


def slugify(text: str) -> str:
    s = re.sub(r"[^A-Za-z0-9._-]+", "_", str(text)).strip("._-")
    return s or "spot"


def _finite_float(raw: str, name: str) -> float:
    val = float(raw)
    if not math.isfinite(val):
        raise ValueError(f"{name} must be finite, got {raw!r}")
    return val


def parse_spot_spec(spec: str) -> Spot:
    """Parse `<label>=<yaw>,<pitch>,<distance>[,ortho]` or `<yaw>,<pitch>,<distance>[,ortho]`."""
    if "=" in spec:
        raw_label, cam = spec.split("=", 1)
        label = slugify(raw_label)
    else:
        cam = spec
        label = ""
    parts = [p.strip() for p in cam.split(",") if p.strip()]
    if len(parts) < 3 or len(parts) > 4:
        raise ValueError(f"bad spot camera spec {spec!r}: expected [label=]<yaw>,<pitch>,<distance>[,ortho]")
    yaw = _finite_float(parts[0], "spot yaw")
    pitch = _finite_float(parts[1], "spot pitch")
    dist = _finite_float(parts[2], "spot distance")
    ortho = len(parts) == 4 and parts[3].lower() == "ortho"
    if len(parts) == 4 and not ortho:
        raise ValueError(f"bad spot projection {parts[3]!r} in {spec!r}: only 'ortho' is valid")
    if pitch < MIN_PITCH_DEG or pitch > MAX_PITCH_DEG:
        raise ValueError(f"spot pitch must be in [{MIN_PITCH_DEG:g}, {MAX_PITCH_DEG:g}] in {spec!r}")
    if dist <= 0:
        raise ValueError(f"spot distance must be positive in {spec!r}")
    if not label:
        label = slugify(f"{dist:g}")
    return Spot(label=label, yaw=yaw, pitch=pitch, distance=dist, ortho=ortho)


def build_spots(a: argparse.Namespace) -> list[Spot]:
    if not math.isfinite(a.yaw) or not math.isfinite(a.pitch):
        raise ValueError("--yaw and --pitch must be finite numbers")
    if a.pitch < MIN_PITCH_DEG or a.pitch > MAX_PITCH_DEG:
        raise ValueError(f"--pitch must be in [{MIN_PITCH_DEG:g}, {MAX_PITCH_DEG:g}] (got {a.pitch!r})")
    if a.spot:
        spots = [parse_spot_spec(s) for s in a.spot]
    else:
        raw_parts = [x.strip() for x in a.distances.split(",") if x.strip()]
        if not raw_parts:
            raise ValueError("--distances must name at least one distance")
        dists = [_finite_float(x, "--distances") for x in raw_parts]
        for d in dists:
            if d <= 0:
                raise ValueError(f"--distances values must be positive, got {d!r}")
        spots = [
            Spot(label=slugify(f"{d:g}"), yaw=a.yaw, pitch=a.pitch, distance=d, ortho=a.ortho)
            for d in dists
        ]
    seen: set[str] = set()
    for sp in spots:
        if sp.label in seen:
            raise ValueError(f"duplicate spot label {sp.label!r}")
        seen.add(sp.label)
    return spots


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    import test_profile

    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--side-by-side", nargs=2, metavar=("DIR_A", "DIR_B"), default=None,
                    help="stitch and score two existing capture folders offline (no Factorio/Godot)")
    ap.add_argument("--compare", action="store_true",
                    help="capture build/switch A and B sequentially, then stitch side-by-side composites and metrics.json")
    ap.add_argument("--worktree", default=str(ROOT), help="checkout whose client runs (default: this worktree)")
    ap.add_argument("--worktree-a", default="", help="(--compare) checkout for build A (default: --worktree)")
    ap.add_argument("--worktree-b", default="", help="(--compare) checkout for build B (default: --worktree)")
    ap.add_argument("--exe", default="", help="exported Zenith.exe instead of a source checkout")
    ap.add_argument("--exe-a", default="", help="(--compare) exported Zenith.exe for build A")
    ap.add_argument("--exe-b", default="", help="(--compare) exported Zenith.exe for build B")
    ap.add_argument("--godot", default="", help="Godot 4.8 console executable for source checkouts")
    ap.add_argument("--factorio", default="", help="explicit factorio.exe path for ScratchServer (auto-detected if omitted)")
    ap.add_argument("--server-root", default="", help="folder whose mod/ and server/ provide the bridge mod and save lookup (default: exe folder or worktree)")
    ap.add_argument("--save", default="", help="save to copy (default: <server-root>/server/saves/Zenith Test Nauvis.zip or zt.zip)")
    ap.add_argument("--at", default=DEFAULT_AT, help="x,y to place the character ('' leaves it where the save stands)")
    ap.add_argument("--surface", default="", help="optional surface name when teleporting --at (e.g. nauvis)")
    ap.add_argument("--distances", default=",".join(str(d) for d in DEFAULT_DISTANCES),
                    help="comma-separated camera distances in tiles (default: 160,320,480)")
    ap.add_argument("--yaw", type=float, default=DEFAULT_YAW, help="camera yaw in degrees (default: 0, looking north)")
    ap.add_argument("--pitch", type=float, default=DEFAULT_PITCH, help="camera pitch below horizon in degrees (default: 25)")
    ap.add_argument("--ortho", action="store_true", help="use orthographic projection instead of perspective")
    ap.add_argument("--spot", action="append", default=[],
                    help="explicit camera spot [label=]<yaw>,<pitch>,<distance>[,ortho] (repeatable; overrides --distances)")
    ap.add_argument("--daytime", default="0", help="fixed time of day for --sky=@<t> (default: 0 noon; 'game' follows game clock)")
    ap.add_argument("--no-clean-shot", action="store_true",
                    help="do not pass --clean-shot (by default HUD, character, cursor, clouds and god rays are hidden)")
    ap.add_argument("--no-clear-weather", action="store_true",
                    help="do not write weather_clear.json or pass --weather-timeline=<file> (by default Open Skies is pinned with --clean-shot)")
    ap.add_argument("--settle", type=float, default=DEFAULT_SETTLE,
                    help="seconds after joining for chunks, far merges, DH and terrain to settle before capture (default: 65)")
    ap.add_argument("--shot-interval", type=float, default=DEFAULT_SHOT_INTERVAL,
                    help="seconds between scheduled --screenshot= slots after --settle")
    ap.add_argument("--join-timeout", type=float, default=240.0, help="seconds client may take to join (shader warm-up)")
    ap.add_argument("--shot-timeout", type=float, default=90.0, help="seconds after settle to wait for a screenshot")
    ap.add_argument("--freeze-mode", choices=("speed", "pause", "off"), default="speed",
                    help="how to hold simulation at capture: speed (game.speed=0.01, default), pause (game.tick_paused=true), or off")
    ap.add_argument("--freeze-game", dest="freeze_flag", action="store_true", default=None,
                    help="alias for --freeze-mode speed (default)")
    ap.add_argument("--no-freeze-game", dest="freeze_flag", action="store_false",
                    help="alias for --freeze-mode off")
    ap.add_argument("--freeze-rest", type=float, default=DEFAULT_FREEZE_REST,
                    help="seconds after freezing simulation before accepting the capture frame")
    ap.add_argument("--resolution", default=DEFAULT_RESOLUTION, help="windowed resolution in settings.cfg (default: 1920x1080)")
    ap.add_argument("--hold60", choices=("on", "off"), default="on", help="Hold 60 UPS setting in settings.cfg")
    ap.add_argument("--view-radius", type=int, default=0, help="optional graphics.view_radius override in chunks (0 = default)")
    ap.add_argument("--distant-horizon", type=int, default=-1, help="optional graphics.distant_horizon override in chunks (-1 = default)")
    ap.add_argument("--render-thread", choices=("separate", "safe"), default="separate")
    ap.add_argument("--driver", choices=("", "d3d12", "vulkan"), default="", help="pin --rendering-driver before --")
    ap.add_argument("--no-probe", action="store_true", help="skip --stutter-probe @stand12 FPS sampling during settle")
    ap.add_argument("--ports", default=DEFAULT_PORTS, help="scratch server UDP,game,RCON ports (default: 36510,36511,36512)")
    ap.add_argument("--client-port", type=int, default=0, help="client UDP port (default: UDP + 3)")
    ap.add_argument("--lock", default="", help="lock file held while live server/client run (e.g. art-src/alt/runs/window.lock)")
    ap.add_argument("--out", default="", help="output folder (default: art-src/bench/far-shots/<timestamp>)")
    ap.add_argument("--run-kind", choices=("cold", "warm"), default="warm", help="cold or warm label recorded in capture.json")
    ap.add_argument("--min-ups", type=float, default=DEFAULT_MIN_UPS, help="minimum valid settled UPS (default: 59.5)")
    ap.add_argument("--diagnostic", action="store_true", help="relax UPS validity exit status for diagnostic runs")
    ap.add_argument("--dry-run", action="store_true", help="print settings and client commands for each spot, run nothing")
    ap.add_argument("--client-arg", action="append", default=[], help="extra client arg after -- (applied to both sides in --compare)")
    ap.add_argument("--client-arg-a", action="append", default=[], help="(--compare) extra client arg for build/switch A")
    ap.add_argument("--client-arg-b", action="append", default=[], help="(--compare) extra client arg for build/switch B")
    ap.add_argument("--engine-arg", action="append", default=[], help="extra Godot engine arg before --")
    ap.add_argument("--client-setting", action="append", default=[], help="extra [graphics] key=value line in settings.cfg")
    ap.add_argument("--client-setting-a", action="append", default=[], help="(--compare) extra [graphics] key=value for side A")
    ap.add_argument("--client-setting-b", action="append", default=[], help="(--compare) extra [graphics] key=value for side B")
    ap.add_argument("--label-a", default="A", help="label for left image in side-by-side composites")
    ap.add_argument("--label-b", default="B", help="label for right image in side-by-side composites")
    ap.add_argument("--max-mean-diff", type=float, default=DEFAULT_MAX_MEAN_DIFF,
                    help="maximum mean_abs_diff (0..255) for match=true (default: 1.5)")
    ap.add_argument("--max-pct-gt2", type=float, default=DEFAULT_MAX_PCT_GT_2,
                    help="maximum %% of pixels with max RGB channel diff > 2 for match=true (default: 1.0)")
    ap.add_argument("--expect-match", action="store_true",
                    help="exit 1 if any compared spot does not match within thresholds (repeatability gate)")
    ap.add_argument("--diff-map", action="store_true", help="also save amplified diff_<spot>.png visual maps")
    test_profile.add_arguments(ap)

    a = ap.parse_args(argv)
    if a.side_by_side and a.compare:
        ap.error("--side-by-side and --compare cannot be combined")
    if a.freeze_flag is True:
        a.freeze_mode = "speed"
    elif a.freeze_flag is False:
        a.freeze_mode = "off"
    try:
        a.port_list = [int(p.strip()) for p in a.ports.split(",") if p.strip()]
    except ValueError:
        ap.error(f"--ports must be three integers: UDP,game,RCON (got {a.ports!r})")
    if len(a.port_list) != 3 or any(p < 1 or p > 65535 for p in a.port_list) or len(set(a.port_list)) != 3:
        ap.error("--ports takes three distinct valid ports (1..65535): UDP,game,RCON")
    if a.client_port < 0 or a.client_port > 65535:
        ap.error("--client-port must be 0 or 1..65535")
    a.client_udp_port = a.client_port or (a.port_list[0] + 3)
    if a.client_udp_port > 65535:
        ap.error(f"computed client UDP port {a.client_udp_port} exceeds 65535")
    if a.client_udp_port in a.port_list:
        ap.error(f"client UDP port {a.client_udp_port} collides with server ports {a.port_list}")
    if a.at.strip():
        try:
            xy = [_finite_float(v.strip(), "--at") for v in a.at.split(",")]
        except ValueError as exc:
            ap.error(f"--at takes two finite numbers x,y: {exc}")
        if len(xy) != 2:
            ap.error("--at takes x,y (two numbers)")
        a.at_xy = (xy[0], xy[1])
    else:
        a.at_xy = None
    if a.daytime != "game":
        try:
            _finite_float(a.daytime, "--daytime")
        except ValueError as exc:
            ap.error(f"--daytime must be 'game' or a finite number: {exc}")
    for flag, val, strictly_pos in (
        ("--settle", a.settle, False),
        ("--shot-interval", a.shot_interval, True),
        ("--join-timeout", a.join_timeout, True),
        ("--shot-timeout", a.shot_timeout, True),
        ("--freeze-rest", a.freeze_rest, False),
        ("--min-ups", a.min_ups, False),
        ("--max-mean-diff", a.max_mean_diff, False),
        ("--max-pct-gt2", a.max_pct_gt2, False),
    ):
        if not math.isfinite(val) or (val <= 0.0 if strictly_pos else val < 0.0):
            ap.error(f"{flag} must be finite and {'> 0' if strictly_pos else '>= 0'} (got {val!r})")
    if a.exe and (a.profile or a.bare):
        ap.error("--exe runs an exported build as packaged: no --profile/--bare")
    if (a.exe_a or a.exe_b) and (a.profile or a.bare):
        ap.error("--exe-a/--exe-b run exported builds as packaged: no --profile/--bare")
    res_m = re.match(r"^(\d+)x(\d+)$", a.resolution)
    if not res_m or int(res_m.group(1)) <= 0 or int(res_m.group(2)) <= 0:
        ap.error("--resolution must be <width>x<height> with positive dimensions, e.g. 1920x1080")
    try:
        a.spots = build_spots(a)
    except ValueError as exc:
        ap.error(str(exc))
    return a


def settings_lines(a: argparse.Namespace, extra_settings: list[str] = ()) -> list[str]:
    raw = ['window_mode="windowed"', f'resolution="{a.resolution}"']
    if a.view_radius > 0:
        raw.append(f"view_radius={int(a.view_radius)}")
    if a.distant_horizon >= 0:
        raw.append(f"distant_horizon={int(a.distant_horizon)}")
    raw.extend(a.client_setting)
    raw.extend(extra_settings)
    # Deduplicate by key (later overrides win) while preserving order of keys.
    dedup: dict[str, str] = {}
    passthrough: list[str] = []
    for item in raw:
        if "=" in item:
            k = item.split("=", 1)[0].strip()
            dedup[k] = item
        else:
            passthrough.append(item)
    return list(dedup.values()) + passthrough


def write_settings(path: pathlib.Path, a: argparse.Namespace, extra_settings: list[str] = ()) -> None:
    """Write isolated settings.cfg validated by cfg_check.py."""
    import belt_view_check as bvc
    import cfg_check

    bvc.settings_file(path, "automatic", a.hold60, settings_lines(a, extra_settings))
    text = path.read_text(encoding="utf-8")
    if "[meta]" not in text:
        text += "\n[meta]\n\n"
    path.write_text(text.rstrip("\n") + "\n" + "".join(line + "\n" for line in META_LINES), encoding="utf-8")
    cfg_check.require_valid(path)


def _has_weather_timeline_arg(args: list[str] | tuple[str, ...]) -> bool:
    return any(str(x).startswith("--weather-timeline=") for x in args)


def use_clear_weather(a: argparse.Namespace, extra_client_args: list[str] | tuple[str, ...] = ()) -> bool:
    """True when far_shots should pin immersive-weather to cloudless Open Skies via --weather-timeline."""
    return (
        not a.no_clean_shot
        and not a.no_clear_weather
        and not _has_weather_timeline_arg(a.client_arg)
        and not _has_weather_timeline_arg(extra_client_args)
    )


def write_clear_weather_timeline(path: pathlib.Path) -> pathlib.Path:
    """Write a constant cloudless Open Skies weather timeline for immersive-weather."""
    path = path.resolve()
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(CLEAR_WEATHER_TIMELINE, indent=2) + "\n", encoding="utf-8")
    return path


def schedule_shot_times(settle: float, join_timeout: float, shot_timeout: float, interval: float) -> list[int]:
    """Scheduled --screenshot= offsets (seconds from process start) covering cold joins and settle."""
    start_s = max(10, int(math.ceil(settle)))
    end_s = max(start_s + 20, int(math.ceil(join_timeout + settle + shot_timeout + 20)))
    step_s = max(2, int(round(interval)))
    if (end_s - start_s) // step_s > 60:
        step_s = max(step_s, int(math.ceil((end_s - start_s) / 60.0)))
    return list(range(start_s, end_s + 1, step_s))


def spot_client_command(
    a: argparse.Namespace,
    spot: Spot,
    exe: str,
    worktree: pathlib.Path,
    out: pathlib.Path,
    cfg: pathlib.Path,
    profile_args: list[str],
    *,
    is_exe: bool = False,
    extra_client_args: list[str] = (),
) -> tuple[list[str], list[tuple[int, pathlib.Path]], pathlib.Path | None]:
    """Build Godot/Zenith command for one spot; --audio-driver Dummy and absolute --log-file always precede --."""
    ports = a.port_list
    godot_log = (out / f"spot_{spot.label}_godot.log").resolve()
    cmd: list[str] = [exe]
    if not is_exe:
        cmd += ["--path", str(worktree / "client")]
    cmd += [
        "--audio-driver", "Dummy",
        "--resolution", a.resolution,
        "--log-file", str(godot_log),
        "--render-thread", a.render_thread,
    ]
    if a.driver:
        cmd += ["--rendering-driver", a.driver]
    cmd.extend(a.engine_arg)
    cmd.append("--")
    cmd += [
        f"--factorio-port={ports[0]}",
        f"--port={a.client_udp_port}",
        f"--settings-file={cfg.resolve().as_posix()}",
    ]
    cmd.extend(profile_args)
    cmd.append(f"--camera={spot.camera_arg()}")
    if a.daytime != "game":
        cmd.append(f"--sky=@{a.daytime}")
    if not a.no_clean_shot:
        cmd.append("--clean-shot")
    if use_clear_weather(a, extra_client_args):
        weather_path = (out / "weather_clear.json").resolve()
        cmd.append(f"--weather-timeline={weather_path.as_posix()}")

    probe_path: pathlib.Path | None = None
    if not a.no_probe and a.settle >= 14.0:
        probe_path = (out / f"spot_{spot.label}_probe.json").resolve()
        warmup_s = max(2, int(round(a.settle - 12.0)))
        cmd += [
            f"--stutter-probe={probe_path.as_posix()}@stand12",
            f"--probe-warmup={warmup_s}",
            "--probe-stay",
        ]

    tmp_dir = (out / f"_tmp_{spot.label}").resolve()
    shot_times = schedule_shot_times(a.settle, a.join_timeout, a.shot_timeout, a.shot_interval)
    scheduled: list[tuple[int, pathlib.Path]] = []
    for t in shot_times:
        shot_path = tmp_dir / f"shot_{spot.label}_{t:04d}.png"
        scheduled.append((t, shot_path))
        cmd.append(f"--screenshot={shot_path.as_posix()}@{t}")

    cmd.extend(a.client_arg)
    cmd.extend(extra_client_args)
    return cmd, scheduled, probe_path


def format_cmd_line(cmd: list[str]) -> str:
    return subprocess.list2cmdline([str(x) for x in cmd])


# --- image comparison & side-by-side composites -----------------------------------------------------------

def compare_images(
    path_a: pathlib.Path,
    path_b: pathlib.Path,
    *,
    max_mean_diff: float = DEFAULT_MAX_MEAN_DIFF,
    max_pct_gt_2: float = DEFAULT_MAX_PCT_GT_2,
) -> dict:
    """Compute per-spot pixel diff metrics between two PNGs."""
    import numpy as np
    from PIL import Image

    with Image.open(path_a) as im_a:
        rgb_a = im_a.convert("RGB")
        size_a = list(rgb_a.size)
        arr_a = np.asarray(rgb_a, dtype=np.int16)
    with Image.open(path_b) as im_b:
        rgb_b = im_b.convert("RGB")
        size_b = list(rgb_b.size)
        arr_b = np.asarray(rgb_b, dtype=np.int16)

    size_match = size_a == size_b
    if not size_match:
        return {
            "size_a": size_a,
            "size_b": size_b,
            "size_match": False,
            "mean_abs_diff": 255.0,
            "pct_pixels_gt_2": 100.0,
            "max_abs_diff": 255,
            "match": False,
        }

    diff = np.abs(arr_a - arr_b)
    mean_abs = round(float(diff.mean()), 4)
    max_abs = int(diff.max()) if diff.size else 0
    px_max = diff.max(axis=2)
    pct_gt2 = round(float((px_max > 2).mean() * 100.0), 4) if px_max.size else 0.0
    matched = bool(mean_abs <= max_mean_diff and pct_gt2 <= max_pct_gt_2)
    return {
        "size_a": size_a,
        "size_b": size_b,
        "size_match": True,
        "mean_abs_diff": mean_abs,
        "pct_pixels_gt_2": pct_gt2,
        "max_abs_diff": max_abs,
        "match": matched,
    }


def _load_font(size: int):
    from PIL import ImageFont

    try:
        return ImageFont.load_default(size=size)
    except TypeError:
        return ImageFont.load_default()


def make_side_by_side(
    path_a: pathlib.Path,
    path_b: pathlib.Path,
    out_path: pathlib.Path,
    *,
    spot_label: str,
    label_a: str,
    label_b: str,
    metrics: dict,
    camera_text: str = "",
) -> pathlib.Path:
    """Create a labelled side-by-side PNG comparing image A (left) and image B (right)."""
    from PIL import Image, ImageDraw

    with Image.open(path_a) as im_a:
        rgb_a = im_a.convert("RGB").copy()
    with Image.open(path_b) as im_b:
        rgb_b = im_b.convert("RGB").copy()

    w_a, h_a = rgb_a.size
    w_b, h_b = rgb_b.size
    divider_w = 4
    top_h = 34
    sub_h = 28
    header_h = top_h + sub_h
    canvas_w = w_a + divider_w + w_b
    canvas_h = header_h + max(h_a, h_b)

    canvas = Image.new("RGB", (canvas_w, canvas_h), (20, 22, 28))
    draw = ImageDraw.Draw(canvas)
    font_top = _load_font(16)
    font_sub = _load_font(14)

    # Top summary bar
    draw.rectangle([0, 0, canvas_w, top_h], fill=(24, 27, 34))
    cam_bit = f" | camera {camera_text}" if camera_text else ""
    if not metrics.get("size_match", True):
        status_tag = "SIZE MISMATCH"
        badge_col = (205, 55, 55)
    elif metrics.get("match"):
        status_tag = "MATCH"
        badge_col = (46, 154, 72)
    else:
        status_tag = "DIFF"
        badge_col = (204, 142, 34)

    summary_txt = (
        f"Spot {spot_label}{cam_bit}  |  mean_abs_diff={metrics['mean_abs_diff']:.3f}"
        f"  |  >2={metrics['pct_pixels_gt_2']:.2f}%  |  max={metrics['max_abs_diff']}"
    )
    badge_w = max(92, len(status_tag) * 10 + 18)
    draw.rectangle([8, 5, 8 + badge_w, top_h - 5], fill=badge_col)
    draw.text((16, 8), status_tag, fill=(255, 255, 255), font=font_top)
    draw.text((18 + badge_w, 8), summary_txt, fill=(235, 238, 244), font=font_top)

    # Left / right sub-headers
    draw.rectangle([0, top_h, w_a, header_h], fill=(35, 40, 50))
    draw.rectangle([w_a + divider_w, top_h, canvas_w, header_h], fill=(35, 40, 50))
    draw.text((10, top_h + 6), f"A: {label_a} ({w_a}x{h_a})", fill=(225, 236, 255), font=font_sub)
    draw.text((w_a + divider_w + 10, top_h + 6), f"B: {label_b} ({w_b}x{h_b})", fill=(255, 236, 215), font=font_sub)

    # Images and vertical divider
    canvas.paste(rgb_a, (0, header_h))
    canvas.paste(rgb_b, (w_a + divider_w, header_h))
    draw.rectangle([w_a, top_h, w_a + divider_w - 1, canvas_h], fill=(105, 112, 128))
    draw.line([(0, top_h), (canvas_w, top_h)], fill=(65, 72, 86), width=1)
    draw.line([(0, header_h - 1), (canvas_w, header_h - 1)], fill=(65, 72, 86), width=1)

    out_path.parent.mkdir(parents=True, exist_ok=True)
    canvas.save(out_path)
    return out_path


def make_diff_map(path_a: pathlib.Path, path_b: pathlib.Path, out_path: pathlib.Path, gain: int = 8) -> pathlib.Path | None:
    """Save an amplified absolute RGB diff image (returns None on size mismatch)."""
    import numpy as np
    from PIL import Image

    with Image.open(path_a) as im_a, Image.open(path_b) as im_b:
        rgb_a = im_a.convert("RGB")
        rgb_b = im_b.convert("RGB")
        if rgb_a.size != rgb_b.size:
            return None
        diff = np.abs(np.asarray(rgb_a, dtype=np.int16) - np.asarray(rgb_b, dtype=np.int16))
    amp = np.clip(diff * gain, 0, 255).astype(np.uint8)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    Image.fromarray(amp, mode="RGB").save(out_path)
    return out_path


def _list_spot_labels(directory: pathlib.Path) -> set[str]:
    pat = re.compile(r"^spot_(.+)\.png$")
    return {m.group(1) for p in directory.glob("spot_*.png") if (m := pat.match(p.name))}


def discover_common_spots(dir_a: pathlib.Path, dir_b: pathlib.Path, preferred_labels: list[str] = ()) -> list[str]:
    """Find spot labels present as `spot_<label>.png` in both directories, honoring preferred order."""
    common = _list_spot_labels(dir_a) & _list_spot_labels(dir_b)
    ordered: list[str] = []
    for lbl in preferred_labels:
        if lbl in common and lbl not in ordered:
            ordered.append(lbl)
    for lbl in sorted(common, key=lambda x: (0, float(x)) if re.match(r"^\d+(\.\d+)?$", x) else (1, x)):
        if lbl not in ordered:
            ordered.append(lbl)
    return ordered


def _spot_camera_from_capture(capture_dir: pathlib.Path, label: str) -> str:
    meta = capture_dir / "capture.json"
    if not meta.exists():
        return ""
    try:
        data = json.loads(meta.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return ""
    for sp in data.get("spots", []):
        if isinstance(sp, dict) and str(sp.get("label", "")) == label:
            return str(sp.get("camera", ""))
    return ""


def compare_directories(
    dir_a: pathlib.Path,
    dir_b: pathlib.Path,
    out_dir: pathlib.Path,
    *,
    label_a: str = "A",
    label_b: str = "B",
    preferred_labels: list[str] = (),
    max_mean_diff: float = DEFAULT_MAX_MEAN_DIFF,
    max_pct_gt_2: float = DEFAULT_MAX_PCT_GT_2,
    diff_map: bool = False,
    mode: str = "side_by_side",
) -> dict:
    """Compare spot_<label>.png images in dir_a and dir_b, writing side_by_side_<label>.png and metrics.json."""
    dir_a = dir_a.resolve()
    dir_b = dir_b.resolve()
    out_dir = out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    a_labels = _list_spot_labels(dir_a)
    b_labels = _list_spot_labels(dir_b)
    missing_in_a = sorted(b_labels - a_labels)
    missing_in_b = sorted(a_labels - b_labels)
    has_missing = bool(missing_in_a or missing_in_b)
    missing_spots = {"in_a": missing_in_a, "in_b": missing_in_b}
    labels = discover_common_spots(dir_a, dir_b, preferred_labels)
    if not labels:
        raise SystemExit(f"FAIL: no common spot_*.png files found in {dir_a} and {dir_b}")

    spots_report: dict[str, dict] = {}
    for lbl in labels:
        img_a = dir_a / f"spot_{lbl}.png"
        img_b = dir_b / f"spot_{lbl}.png"
        m = compare_images(img_a, img_b, max_mean_diff=max_mean_diff, max_pct_gt_2=max_pct_gt_2)
        cam_txt = _spot_camera_from_capture(dir_a, lbl) or _spot_camera_from_capture(dir_b, lbl)
        comp_path = out_dir / f"side_by_side_{lbl}.png"
        make_side_by_side(
            img_a, img_b, comp_path,
            spot_label=lbl, label_a=label_a, label_b=label_b, metrics=m, camera_text=cam_txt,
        )
        entry = {
            **m,
            "image_a": str(img_a),
            "image_b": str(img_b),
            "composite": str(comp_path),
            "camera": cam_txt,
        }
        if diff_map:
            dm = make_diff_map(img_a, img_b, out_dir / f"diff_{lbl}.png")
            entry["diff_map"] = str(dm) if dm is not None else None
        spots_report[lbl] = entry

    all_match = (not has_missing) and all(v["match"] for v in spots_report.values())
    status = "FAIL" if has_missing else ("PASS" if all_match else "DIFF")
    report = {
        "mode": mode,
        "label_a": label_a,
        "label_b": label_b,
        "dir_a": str(dir_a),
        "dir_b": str(dir_b),
        "thresholds": {"max_mean_diff": max_mean_diff, "max_pct_gt_2": max_pct_gt_2},
        "spots": spots_report,
        "missing_spots": missing_spots,
        "all_match": all_match,
        "status": status,
    }
    metrics_path = out_dir / "metrics.json"
    metrics_path.write_text(json.dumps(report, indent=2), encoding="utf-8")
    for lbl, e in spots_report.items():
        tag = "MATCH" if e["match"] else "DIFF"
        print(
            f"spot {lbl}: {tag} | mean_abs_diff={e['mean_abs_diff']:.4f} "
            f"| pct_pixels_gt_2={e['pct_pixels_gt_2']:.4f}% | max_abs_diff={e['max_abs_diff']} "
            f"-> {e['composite']}",
            flush=True,
        )
    if has_missing:
        print(f"MISSING SPOTS: in_a={missing_in_a} in_b={missing_in_b}", flush=True)
    print(f"metrics: {metrics_path} (status={status}, all_match={all_match})", flush=True)
    return report


# --- live capture -----------------------------------------------------------------------------------------

def _srv_rcon_quiet(srv, cmd: str, timeout: float = 10.0) -> str:
    try:
        return srv.rcon(cmd, timeout=timeout)
    except (OSError, ValueError):
        return ""


def _prime_rcon(srv) -> None:
    """Clear Factorio's one-time /c achievements warning on a fresh save."""
    _srv_rcon_quiet(srv, "/sc rcon.print('')", 10.0)
    _srv_rcon_quiet(srv, "/sc rcon.print('')", 10.0)


def _teleport(srv, at: tuple[float, float], surface: str = "") -> None:
    import belt_view_check as bvc

    to = f", {json.dumps(surface)}" if surface else ""
    srv.rcon(f"/c __factorio-3d-bridge__ local p = {bvc.PUPPET}; if p then p.teleport({{{at[0]:f}, {at[1]:f}}}{to}) end", timeout=30.0)


def _puppet_at(srv) -> tuple[float, float] | None:
    import belt_view_check as bvc

    r = _srv_rcon_quiet(
        srv,
        f"/c __factorio-3d-bridge__ local p = {bvc.PUPPET}; rcon.print(p and (p.position.x .. ',' .. p.position.y) or 'none')",
        10.0,
    )
    tail = r.strip().splitlines()[-1] if r.strip() else "none"
    try:
        return None if tail == "none" else tuple(float(v) for v in tail.split(","))
    except ValueError:
        return None


class ScratchTickPoller:
    """Poll game.tick and bridge rate level over ScratchServer.rcon() in belt_view_check.pace_of() format."""

    def __init__(self, srv, out_path: pathlib.Path, every: float = 2.0) -> None:
        self.srv = srv
        self.out_path = out_path
        self.every = every
        self.rows: list[dict] = []
        self._stop = threading.Event()
        self._thread = threading.Thread(target=self._run, daemon=True)

    def start(self) -> ScratchTickPoller:
        self._thread.start()
        return self

    def stop(self) -> list[dict]:
        self._stop.set()
        self._thread.join(self.every * 3)
        return self.rows

    def _run(self) -> None:
        import belt_view_check as bvc

        n = 0
        with open(self.out_path, "a", encoding="utf-8") as f:
            while not self._stop.wait(self.every):
                row: dict = {"t": time.time(), "tick": None, "rate": None}
                lines = _srv_rcon_quiet(self.srv, "/sc rcon.print(game.tick)", 5.0).strip().splitlines()
                if lines and lines[-1].strip().isdigit():
                    row["tick"] = int(lines[-1].strip())
                if n % 3 == 0:
                    lv = bvc.rate_levels(_srv_rcon_quiet(self.srv, "/f3d-status", 5.0))
                    row["rate"] = lv[-1] if lv else None
                n += 1
                self.rows.append(row)
                f.write(json.dumps(row) + "\n")
                f.flush()


def _set_freeze(srv, mode: str, on: bool) -> bool:
    if mode == "speed":
        cmd = "/sc game.speed = 0.01" if on else "/sc game.speed = 1"
    elif mode == "pause":
        cmd = "/sc game.tick_paused = true" if on else "/sc game.tick_paused = false"
    else:
        return True
    for attempt in range(2):
        try:
            srv.rcon(cmd, timeout=10.0)
            return True
        except (OSError, ValueError):
            if attempt == 0:
                time.sleep(0.5)
    return False


def _shot_confirmed_ready(path: pathlib.Path, client_out: pathlib.Path, t_ready: float) -> bool:
    """True when `path` was written after `t_ready`, logged OK (or settled on disk), and opens cleanly as PNG."""
    try:
        st = path.stat()
    except OSError:
        return False
    if st.st_size < 100 or st.st_mtime < t_ready:
        return False
    ok_logged = False
    try:
        log_text = client_out.read_text(encoding="utf-8", errors="replace")
        if f"screenshot {path.as_posix()}: OK" in log_text or f"screenshot {path}: OK" in log_text:
            ok_logged = True
    except OSError:
        pass
    if not ok_logged:
        # Fallback if stdout is block-buffered: ensure size stays stable for 0.3s.
        time.sleep(0.3)
        try:
            st2 = path.stat()
        except OSError:
            return False
        if st2.st_size != st.st_size or st2.st_mtime != st.st_mtime:
            return False
    try:
        from PIL import Image

        with Image.open(path) as im:
            im.load()
        return True
    except Exception:
        return False


def _is_shot_frame(row: object) -> bool:
    return isinstance(row, list) and len(row) > 19 and isinstance(row[19], dict) and int(row[19].get("shot") or 0) == 1


def _read_probe_stats(probe_path: pathlib.Path | None, logs: list[pathlib.Path]) -> dict:
    if probe_path is None or not probe_path.exists():
        return {}
    import walk_bench as wb

    try:
        data = json.loads(probe_path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    raw_frames = data.get("frames") if isinstance(data, dict) else None
    if not isinstance(raw_frames, list) or not raw_frames:
        return {}
    clean_frames = [r for r in raw_frames if not _is_shot_frame(r)]
    shot_excluded = len(raw_frames) - len(clean_frames)
    if not clean_frames:
        return {}
    summary = wb.summarize({**data, "frames": clean_frames})
    frame_p50 = float((summary.get("frame") or {}).get("p50") or 0.0)
    return {
        "frames": summary.get("frames", 0),
        "shot_frames_excluded": shot_excluded,
        "fps_p50": round(1000.0 / frame_p50, 1) if frame_p50 > 0.0 else None,
        "frame": summary.get("frame"),
        "main": summary.get("main"),
        "render_wait": summary.get("render_wait"),
        "engine": wb.engine_conditions(data, logs),
    }


def _wait_for_join(
    a: argparse.Namespace,
    spot: Spot,
    client: subprocess.Popen,
    srv,
    client_out: pathlib.Path,
    godot_log: pathlib.Path,
    t_client: float,
) -> float:
    import walk_bench as wb

    port_text = f"client on port {a.client_udp_port}"
    while port_text not in _srv_rcon_quiet(srv, "/f3d-status", 10.0):
        if client.poll() is not None:
            tail = wb.log_tail([client_out, godot_log])
            raise SystemExit(
                f"FAIL: client stopped before joining for spot {spot.label} (exit {client.returncode}): "
                + " | ".join(tail[-5:])
            )
        if time.time() - t_client > a.join_timeout:
            raise SystemExit(f"FAIL: client did not join in {a.join_timeout:.0f}s for spot {spot.label}")
        time.sleep(1.0)
    t_joined = time.time()
    if a.at_xy is not None:
        _teleport(srv, a.at_xy, a.surface)
    at_actual = _puppet_at(srv)
    print(
        f"spot {spot.label} ({spot.camera_arg()}): joined in {t_joined - t_client:.1f}s "
        f"at {at_actual}; settling {a.settle:.0f}s",
        flush=True,
    )
    return t_joined


def _wait_for_settled_shot(
    a: argparse.Namespace,
    spot: Spot,
    client: subprocess.Popen,
    scheduled: list[tuple[int, pathlib.Path]],
    client_out: pathlib.Path,
    pre_existing: set[pathlib.Path],
    t_ready: float,
) -> pathlib.Path:
    deadline = t_ready + a.shot_timeout
    while time.time() < deadline:
        if client.poll() is not None:
            raise SystemExit(f"FAIL: client stopped before screenshot for spot {spot.label}: see {client_out}")
        for _t, spath in scheduled:
            if spath in pre_existing:
                continue
            if _shot_confirmed_ready(spath, client_out, t_ready):
                return spath
        time.sleep(0.25)
    raise SystemExit(f"FAIL: no settled screenshot captured for spot {spot.label} within {a.shot_timeout:.0f}s")


def _read_profile_line(godot_log: pathlib.Path, is_exe: bool, allow_no_zenith: bool) -> str:
    import test_profile

    if not is_exe:
        return test_profile.require_zenith_in_log(godot_log, allow_no_zenith)
    try:
        lines = [ln for ln in godot_log.read_text(encoding="utf-8", errors="replace").splitlines() if ln.startswith("[profile]")]
        return lines[-1] if lines else ""
    except OSError:
        return ""


def capture_spot(
    a: argparse.Namespace,
    spot: Spot,
    exe: str,
    worktree: pathlib.Path,
    srv,
    out: pathlib.Path,
    cfg: pathlib.Path,
    profile_args: list[str],
    *,
    is_exe: bool = False,
    extra_client_args: list[str] = (),
) -> dict:
    """Launch the windowed client at one fixed camera spot, settle, optionally freeze, capture PNG."""
    import belt_view_check as bvc
    from PIL import Image

    cmd, scheduled, probe_path = spot_client_command(
        a, spot, exe, worktree, out, cfg, profile_args, is_exe=is_exe, extra_client_args=extra_client_args,
    )
    if use_clear_weather(a, extra_client_args) and not (out / "weather_clear.json").is_file():
        write_clear_weather_timeline(out / "weather_clear.json")
    tmp_dir = scheduled[0][1].parent
    tmp_dir.mkdir(parents=True, exist_ok=True)
    if probe_path is not None:
        probe_path.unlink(missing_ok=True)
    (out / f"spot_{spot.label}_cmd.txt").write_text(format_cmd_line(cmd), encoding="utf-8")

    client_out = out / f"spot_{spot.label}_client.out"
    godot_log = (out / f"spot_{spot.label}_godot.log").resolve()
    poll_path = out / f"spot_{spot.label}_poll.jsonl"
    poll_path.unlink(missing_ok=True)

    client = poller = None
    frozen = False
    freeze_ok: bool | None = None
    rows: list[dict] = []
    t_client = t_joined = t_settled = time.time()
    try:
        with open(client_out, "w", encoding="utf-8", errors="replace") as co:
            popen_kwargs: dict = {
                "cwd": str(worktree),
                "stdout": co,
                "stderr": subprocess.STDOUT,
                "stdin": subprocess.DEVNULL,
            }
            create_no_window = getattr(subprocess, "CREATE_NO_WINDOW", 0)
            if create_no_window:
                popen_kwargs["creationflags"] = create_no_window
            client = subprocess.Popen(cmd, **popen_kwargs)
        poller = ScratchTickPoller(srv, poll_path).start()
        t_joined = _wait_for_join(a, spot, client, srv, client_out, godot_log, t_client)

        while time.time() - t_joined < a.settle:
            if client.poll() is not None:
                raise SystemExit(f"FAIL: client stopped while settling spot {spot.label}: see {client_out}")
            time.sleep(0.5)
        if probe_path is not None:
            probe_wait_end = time.time() + 15.0
            while not probe_path.exists() and time.time() < probe_wait_end and client.poll() is None:
                time.sleep(0.5)

        t_settled = time.time()
        rows = poller.stop()
        poller = None
        if a.freeze_mode != "off":
            freeze_ok = _set_freeze(srv, a.freeze_mode, True)
            frozen = freeze_ok
            if not freeze_ok:
                print(f"WARNING: failed to freeze server ({a.freeze_mode}) for spot {spot.label}", flush=True)
            else:
                rest = min(a.freeze_rest, 0.5) if a.freeze_mode == "pause" else a.freeze_rest
                if rest > 0.0:
                    time.sleep(rest)

        pre_existing = {p for _t, p in scheduled if p.exists()}
        chosen_shot = _wait_for_settled_shot(a, spot, client, scheduled, client_out, pre_existing, time.time())
    finally:
        if frozen:
            if not _set_freeze(srv, a.freeze_mode, False):
                print(f"WARNING: failed to restore server after freeze for spot {spot.label}", flush=True)
        if poller is not None:
            rows = poller.stop()
        if client is not None and client.poll() is None:
            bvc.kill_tree(client.pid)

    final_png = (out / f"spot_{spot.label}.png").resolve()
    shutil.copyfile(chosen_shot, final_png)
    for _t, spath in scheduled:
        spath.unlink(missing_ok=True)
    try:
        tmp_dir.rmdir()
    except OSError:
        pass

    profile_line = _read_profile_line(godot_log, is_exe, getattr(a, "allow_no_zenith_pack", False))
    with Image.open(final_png) as im:
        img_size = list(im.size)

    pace = bvc.pace_of(rows, t_joined, t_settled)
    ups_ok = pace is not None and float(pace["ups"]) >= a.min_ups
    probe_stats = _read_probe_stats(probe_path, [client_out, godot_log])
    spot_status = "PASS" if (ups_ok or a.diagnostic) else "INVALID"

    ups_txt = bvc.pace_text(pace) if pace else "unknown"
    fps_txt = f"{probe_stats['fps_p50']:.1f} FPS (p99 {probe_stats['frame']['p99']:.2f} ms)" if probe_stats.get("fps_p50") else "n/a"
    print(f"spot {spot.label}: {spot_status} | {img_size[0]}x{img_size[1]} | UPS {ups_txt} | {fps_txt} -> {final_png}", flush=True)
    if profile_line:
        print(f"  {profile_line}", flush=True)

    return {
        "label": spot.label,
        "camera": spot.camera_arg(),
        "geometry": spot.geometry(),
        "screenshot": str(final_png),
        "size": img_size,
        "joined_s": round(t_joined - t_client, 2),
        "settled_s": round(t_settled - t_joined, 2),
        "total_s": round(time.time() - t_client, 2),
        "pace": pace,
        "ups_ok": ups_ok,
        "freeze_ok": freeze_ok,
        "probe": probe_stats,
        "profile_line": profile_line,
        "status": spot_status,
    }


def _resolve_target(a: argparse.Namespace, worktree_str: str, exe_str: str) -> tuple[str, pathlib.Path, pathlib.Path, dict, bool]:
    import belt_view_check as bvc
    import test_profile

    is_exe = bool(exe_str)
    wt = pathlib.Path(worktree_str).resolve()
    if is_exe:
        exe = str(pathlib.Path(exe_str).resolve())
        server_root = pathlib.Path(a.server_root).resolve() if a.server_root else pathlib.Path(exe).parent
        profile = {"line": f"exported build as packaged: {pathlib.Path(exe).parent.name}", "args": [], "profile": "exe"}
    else:
        exe = bvc.godot_exe(a.godot)
        server_root = pathlib.Path(a.server_root).resolve() if a.server_root else wt
        profile = test_profile.for_tool(test_profile.chosen(a), wt, allow_no_zenith_pack=a.allow_no_zenith_pack)
    return exe, wt, server_root, profile, is_exe


def _find_save(a: argparse.Namespace, server_root: pathlib.Path) -> pathlib.Path:
    import test_profile

    if a.save:
        src = pathlib.Path(a.save)
        if not src.exists():
            raise SystemExit(f"no save at {src}: pass --save <save.zip>")
        return src
    candidates: list[pathlib.Path] = []
    for root_dir in (server_root, test_profile.main_checkout(server_root), test_profile.main_checkout(ROOT)):
        saves_dir = root_dir / "server" / "saves"
        if saves_dir not in candidates:
            candidates.append(saves_dir)
    for saves_dir in candidates:
        for name in ("Zenith Test Nauvis.zip", "zt.zip"):
            p = saves_dir / name
            if p.exists():
                return p
    searched = ", ".join(str(d) for d in candidates)
    raise SystemExit(f"no save found in {searched}: pass --save <save.zip>")


def capture_build(
    a: argparse.Namespace,
    out: pathlib.Path,
    *,
    worktree_str: str,
    exe_str: str = "",
    label: str = "capture",
    extra_client_args: list[str] = (),
    extra_settings: list[str] = (),
) -> dict:
    """Capture all configured spots for one build/switch configuration into `out`."""
    import belt_view_check as bvc
    import test_profile

    out = out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    exe, wt, server_root, profile, is_exe = _resolve_target(a, worktree_str, exe_str)
    cfg = out / "settings.cfg"
    write_settings(cfg, a, extra_settings)
    weather_path: pathlib.Path | None = None
    if use_clear_weather(a, extra_client_args):
        weather_path = write_clear_weather_timeline(out / "weather_clear.json")
    print(f"[{label}] {profile['line']}", flush=True)

    if a.dry_run:
        print(f"[{label}] server root: {server_root}")
        print(f"[{label}] settings.cfg:\n{cfg.read_text(encoding='utf-8')}")
        spot_cmds = []
        for sp in a.spots:
            cmd, _sched, _probe = spot_client_command(
                a, sp, exe, wt, out, cfg, list(profile["args"]), is_exe=is_exe, extra_client_args=extra_client_args,
            )
            line = format_cmd_line(cmd)
            print(f"[{label}] spot {sp.label} ({sp.camera_arg()}): {line}")
            spot_cmds.append({"label": sp.label, "camera": sp.camera_arg(), "geometry": sp.geometry(), "cmd": cmd})
        return {"label": label, "dry_run": True, "server_root": str(server_root), "spots": spot_cmds, "status": "PASS"}

    import scratch_server

    save_src = _find_save(a, server_root)
    mod_dir = server_root / "mod" / "factorio-3d-bridge"
    settings_json = server_root / "server" / "server-settings.json"
    srv_settings = settings_json if settings_json.is_file() else scratch_server.DEFAULT_SERVER_SETTINGS

    lock = bvc.Lock(a.lock, f"far_shots {label} {wt}")
    srv = None
    spot_results: list[dict] = []
    t0 = time.time()
    lock.acquire()
    try:
        srv = scratch_server.ScratchServer(
            factorio_bin=a.factorio or None,
            udp_port=a.port_list[0],
            game_port=a.port_list[1],
            rcon_port=a.port_list[2],
            mod_dir=mod_dir,
            server_settings=srv_settings,
        )
        srv.saves_dir.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(save_src, srv.save_path)
        srv.start(wait_timeout=300.0)
        _prime_rcon(srv)
        if a.at_xy is not None:
            _teleport(srv, a.at_xy, a.surface)
        print(f"[{label}] scratch server ready in {time.time() - t0:.0f}s (save {save_src.name})", flush=True)
        for sp in a.spots:
            res = capture_spot(
                a, sp, exe, wt, srv, out, cfg, list(profile["args"]),
                is_exe=is_exe, extra_client_args=extra_client_args,
            )
            spot_results.append(res)
    finally:
        if srv is not None:
            try:
                srv.stop()
            finally:
                try:
                    log_src = srv.data_dir / "stdout.log"
                    if log_src.is_file():
                        shutil.copyfile(log_src, out / "server.out")
                except OSError:
                    pass
                srv.cleanup()
        lock.release()

    all_pass = all(r["status"] == "PASS" for r in spot_results)
    capture_meta = {
        "label": label,
        "run_kind": a.run_kind,
        "worktree": str(wt),
        "exe": "exported" if is_exe else "source",
        "save": save_src.name,
        "at": list(a.at_xy) if a.at_xy else None,
        "surface": a.surface,
        "daytime": a.daytime,
        "clean_shot": not a.no_clean_shot,
        "clear_weather": weather_path is not None,
        "weather_timeline": str(weather_path) if weather_path is not None else "",
        "freeze_mode": a.freeze_mode,
        "settle_s": a.settle,
        "resolution": a.resolution,
        "profile": test_profile.record(profile) if not is_exe else profile["line"],
        "client_args": list(a.client_arg) + list(extra_client_args),
        "client_settings": settings_lines(a, extra_settings),
        "spots": spot_results,
        "seconds": round(time.time() - t0, 1),
        "status": "PASS" if all_pass else "INVALID",
    }
    (out / "capture.json").write_text(json.dumps(capture_meta, indent=2), encoding="utf-8")
    print(f"[{label}] capture {capture_meta['status']} in {capture_meta['seconds']:.1f}s -> {out / 'capture.json'}", flush=True)
    return capture_meta


def default_out_dir() -> pathlib.Path:
    import test_profile

    return test_profile.main_checkout(ROOT) / "art-src" / "bench" / "far-shots" / time.strftime("%Y%m%d-%H%M%S")


def main(argv: list[str] | None = None) -> int:
    a = parse_args(argv)
    out = pathlib.Path(a.out) if a.out else default_out_dir()

    if a.side_by_side:
        dir_a, dir_b = pathlib.Path(a.side_by_side[0]), pathlib.Path(a.side_by_side[1])
        report = compare_directories(
            dir_a, dir_b, out,
            label_a=a.label_a,
            label_b=a.label_b,
            preferred_labels=[sp.label for sp in a.spots],
            max_mean_diff=a.max_mean_diff,
            max_pct_gt_2=a.max_pct_gt2,
            diff_map=a.diff_map,
            mode="side_by_side",
        )
        if report["status"] == "FAIL":
            return 1
        if a.expect_match and not report["all_match"]:
            return 1
        return 0

    if a.compare:
        wt_a = a.worktree_a or a.worktree
        wt_b = a.worktree_b or a.worktree
        exe_a = a.exe_a or a.exe
        exe_b = a.exe_b or a.exe
        run_a_dir = out / "run_a"
        run_b_dir = out / "run_b"
        meta_a = capture_build(
            a, run_a_dir, worktree_str=wt_a, exe_str=exe_a, label=a.label_a,
            extra_client_args=a.client_arg_a, extra_settings=a.client_setting_a,
        )
        meta_b = capture_build(
            a, run_b_dir, worktree_str=wt_b, exe_str=exe_b, label=a.label_b,
            extra_client_args=a.client_arg_b, extra_settings=a.client_setting_b,
        )
        if a.dry_run:
            return 0
        report = compare_directories(
            run_a_dir, run_b_dir, out,
            label_a=a.label_a,
            label_b=a.label_b,
            preferred_labels=[sp.label for sp in a.spots],
            max_mean_diff=a.max_mean_diff,
            max_pct_gt_2=a.max_pct_gt2,
            diff_map=a.diff_map,
            mode="compare",
        )
        valid_both = meta_a["status"] == "PASS" and meta_b["status"] == "PASS"
        if not valid_both or report["status"] == "FAIL":
            return 1
        if a.expect_match and not report["all_match"]:
            return 1
        return 0

    meta = capture_build(a, out, worktree_str=a.worktree, exe_str=a.exe, label=a.label_a)
    return 0 if meta["status"] == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main())
