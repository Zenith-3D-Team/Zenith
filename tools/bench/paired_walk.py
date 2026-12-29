#!/usr/bin/env python3
"""paired_walk.py: AB/BA/AB paired walk benchmark driver wrapping tools/bench/walk_bench.py.

Runs alternating pairs of switch-off baseline (A) and candidate (B) walks in strict AB/BA/AB order
(default 3 pairs = 6 runs: A, B, B, A, A, B), enforcing Zenith's validity gates on every run:

  - Every run invokes walk_bench.py on a fresh copy of --save, identical --route, --at, --view
    (default window = 1920x1080), --driver, --ports, honoring --lock, labeled --temp warm|cold.
  - A single run is INVALID if walk_bench fails or marks it invalid, probe.json is missing/malformed,
    UPS < --min-ups (default 59.5; from end to end, and once the tick counter had caught up), the server
    tick stepped back over 60 ticks or for over 1 s, FPS < fps_cap * --min-fps-ratio (default 0.98) when fps_cap > 0,
    slow-frame share > --max-slow-pct (optional), or the client [profile] Zenith pack line is missing
    (unless --allow-no-zenith-pack).
  - Whole-set rejection: if ANY run in the set is INVALID, the ENTIRE set verdict is INVALID
    (valid=False, exit code 2), listing every offending run and reason. Never reports PASS or FAIL
    on an invalid set.

Usage:
    python tools/bench/paired_walk.py --save <bus.zip> --route fast --view window \\
        --a-client-arg=--far-ring=off --b-client-arg=--far-ring=on --out <dir>
    python tools/bench/paired_walk.py --a-worktree <base> --b-worktree <cand> --dry-run
    python tools/bench/paired_walk.py --summarize <paired_out_dir>
"""
from __future__ import annotations

import argparse
import dataclasses
import json
import math
import os
import pathlib
import re
import statistics
import subprocess
import sys
import tempfile
import time
from typing import Any, Callable

ROOT = pathlib.Path(__file__).resolve().parents[2]
TOOLS_DIR = ROOT / "tools"
BENCH_DIR = pathlib.Path(__file__).resolve().parent
for _p in (str(TOOLS_DIR), str(BENCH_DIR)):
    if _p not in sys.path:
        sys.path.insert(0, _p)

import safe_delete  # noqa: E402
import test_profile  # noqa: E402
import walk_bench  # noqa: E402

try:
    import bench_vet  # noqa: E402
except ImportError:
    bench_vet = None  # type: ignore[assignment]

EXIT_PASS = 0
EXIT_FAIL = 1
EXIT_INVALID = 2

DEFAULT_PORTS = "36500,36501,36502"
DEFAULT_PAIRS = 3
DEFAULT_MIN_UPS = 59.5
DEFAULT_FPS_CAP = 60.0
DEFAULT_MIN_FPS_RATIO = 0.98
_FLOAT_EPS = 1e-9
_UPS_CONSISTENCY_EPS = 1e-5
CAUGHT_UP_SLACK_TICKS = 2.0
VIEW_RESOLUTIONS = {"window": "1920x1080", "4k-dlss": "3840x2160"}
RUN_DIR_RE = re.compile(r"^run_(\d+)_([AB])$")

# (metric_key, unit, higher_is_better)
COMPARED_METRICS: tuple[tuple[str, str, bool], ...] = (
    ("frame_p50", "ms", False),
    ("frame_p90", "ms", False),
    ("frame_p99", "ms", False),
    ("frame_max", "ms", False),
    ("main_p50", "ms", False),
    ("main_p99", "ms", False),
    ("render_wait_p99", "ms", False),
    ("stalls_100_300", "count", False),
    ("stalls_over_300", "count", False),
    ("over_16_7", "count", False),
    ("ups", "UPS", True),
    ("fps", "FPS", True),
)

_DASH_VALUE_FLAGS = frozenset({
    "--a-client-arg",
    "--b-client-arg",
    "--client-arg",
    "--a-engine-arg",
    "--b-engine-arg",
    "--engine-arg",
    "--a-setting",
    "--b-setting",
    "--client-setting",
    "--at",
    "--camera",
})

_BOOL_FORWARD_FLAGS: tuple[tuple[str, str], ...] = (
    ("mock", "--mock"),
    ("headless", "--headless"),
    ("diagnostic", "--diagnostic"),
)


@dataclasses.dataclass(frozen=True)
class GateConfig:
    """Validity and goal thresholds for a paired benchmark set."""

    min_ups: float = DEFAULT_MIN_UPS
    fps_cap: float | None = None
    min_fps_ratio: float = DEFAULT_MIN_FPS_RATIO
    max_slow_pct: float | None = None
    goal_p99: float | None = None
    allow_no_zenith_pack: bool = False


@dataclasses.dataclass(frozen=True)
class RunSpec:
    """One scheduled run inside an AB/BA/AB paired set."""

    index: int
    pair: int
    side: str
    label: str
    run_id: str
    out_dir: pathlib.Path
    temp: str
    cmd: list[str]


@dataclasses.dataclass(frozen=True)
class RunArtifacts:
    """Parsed files and derived metrics for one completed run."""

    summary: dict[str, Any] | None
    summary_err: str | None
    probe: dict[str, Any] | None
    probe_err: str | None
    metrics: dict[str, Any]
    raw_metrics: dict[str, Any]
    raw_ups: float | None
    raw_fps: float | None
    raw_fps_cap: float
    profile_line: str
    zenith_ok: bool | None
    walk_bench_rc: int | None
    requested_view_radius: int | None = None
    effective_view_radius: int | None = None
    diagnostic: bool = False
    qualifies_production: bool = True


def _is_finite_number(val: object) -> bool:
    return isinstance(val, (int, float)) and not isinstance(val, bool) and math.isfinite(float(val))


def build_schedule(pairs: int = DEFAULT_PAIRS) -> list[str]:
    """Return alternating AB/BA pairs: 1->[A,B], 2->[A,B,B,A], 3->[A,B,B,A,A,B]."""
    if isinstance(pairs, bool) or not isinstance(pairs, int) or pairs < 1:
        raise ValueError(f"pairs must be an integer >= 1, got {pairs!r}")
    sched: list[str] = []
    for pair_idx in range(pairs):
        sched.extend(("A", "B") if pair_idx % 2 == 0 else ("B", "A"))
    return sched


def schedule_code(schedule: list[str]) -> str:
    """Format ['A','B','B','A','A','B'] as 'AB/BA/AB'."""
    chunks = ["".join(schedule[i : i + 2]) for i in range(0, len(schedule), 2)]
    return "/".join(chunks)


def _own_option_strings(parser: argparse.ArgumentParser) -> set[str]:
    opts: set[str] = set()
    for action in parser._actions:  # noqa: SLF001
        opts.update(action.option_strings)
    return opts


def _normalize_argv(argv: list[str], own_flags: set[str]) -> list[str]:
    """Allow `--a-client-arg --far-ring=off` and `--at -62,-26` without argparse rejecting `-...` values."""
    out: list[str] = []
    i = 0
    while i < len(argv):
        tok = argv[i]
        if tok in _DASH_VALUE_FLAGS and i + 1 < len(argv):
            nxt = argv[i + 1]
            nxt_flag = nxt.split("=", 1)[0]
            if nxt.startswith("-") and nxt_flag not in own_flags:
                out.append(f"{tok}={nxt}")
                i += 2
                continue
        out.append(tok)
        i += 1
    return out


def _build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--worktree", default=str(ROOT), help="default checkout for A and B (default: this repo)")
    ap.add_argument("--a-worktree", default="", help="checkout for side A (switch-off baseline)")
    ap.add_argument("--b-worktree", default="", help="checkout for side B (candidate)")
    ap.add_argument("--a-label", default="A", help="display label for side A (default: A)")
    ap.add_argument("--b-label", default="B", help="display label for side B (default: B)")
    ap.add_argument("--exe", default="", help="exported Zenith.exe for both A and B")
    ap.add_argument("--a-exe", default="", help="exported Zenith.exe for side A")
    ap.add_argument("--b-exe", default="", help="exported Zenith.exe for side B")
    ap.add_argument("--server-root", default="", help="default server root for walk_bench.py")
    ap.add_argument("--a-server-root", default="", help="server root for side A")
    ap.add_argument("--b-server-root", default="", help="server root for side B")
    ap.add_argument("--a-client-arg", action="append", default=[], help="client arg for side A (switch off)")
    ap.add_argument("--b-client-arg", action="append", default=[], help="client arg for side B (switch on)")
    ap.add_argument("--a-setting", action="append", default=[], help="[graphics] key=value for side A")
    ap.add_argument("--b-setting", action="append", default=[], help="[graphics] key=value for side B")
    ap.add_argument("--a-engine-arg", action="append", default=[], help="engine arg (before --) for side A")
    ap.add_argument("--b-engine-arg", action="append", default=[], help="engine arg (before --) for side B")
    ap.add_argument("--client-arg", action="append", default=[], help="shared client arg for both A and B")
    ap.add_argument("--client-setting", action="append", default=[], help="shared [graphics] key=value for A and B")
    ap.add_argument("--engine-arg", action="append", default=[], help="shared engine arg for both A and B")
    ap.add_argument("--pairs", type=int, default=DEFAULT_PAIRS,
                    help="alternating AB/BA pairs (default 3 -> AB/BA/AB, 6 runs)")
    ap.add_argument("--temp", choices=("warm", "cold"), default="warm",
                    help="run temperature label (warm or cold; cold cache clearing is disabled unless --allow-cold-cache is passed)")
    ap.add_argument("--allow-cold-cache", action="store_true",
                    help="explicit opt-in required for --temp cold cache clearing inside --cold-cache-root")
    ap.add_argument("--cold-cache-root", default="",
                    help="explicitly disposable benchmark cache root controlled by the harness (required with --temp cold)")
    ap.add_argument("--cold-cache-dir", action="append", default=[],
                    help="strict subdirectory inside --cold-cache-root cleared via safe_delete before each run when --temp cold (repeatable)")
    ap.add_argument("--save", default="", help="Factorio save path (copied fresh per run by walk_bench.py)")
    ap.add_argument("--route", default="fast", help="stutter probe route (default: fast)")
    ap.add_argument("--at", default="-62,-26", help="character start coordinates x,y (default: -62,-26)")
    ap.add_argument("--surface", default="", help="surface name for --at")
    ap.add_argument("--view", choices=walk_bench.VIEWS, default="window",
                    help="window (1920x1080, default) or 4k-dlss")
    ap.add_argument("--camera", default="", help="camera passed to walk_bench.py (top, free, or yaw,pitch,dist[,ortho])")
    ap.add_argument("--size", type=float, default=60.0, help="ortho top camera tile height (default: 60)")
    ap.add_argument("--render-thread", choices=("separate", "safe"), default="separate")
    ap.add_argument("--driver", choices=("", "d3d12", "vulkan"), default="", help="renderer driver pin")
    ap.add_argument("--godot", default="", help="Godot console binary path")
    ap.add_argument("--warmup", type=float, default=70.0, help="probe warm-up seconds (default: 70)")
    ap.add_argument("--join-timeout", type=float, default=240.0, help="client join timeout seconds")
    ap.add_argument("--timeout", type=float, default=600.0, help="per-run client timeout seconds")
    ap.add_argument("--hold60", choices=("on", "off"), default="on", help="Hold 60 UPS setting (default: on)")
    ap.add_argument("--fly-speed", type=float, default=0.0, help="route fly speed in tiles/s")
    ap.add_argument("--ports", default=DEFAULT_PORTS, help="UDP,game,RCON ports (default: 36500,36501,36502)")
    ap.add_argument("--lock", default="", help="window/live lock file path (e.g. art-src/alt/runs/window.lock)")
    ap.add_argument("--lock-hold", choices=("set", "run"), default="set",
                    help="set: hold --lock across the entire paired set (default); run: pass --lock per run")
    ap.add_argument("--out", default="", help="paired output directory (default: art-src/bench/paired/<timestamp>)")
    ap.add_argument("--dry-run", action="store_true", help="print the exact schedule and commands without running")
    ap.add_argument("--summarize", default="", help="re-evaluate an existing paired output directory")
    ap.add_argument("--fail-fast", action="store_true", help="stop launching remaining runs after an invalid run")
    ap.add_argument("--mock", action="store_true", help="forward --mock to walk_bench.py")
    ap.add_argument("--headless", action="store_true", help="forward --headless to walk_bench.py")
    ap.add_argument("--diagnostic", action="store_true", help="forward --diagnostic to walk_bench.py")
    ap.add_argument("--min-ups", type=float, default=None,
                    help=f"minimum valid server UPS per run (default: {DEFAULT_MIN_UPS})")
    ap.add_argument("--fps-cap", type=float, default=None,
                    help="explicit FPS cap override (0 = uncapped; default: parsed from settings.cfg or 60)")
    ap.add_argument("--min-fps-ratio", type=float, default=None,
                    help=f"minimum fps/fps_cap ratio when fps_cap > 0 (default: {DEFAULT_MIN_FPS_RATIO})")
    ap.add_argument("--max-slow-pct", type=float, default=None,
                    help="optional max fraction of frames > 16.7 ms (e.g. 0.05 for 5%%)")
    ap.add_argument("--goal-p99", type=float, default=None,
                    help="optional candidate (B) median frame_p99 goal in ms (e.g. 16.67) -> PASS/FAIL")
    ap.add_argument("--json", action="store_true", help="print summary JSON to stdout")
    test_profile.add_arguments(ap)
    return ap


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    """Parse and validate paired_walk.py CLI arguments."""
    ap = _build_parser()
    raw_argv = list(sys.argv[1:] if argv is None else argv)
    a = ap.parse_args(_normalize_argv(raw_argv, _own_option_strings(ap)))

    if a.pairs < 1:
        ap.error("--pairs must be >= 1")
    try:
        a.port_list = [int(p) for p in a.ports.split(",")]
    except ValueError:
        ap.error("--ports must be three comma-separated integers: UDP,game,RCON")
    if len(a.port_list) != 3:
        ap.error("--ports takes three ports: UDP, game, RCON")
    if a.view == "4k-dlss" and a.render_thread != "separate":
        ap.error("--view 4k-dlss requires --render-thread separate")
    if (a.exe or a.a_exe or a.b_exe) and (a.profile or a.bare):
        ap.error("--exe runs an exported build as packaged: do not combine with --profile/--bare")
    if a.min_ups is not None and (not math.isfinite(a.min_ups) or a.min_ups < 0.0):
        ap.error("--min-ups must be a finite number >= 0")
    if a.fps_cap is not None and (not math.isfinite(a.fps_cap) or a.fps_cap < 0.0):
        ap.error("--fps-cap must be a finite number >= 0")
    if a.min_fps_ratio is not None and (not math.isfinite(a.min_fps_ratio) or not (0.0 < a.min_fps_ratio <= 1.5)):
        ap.error("--min-fps-ratio must be a finite number in (0, 1.5]")
    if a.max_slow_pct is not None and (not math.isfinite(a.max_slow_pct) or not (0.0 <= a.max_slow_pct <= 1.0)):
        ap.error("--max-slow-pct must be a finite fraction in [0.0, 1.0]")
    if a.goal_p99 is not None and (not math.isfinite(a.goal_p99) or a.goal_p99 <= 0.0):
        ap.error("--goal-p99 must be a finite number > 0")
    for flag, val in (("--size", a.size), ("--warmup", a.warmup), ("--join-timeout", a.join_timeout),
                      ("--timeout", a.timeout), ("--fly-speed", a.fly_speed)):
        if not math.isfinite(val):
            ap.error(f"{flag} must be a finite number")

    if a.temp == "cold":
        if not a.allow_cold_cache:
            ap.error(
                "--temp cold is disabled by default; pass --allow-cold-cache with an explicit disposable "
                "--cold-cache-root and --cold-cache-dir inside it"
            )
        try:
            validate_cold_cache_dirs(
                a.cold_cache_dir,
                cache_root=a.cold_cache_root,
                protected_paths=_default_protected_paths(a),
            )
        except ValueError as exc:
            ap.error(str(exc))
    elif a.cold_cache_dir or a.cold_cache_root or a.allow_cold_cache:
        ap.error("--allow-cold-cache/--cold-cache-root/--cold-cache-dir require --temp cold")

    a.chosen_profile = test_profile.chosen(a)
    if a.chosen_profile is None:
        env_prof = (os.environ.get(test_profile.ENV_PROFILE, "") or test_profile.DEFAULT_PROFILE).strip().lower()
        a.effective_profile = env_prof if env_prof in ("shipped", "bare") else test_profile.DEFAULT_PROFILE
    else:
        a.effective_profile = a.chosen_profile
    return a


def _finite_float_or(val: Any, default: float | None) -> float | None:
    return float(val) if _is_finite_number(val) else default


def resolve_gates(args: argparse.Namespace, manifest: dict[str, Any] | None = None) -> GateConfig:
    """Resolve effective GateConfig, letting explicit CLI flags override manifest values."""
    raw_mg = (manifest or {}).get("gates")
    mg = raw_mg if isinstance(raw_mg, dict) else {}
    min_ups = args.min_ups if args.min_ups is not None else _finite_float_or(mg.get("min_ups"), DEFAULT_MIN_UPS)
    fps_cap = args.fps_cap if args.fps_cap is not None else _finite_float_or(mg.get("fps_cap"), None)
    min_fps_ratio = (
        args.min_fps_ratio
        if args.min_fps_ratio is not None
        else _finite_float_or(mg.get("min_fps_ratio"), DEFAULT_MIN_FPS_RATIO)
    )
    max_slow_pct = args.max_slow_pct if args.max_slow_pct is not None else _finite_float_or(mg.get("max_slow_pct"), None)
    goal_p99 = args.goal_p99 if args.goal_p99 is not None else _finite_float_or(mg.get("goal_p99"), None)
    allow_no_zenith = bool(args.allow_no_zenith_pack or mg.get("allow_no_zenith_pack", False))
    return GateConfig(
        min_ups=float(DEFAULT_MIN_UPS if min_ups is None else min_ups),
        fps_cap=float(fps_cap) if fps_cap is not None else None,
        min_fps_ratio=float(DEFAULT_MIN_FPS_RATIO if min_fps_ratio is None else min_fps_ratio),
        max_slow_pct=float(max_slow_pct) if max_slow_pct is not None else None,
        goal_p99=float(goal_p99) if goal_p99 is not None else None,
        allow_no_zenith_pack=allow_no_zenith,
    )


def side_config(args: argparse.Namespace, side: str) -> dict[str, Any]:
    """Return resolved configuration for side 'A' (switch-off baseline) or 'B' (candidate)."""
    if side not in ("A", "B"):
        raise ValueError(f"side must be 'A' or 'B', got {side!r}")
    pfx = "a" if side == "A" else "b"
    worktree = getattr(args, f"{pfx}_worktree") or args.worktree
    exe = getattr(args, f"{pfx}_exe") or args.exe
    server_root = getattr(args, f"{pfx}_server_root") or args.server_root
    label = getattr(args, f"{pfx}_label") or side
    side_client_args = list(getattr(args, f"{pfx}_client_arg"))
    side_settings = list(getattr(args, f"{pfx}_setting"))
    side_engine_args = list(getattr(args, f"{pfx}_engine_arg"))
    return {
        "side": side,
        "label": label,
        "role": "baseline (switch off)" if side == "A" else "candidate",
        "worktree": str(pathlib.Path(worktree).resolve()) if worktree and not exe else "",
        "worktree_name": pathlib.Path(worktree).resolve().name if worktree and not exe else "",
        "exe": str(pathlib.Path(exe).resolve()) if exe else "",
        "exe_name": pathlib.Path(exe).name if exe else "",
        "server_root": str(pathlib.Path(server_root).resolve()) if server_root else "",
        "client_args": list(args.client_arg) + side_client_args,
        "side_client_args": side_client_args,
        "settings": list(args.client_setting) + side_settings,
        "side_settings": side_settings,
        "engine_args": list(args.engine_arg) + side_engine_args,
        "side_engine_args": side_engine_args,
    }


def build_walk_bench_command(
    args: argparse.Namespace,
    side: str,
    run_dir: pathlib.Path,
    *,
    walk_bench_script: pathlib.Path | None = None,
) -> list[str]:
    """Build the exact walk_bench.py subprocess command for one run."""
    sc = side_config(args, side)
    wb_path = walk_bench_script or (BENCH_DIR / "walk_bench.py")
    cmd: list[str] = [sys.executable, str(wb_path)]
    if sc["exe"]:
        cmd += ["--exe", sc["exe"]]
    else:
        cmd += ["--worktree", sc["worktree"]]
        if args.godot:
            cmd += ["--godot", args.godot]
        cmd += ["--profile", args.effective_profile]
        if args.allow_no_zenith_pack:
            cmd.append("--allow-no-zenith-pack")
    if sc["server_root"]:
        cmd += ["--server-root", sc["server_root"]]
    if args.save:
        cmd += ["--save", str(pathlib.Path(args.save))]
    cmd += [
        "--route", args.route,
        f"--at={args.at}",
        "--view", args.view,
        "--render-thread", args.render_thread,
        "--warmup", f"{args.warmup:g}",
        "--join-timeout", f"{args.join_timeout:g}",
        "--timeout", f"{args.timeout:g}",
        "--hold60", args.hold60,
        "--ports", args.ports,
        "--out", str(run_dir),
    ]
    if args.surface:
        cmd += ["--surface", args.surface]
    if args.camera:
        cmd += [f"--camera={args.camera}"]
    if args.size != 60.0:
        cmd += ["--size", f"{args.size:g}"]
    if args.driver:
        cmd += ["--driver", args.driver]
    if args.fly_speed:
        cmd += ["--fly-speed", f"{args.fly_speed:g}"]
    if args.lock and args.lock_hold == "run":
        cmd += ["--lock", args.lock]
    for attr_name, flag_str in _BOOL_FORWARD_FLAGS:
        if getattr(args, attr_name, False):
            cmd.append(flag_str)
    for val in sc["engine_args"]:
        cmd.append(f"--engine-arg={val}")
    for val in sc["settings"]:
        cmd.append(f"--client-setting={val}")
    for val in sc["client_args"]:
        cmd.append(f"--client-arg={val}")
    return cmd


def build_plan(args: argparse.Namespace, out_dir: pathlib.Path) -> list[RunSpec]:
    """Build the ordered list of RunSpecs for the AB/BA/AB schedule."""
    schedule = build_schedule(args.pairs)
    labels = {"A": args.a_label or "A", "B": args.b_label or "B"}
    plan: list[RunSpec] = []
    for idx, side in enumerate(schedule, 1):
        pair_num = (idx + 1) // 2
        run_id = f"run_{idx:02d}_{side}"
        run_dir = out_dir / run_id
        cmd = build_walk_bench_command(args, side, run_dir)
        plan.append(RunSpec(
            index=idx,
            pair=pair_num,
            side=side,
            label=labels[side],
            run_id=run_id,
            out_dir=run_dir,
            temp=args.temp,
            cmd=cmd,
        ))
    return plan


# --- Metric extraction & validity checks -------------------------------------------------------------------

def parse_fps_cap(cfg_path: pathlib.Path, explicit_fps_cap: float | None = None) -> float:
    """Resolve effective FPS cap: explicit override -> settings.cfg [graphics] fps_cap -> default 60.0."""
    if explicit_fps_cap is not None:
        return float(explicit_fps_cap)
    if not cfg_path.is_file():
        return DEFAULT_FPS_CAP
    try:
        text = cfg_path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return DEFAULT_FPS_CAP

    in_graphics = False
    cfg_cap: float | None = None
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith((";", "#")):
            continue
        if line.startswith("[") and line.endswith("]"):
            in_graphics = line.lower() == "[graphics]"
            continue
        if not in_graphics or "=" not in line:
            continue
        key, val = (part.strip() for part in line.split("=", 1))
        if key.lower() != "fps_cap":
            continue
        val_clean = val.strip().strip('"').strip("'").lower()
        try:
            parsed = float(val_clean)
            if math.isfinite(parsed) and parsed >= 0.0:
                cfg_cap = parsed
        except ValueError:
            pass

    return cfg_cap if cfg_cap is not None else DEFAULT_FPS_CAP


def _count_valid_probe_frames(probe: dict[str, Any]) -> int:
    frames = probe.get("frames")
    if not isinstance(frames, list):
        return 0
    return sum(
        1
        for row in frames
        if isinstance(row, list) and row and _is_finite_number(row[0]) and float(row[0]) > 0.0
    )


def _probe_tick_samples(probe: dict[str, Any]) -> list[tuple[float, int]]:
    """(seconds since the first one, server_tick) for every timed probe frame that has a tick."""
    samples: list[tuple[float, int]] = []
    ms = 0.0
    for row in probe.get("frames") or []:
        if not isinstance(row, list) or not row or not _is_finite_number(row[0]) or float(row[0]) <= 0.0:
            continue
        if samples:
            ms += float(row[0])
        if len(row) > 11 and _is_finite_number(row[11]):
            samples.append((ms / 1000.0, int(row[11])))
    return samples


def analyze_probe_ticks(probe: dict[str, Any]) -> tuple[float | None, list[str]]:
    """Validate probe.json frame count and server_tick samples, returning (raw_ups, issues).

    The tick may step back briefly (walk_bench.tick_dip_fault); further or for longer is an issue."""
    frames = probe.get("frames")
    if not isinstance(frames, list) or len(frames) < 2:
        return None, ["INSUFFICIENT_PROBE_FRAMES (probe has fewer than 2 frames)"]
    samples = _probe_tick_samples(probe)
    negative = next((tick for _, tick in samples if tick < 0), None)
    if negative is not None:
        return None, [f"INVALID_SERVER_TICK (negative tick {negative})"]
    if len(samples) < 2:
        return None, ["MISSING_SERVER_TICKS (fewer than 2 valid server_tick samples)"]
    fault = walk_bench.tick_dip_fault(samples)
    if fault is not None:
        return None, [f"BACKWARDS_SERVER_TICK ({fault})"]
    elapsed_s = samples[-1][0]
    tick_delta = samples[-1][1] - samples[0][1]
    if elapsed_s <= 0.0 or tick_delta < 0:
        return None, [f"INVALID_TICK_DELTA (delta={tick_delta}, elapsed_s={elapsed_s:.6f})"]
    return tick_delta / elapsed_s, []


def _slow_once_caught_up(probe: dict[str, Any], min_ups: float) -> str | None:
    """The reason when the game ran below `min_ups` once the tick counter had caught up, though it reads as fast enough
    from end to end. More than CAUGHT_UP_SLACK_TICKS short counts: the counter itself wavers by a tick or so."""
    caught = walk_bench.caught_up_ups(_probe_tick_samples(probe))
    if caught is None or (min_ups - caught[0]) * caught[1] <= CAUGHT_UP_SLACK_TICKS:
        return None
    a_s, l_s = _fmt_threshold_pair(caught[0], min_ups)
    return f"UPS_BELOW_THRESHOLD (ups={a_s} < {l_s} over the last {caught[1]:.1f} s, once the tick counter had caught up)"


def compute_ups_from_probe(probe: dict[str, Any]) -> float | None:
    """Compute server UPS from probe.json frames using row[11] server_tick delta / elapsed seconds."""
    ups, _issues = analyze_probe_ticks(probe)
    return ups


def compute_fps_from_probe(probe: dict[str, Any]) -> float | None:
    """Compute average FPS from probe.json valid frame durations."""
    frames = probe.get("frames")
    if not isinstance(frames, list) or not frames:
        return None
    dts = [
        float(row[0])
        for row in frames
        if isinstance(row, list) and row and _is_finite_number(row[0]) and float(row[0]) > 0.0
    ]
    if not dts:
        return None
    total_ms = math.fsum(dts)
    if total_ms <= 0.0:
        return None
    return len(dts) / (total_ms / 1000.0)


def extract_profile_info(run_dir: pathlib.Path) -> tuple[str, bool | None]:
    """Read client [profile] line and Zenith pack status from godot.log or client.out."""
    for name in ("godot.log", "client.out"):
        log_path = run_dir / name
        if not log_path.is_file():
            continue
        try:
            text = log_path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        lines = [ln.strip() for ln in text.splitlines() if ln.strip().startswith("[profile]")]
        if lines:
            return lines[-1], test_profile.zenith_in_client_log(text)
    return "", None


def _read_json_dict(path: pathlib.Path) -> tuple[dict[str, Any] | None, str | None]:
    if not path.is_file():
        return None, "missing"
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        return None, f"malformed ({exc})"
    if not isinstance(data, dict):
        return None, f"expected object, got {type(data).__name__}"
    return data, None


def _compute_raw_probe_metrics(probe: dict[str, Any]) -> dict[str, Any]:
    """Compute unrounded full-precision metrics directly from valid probe.json frames."""
    raw_frames = probe.get("frames", [])
    frames = [
        r for r in raw_frames
        if isinstance(r, list) and r and _is_finite_number(r[0]) and float(r[0]) > 0.0
    ]
    if not frames:
        return {}
    rows = [walk_bench.frame_parts(r) for r in frames]
    frame_vals = [float(r["frame"]) for r in rows]
    main_vals = [float(r["main"]) for r in rows]
    rw_vals = [float(r["render_wait"]) for r in rows]
    total_s, stalls = walk_bench._stalls_summary(rows)
    frames_n = len(rows)
    over_16_7 = sum(1 for v in frame_vals if v > 16.7)
    over_33 = sum(1 for v in frame_vals if v > 33.0)
    over_50 = sum(1 for v in frame_vals if v > 50.0)
    return {
        "frames": frames_n,
        "seconds": total_s,
        "frame_p50": walk_bench.pct(frame_vals, 0.5),
        "frame_p90": walk_bench.pct(frame_vals, 0.9),
        "frame_p99": walk_bench.pct(frame_vals, 0.99),
        "frame_max": max(frame_vals),
        "main_p50": walk_bench.pct(main_vals, 0.5),
        "main_p90": walk_bench.pct(main_vals, 0.9),
        "main_p99": walk_bench.pct(main_vals, 0.99),
        "main_max": max(main_vals),
        "render_wait_p50": walk_bench.pct(rw_vals, 0.5),
        "render_wait_p90": walk_bench.pct(rw_vals, 0.9),
        "render_wait_p99": walk_bench.pct(rw_vals, 0.99),
        "render_wait_max": max(rw_vals),
        "stalls_100_300": int(stalls.get("100_300") or 0),
        "stalls_over_300": int(stalls.get("over_300") or 0),
        "over_16_7": over_16_7,
        "over_33": over_33,
        "over_50": over_50,
        "slow_pct": over_16_7 / frames_n,
    }


def _extract_non_prod_flags(
    summary: dict[str, Any] | None,
    probe: dict[str, Any] | None,
    meta: dict[str, Any] | None = None,
) -> tuple[bool, bool]:
    """Return (is_diagnostic_or_nonprod, qualifies_production) from summary, probe, and run/set metadata."""
    non_prod = False

    def _check_obj(obj: dict[str, Any]) -> None:
        nonlocal non_prod
        if obj.get("diagnostic") is True or obj.get("mock") is True or obj.get("headless") is True:
            non_prod = True
        if obj.get("qualifies_production") is False:
            non_prod = True
        if str(obj.get("status") or "").upper() == "DIAGNOSTIC":
            non_prod = True
        if str(obj.get("view") or "").strip().lower() in ("headless", "mock"):
            non_prod = True

    for obj in (summary, probe, meta):
        if not isinstance(obj, dict):
            continue
        _check_obj(obj)
        for sub_key in ("run", "validation", "config"):
            sub = obj.get(sub_key)
            if isinstance(sub, dict):
                _check_obj(sub)
    return non_prod, not non_prod


def _check_summary_matches_raw_probe(summary: dict[str, Any], raw_m: dict[str, Any]) -> list[str]:
    mismatches: list[str] = []
    if not raw_m:
        return mismatches
    tol_ms = 0.015
    for section, prefix in (("frame", "frame"), ("main", "main"), ("render_wait", "render_wait")):
        sec = summary.get(section)
        if not isinstance(sec, dict):
            continue
        for stat_k in ("p50", "p90", "p99", "max"):
            sv = sec.get(stat_k)
            if sv is None:
                continue
            rk = f"{prefix}_{stat_k}"
            rv = raw_m.get(rk)
            if not _is_finite_number(sv) or (rv is not None and abs(float(sv) - float(rv)) > tol_ms):
                mismatches.append(f"{section}.{stat_k}: summary={sv!r} vs raw={rv:.4f}" if rv is not None else f"{section}.{stat_k}: summary={sv!r}")
    sec_s = summary.get("seconds")
    if sec_s is not None and raw_m.get("seconds") is not None:
        if not _is_finite_number(sec_s) or abs(float(sec_s) - float(raw_m["seconds"])) > 0.02:
            mismatches.append(f"seconds: summary={sec_s!r} vs raw={raw_m['seconds']:.4f}")
    ov = summary.get("over")
    if isinstance(ov, dict):
        for sk, rk in (("16.7", "over_16_7"), ("33", "over_33"), ("50", "over_50")):
            if sk in ov and ov[sk] is not None:
                val = ov[sk]
                if isinstance(val, bool) or not _is_finite_number(val) or float(val) != float(raw_m[rk]):
                    mismatches.append(f"over.{sk}: summary={val!r} vs raw={raw_m[rk]}")
    st = summary.get("stalls")
    if isinstance(st, dict):
        for sk, rk in (("100_300", "stalls_100_300"), ("over_300", "stalls_over_300")):
            if sk in st and st[sk] is not None:
                val = st[sk]
                if isinstance(val, bool) or not _is_finite_number(val) or float(val) != float(raw_m[rk]):
                    mismatches.append(f"stalls.{sk}: summary={val!r} vs raw={raw_m[rk]}")
    return mismatches


def _extract_metrics(
    summary: dict[str, Any] | None,
    probe: dict[str, Any] | None,
    fps_cap: float,
) -> tuple[dict[str, Any], dict[str, Any], float | None, float | None]:
    src = summary if isinstance(summary, dict) else {}
    raw_probe = _compute_raw_probe_metrics(probe) if isinstance(probe, dict) and isinstance(probe.get("frames"), list) else {}

    summary_ups: float | None = None
    for candidate in (src.get("ups"), (src.get("run") or {}).get("ups") if isinstance(src.get("run"), dict) else None):
        if _is_finite_number(candidate):
            summary_ups = float(candidate)
            break

    ups: float | None
    if isinstance(probe, dict):
        probe_ups, tick_issues = analyze_probe_ticks(probe)
        ups = None if tick_issues else probe_ups
    else:
        ups = summary_ups

    fps = compute_fps_from_probe(probe) if isinstance(probe, dict) else None
    if raw_probe:
        frames_n = int(raw_probe["frames"])
        seconds = float(raw_probe["seconds"])
        if fps is None and frames_n > 0 and seconds > 0.0:
            fps = frames_n / seconds
        raw_metrics: dict[str, Any] = dict(raw_probe)
        raw_metrics["ups"] = ups
        raw_metrics["fps"] = fps
        raw_metrics["fps_cap"] = fps_cap
    else:
        frame_st = src.get("frame") if isinstance(src.get("frame"), dict) else {}
        main_st = src.get("main") if isinstance(src.get("main"), dict) else {}
        rw_st = src.get("render_wait") if isinstance(src.get("render_wait"), dict) else {}
        stalls = src.get("stalls") if isinstance(src.get("stalls"), dict) else {}
        over = src.get("over") if isinstance(src.get("over"), dict) else {}
        frames_n = int(src.get("frames") or 0)
        seconds = float(src.get("seconds") or 0.0)
        if fps is None and frames_n > 0 and seconds > 0.0:
            fps = frames_n / seconds
        over_16_7 = int(over.get("16.7") or 0)
        raw_metrics = {
            "frames": frames_n,
            "seconds": seconds,
            "ups": ups,
            "fps": fps,
            "fps_cap": fps_cap,
            "frame_p50": float(frame_st["p50"]) if _is_finite_number(frame_st.get("p50")) else None,
            "frame_p90": float(frame_st["p90"]) if _is_finite_number(frame_st.get("p90")) else None,
            "frame_p99": float(frame_st["p99"]) if _is_finite_number(frame_st.get("p99")) else None,
            "frame_max": float(frame_st["max"]) if _is_finite_number(frame_st.get("max")) else None,
            "main_p50": float(main_st["p50"]) if _is_finite_number(main_st.get("p50")) else None,
            "main_p90": float(main_st["p90"]) if _is_finite_number(main_st.get("p90")) else None,
            "main_p99": float(main_st["p99"]) if _is_finite_number(main_st.get("p99")) else None,
            "main_max": float(main_st["max"]) if _is_finite_number(main_st.get("max")) else None,
            "render_wait_p50": float(rw_st["p50"]) if _is_finite_number(rw_st.get("p50")) else None,
            "render_wait_p90": float(rw_st["p90"]) if _is_finite_number(rw_st.get("p90")) else None,
            "render_wait_p99": float(rw_st["p99"]) if _is_finite_number(rw_st.get("p99")) else None,
            "render_wait_max": float(rw_st["max"]) if _is_finite_number(rw_st.get("max")) else None,
            "stalls_100_300": int(stalls.get("100_300") or 0),
            "stalls_over_300": int(stalls.get("over_300") or 0),
            "over_16_7": over_16_7,
            "over_33": int(over.get("33") or 0),
            "over_50": int(over.get("50") or 0),
            "slow_pct": (over_16_7 / frames_n) if frames_n > 0 else None,
        }

    def _rnd(key: str, digits: int = 3) -> float | None:
        v = raw_metrics.get(key)
        return round(float(v), digits) if _is_finite_number(v) else None

    metrics = {
        "frames": int(raw_metrics["frames"]),
        "seconds": round(float(raw_metrics["seconds"]), 3),
        "ups": _rnd("ups"),
        "fps": _rnd("fps"),
        "fps_cap": round(fps_cap, 2),
        "frame_p50": _rnd("frame_p50"),
        "frame_p90": _rnd("frame_p90"),
        "frame_p99": _rnd("frame_p99"),
        "frame_max": _rnd("frame_max"),
        "main_p50": _rnd("main_p50"),
        "main_p90": _rnd("main_p90"),
        "main_p99": _rnd("main_p99"),
        "main_max": _rnd("main_max"),
        "render_wait_p50": _rnd("render_wait_p50"),
        "render_wait_p90": _rnd("render_wait_p90"),
        "render_wait_p99": _rnd("render_wait_p99"),
        "render_wait_max": _rnd("render_wait_max"),
        "stalls_100_300": int(raw_metrics["stalls_100_300"]),
        "stalls_over_300": int(raw_metrics["stalls_over_300"]),
        "over_16_7": int(raw_metrics["over_16_7"]),
        "over_33": int(raw_metrics["over_33"]),
        "over_50": int(raw_metrics["over_50"]),
        "slow_pct": _rnd("slow_pct", 5),
    }
    return metrics, raw_metrics, ups, fps


def _fmt_threshold_pair(actual: float, limit: float) -> tuple[str, str]:
    prec = ".4f" if abs(actual - limit) < 0.01 else ".2f"
    return format(actual, prec), format(limit, prec)


def _check_run_gates(art: RunArtifacts, gates: GateConfig) -> list[str]:
    reasons: list[str] = []
    if art.walk_bench_rc is not None and art.walk_bench_rc != 0:
        reasons.append(f"WALK_BENCH_EXIT_NONZERO (rc={art.walk_bench_rc})")

    if art.summary_err == "missing":
        reasons.append("MISSING_SUMMARY")
    elif art.summary_err is not None or art.summary is None:
        reasons.append(f"MALFORMED_SUMMARY ({art.summary_err})")
    else:
        wb_valid = art.summary.get("valid") is True
        wb_status = str(art.summary.get("status", ""))
        wb_inc = art.summary.get("incomplete")
        if not wb_valid or wb_status != "PASS" or wb_inc:
            val_obj = art.summary.get("validation") if isinstance(art.summary.get("validation"), dict) else {}
            sub = val_obj.get("reasons") or art.summary.get("invalid_reasons") or ([wb_inc] if wb_inc else [])
            detail = ", ".join(str(x) for x in sub) if sub else f"valid={wb_valid}, status={wb_status!r}"
            reasons.append(f"WALK_BENCH_INVALID ({detail})")

    probe_tick_issues: list[str] = []
    if art.probe_err == "missing":
        reasons.append("MISSING_PROBE")
    elif art.probe_err is not None or art.probe is None:
        reasons.append(f"MALFORMED_PROBE ({art.probe_err})")
    elif not isinstance(art.probe.get("frames"), list) or len(art.probe["frames"]) == 0:
        reasons.append("EMPTY_PROBE_FRAMES")
    else:
        probe_ups, probe_tick_issues = analyze_probe_ticks(art.probe)
        probe_valid_n = _count_valid_probe_frames(art.probe)
        if isinstance(art.summary, dict):
            sf_raw = art.summary.get("frames")
            if sf_raw is not None:
                if not _is_finite_number(sf_raw) or int(sf_raw) != probe_valid_n:
                    reasons.append(f"SUMMARY_FRAME_COUNT_MISMATCH (summary={sf_raw!r}, probe={probe_valid_n})")
            summary_ups_raw: float | None = None
            for cand in (
                art.summary.get("ups"),
                (art.summary.get("run") or {}).get("ups") if isinstance(art.summary.get("run"), dict) else None,
            ):
                if _is_finite_number(cand):
                    summary_ups_raw = float(cand)
                    break
            if summary_ups_raw is not None and probe_ups is not None:
                if abs(summary_ups_raw - probe_ups) > _UPS_CONSISTENCY_EPS:
                    reasons.append(
                        f"SUMMARY_UPS_MISMATCH (summary={summary_ups_raw:.6f}, probe={probe_ups:.6f})"
                    )
            metric_mm = _check_summary_matches_raw_probe(art.summary, art.raw_metrics)
            if metric_mm:
                reasons.append(f"SUMMARY_METRICS_MISMATCH ({'; '.join(metric_mm[:6])})")
        reasons.extend(probe_tick_issues)

    if art.raw_ups is None:
        detail = "; ".join(probe_tick_issues) if probe_tick_issues else "could not compute server UPS from summary.json or probe.json"
        reasons.append(f"UPS_MISSING ({detail})")
    elif art.raw_ups + _FLOAT_EPS < gates.min_ups:
        a_s, l_s = _fmt_threshold_pair(art.raw_ups, gates.min_ups)
        reasons.append(f"UPS_BELOW_THRESHOLD (ups={a_s} < {l_s})")
    elif art.probe is not None:
        slow = _slow_once_caught_up(art.probe, gates.min_ups)
        if slow is not None:
            reasons.append(slow)

    if art.raw_fps is None or art.raw_fps <= 0.0:
        reasons.append("FPS_MISSING")
    elif art.raw_fps_cap > 0.0:
        min_fps = art.raw_fps_cap * gates.min_fps_ratio
        if art.raw_fps + _FLOAT_EPS < min_fps:
            a_s, l_s = _fmt_threshold_pair(art.raw_fps, min_fps)
            reasons.append(
                f"FPS_BELOW_CAP (fps={a_s} < {l_s}, cap={art.raw_fps_cap:.1f}, ratio={gates.min_fps_ratio:.2f})"
            )

    if gates.max_slow_pct is not None:
        frames_n = int(art.metrics.get("frames") or 0)
        over_16_7 = int(art.metrics.get("over_16_7") or 0)
        if frames_n <= 0:
            reasons.append("SLOW_FRAMES_NO_DATA")
        elif (over_16_7 / frames_n) > gates.max_slow_pct:
            reasons.append(
                f"SLOW_FRAMES_EXCEEDED ({over_16_7}/{frames_n} = {over_16_7 / frames_n:.4f} > {gates.max_slow_pct:.4f})"
            )

    if art.requested_view_radius is not None and art.effective_view_radius is not None:
        if art.effective_view_radius != art.requested_view_radius:
            reasons.append(
                f"VIEW_RADIUS_MISMATCH (requested={art.requested_view_radius}, effective={art.effective_view_radius})"
            )

    if not gates.allow_no_zenith_pack:
        if not art.profile_line:
            reasons.append("MISSING_PROFILE_LINE (no [profile] line in godot.log or client.out)")
        elif art.zenith_ok is not True:
            reasons.append(f"NO_ZENITH_PACK ({art.profile_line})")
    return reasons


def evaluate_run(run_dir: pathlib.Path, meta: dict[str, Any], gates: GateConfig) -> dict[str, Any]:
    """Extract all metrics and evaluate validity gates for one run directory."""
    saved_meta, _ = _read_json_dict(run_dir / "run_meta.json")
    merged_meta = dict(saved_meta or {})
    merged_meta.update({k: v for k, v in meta.items() if v is not None})

    walk_bench_rc = merged_meta.get("walk_bench_rc")
    summary, summary_err = _read_json_dict(run_dir / "summary.json")
    probe, probe_err = _read_json_dict(run_dir / "probe.json")
    fps_cap = parse_fps_cap(run_dir / "settings.cfg", explicit_fps_cap=gates.fps_cap)
    req_vr = walk_bench._parse_requested_view_radius(run_dir / "settings.cfg")
    eff_vr = walk_bench._extract_effective_view_radius(probe)
    if eff_vr is None and isinstance(summary, dict) and _is_finite_number(summary.get("effective_view_radius")):
        eff_vr = int(summary["effective_view_radius"])
    vr_mismatch = bool(req_vr is not None and eff_vr is not None and eff_vr != req_vr)
    profile_line, zenith_ok = extract_profile_info(run_dir)
    metrics, raw_metrics, raw_ups, raw_fps = _extract_metrics(summary, probe, fps_cap)
    is_diag, qualifies_prod = _extract_non_prod_flags(summary, probe, merged_meta)

    art = RunArtifacts(
        summary=summary,
        summary_err=summary_err,
        probe=probe,
        probe_err=probe_err,
        metrics=metrics,
        raw_metrics=raw_metrics,
        raw_ups=raw_ups,
        raw_fps=raw_fps,
        raw_fps_cap=fps_cap,
        profile_line=profile_line,
        zenith_ok=zenith_ok,
        walk_bench_rc=walk_bench_rc,
        requested_view_radius=req_vr,
        effective_view_radius=eff_vr,
        diagnostic=is_diag,
        qualifies_production=qualifies_prod,
    )
    reasons = _check_run_gates(art, gates)
    valid = len(reasons) == 0
    return {
        "run_id": str(merged_meta.get("run_id") or run_dir.name),
        "index": int(merged_meta.get("index") or 0),
        "pair": int(merged_meta.get("pair") or 0),
        "side": str(merged_meta.get("side") or ""),
        "label": str(merged_meta.get("label") or merged_meta.get("side") or ""),
        "temp": str(merged_meta.get("temp") or "warm"),
        "cold": str(merged_meta.get("temp") or "warm") == "cold",
        "valid": valid,
        "diagnostic": is_diag,
        "qualifies_production": bool(valid and qualifies_prod),
        "status": ("VALID" if qualifies_prod else "DIAGNOSTIC") if valid else "INVALID",
        "invalid_reasons": reasons,
        "walk_bench_rc": walk_bench_rc,
        "profile_line": profile_line,
        "zenith_pack_ok": bool(zenith_ok is True),
        "requested_view_radius": req_vr,
        "effective_view_radius": eff_vr,
        "view_radius_mismatch": vr_mismatch,
        "cleared_caches": list(merged_meta.get("cleared_caches") or []),
        "metrics": metrics,
        "_raw_metrics": raw_metrics,
    }


def _side_stats(values: list[float]) -> tuple[dict[str, Any], float]:
    mn = min(values)
    mx = max(values)
    raw_med = float(statistics.median(values))
    return {
        "n": len(values),
        "median": round(raw_med, 3),
        "mean": round(statistics.fmean(values), 3),
        "min": round(mn, 3),
        "max": round(mx, 3),
        "range": round(mx - mn, 3),
        "values": [round(v, 3) for v in values],
    }, raw_med


def _compute_comparison(runs: list[dict[str, Any]]) -> tuple[dict[str, Any], dict[str, tuple[float, float]]]:
    runs_a = [r for r in runs if r["side"] == "A"]
    runs_b = [r for r in runs if r["side"] == "B"]
    comp: dict[str, Any] = {}
    raw_meds: dict[str, tuple[float, float]] = {}
    for key, unit, higher_is_better in COMPARED_METRICS:
        vals_a = [
            float((r.get("_raw_metrics") or r["metrics"])[key])
            for r in runs_a
            if _is_finite_number((r.get("_raw_metrics") or r["metrics"]).get(key))
        ]
        vals_b = [
            float((r.get("_raw_metrics") or r["metrics"])[key])
            for r in runs_b
            if _is_finite_number((r.get("_raw_metrics") or r["metrics"]).get(key))
        ]
        if not vals_a or not vals_b:
            continue
        st_a, raw_med_a = _side_stats(vals_a)
        st_b, raw_med_b = _side_stats(vals_b)
        raw_meds[key] = (raw_med_a, raw_med_b)
        delta = round(raw_med_b - raw_med_a, 3)
        pct_change = round(((raw_med_b - raw_med_a) / raw_med_a) * 100.0, 2) if raw_med_a != 0.0 else None
        mw_u: float | None = None
        mw_p: float | None = None
        if bench_vet is not None and hasattr(bench_vet, "mann_whitney_u_two_sided"):
            u_val, p_val = bench_vet.mann_whitney_u_two_sided(vals_a, vals_b)
            mw_u = round(float(u_val), 4)
            mw_p = round(float(p_val), 6)
        comp[key] = {
            "unit": unit,
            "higher_is_better": higher_is_better,
            "a": st_a,
            "b": st_b,
            "delta": delta,
            "pct_change": pct_change,
            "mann_whitney_u": mw_u,
            "p_value": mw_p,
        }
    return comp, raw_meds


def evaluate_set(
    runs: list[dict[str, Any]],
    *,
    schedule: list[str],
    gates: GateConfig,
    metadata: dict[str, Any] | None = None,
    extra_reasons: list[str] | None = None,
) -> dict[str, Any]:
    """Evaluate the whole AB/BA/AB set; ANY invalid or missing run voids the entire set."""
    meta = metadata or {}
    invalid_reasons: list[str] = list(extra_reasons or [])
    invalid_runs: list[str] = []

    if not schedule:
        invalid_reasons.append("EMPTY_SCHEDULE")
    elif len(schedule) % 2 != 0 or schedule != build_schedule(len(schedule) // 2):
        expected = build_schedule(len(schedule) // 2) if len(schedule) >= 2 and len(schedule) % 2 == 0 else None
        detail = (
            f"got {schedule}, expected {expected}"
            if expected is not None
            else f"got {schedule} (must be non-empty even-length alternating AB/BA pairs)"
        )
        invalid_reasons.append(f"INVALID_SCHEDULE ({detail})")

    actual_sides = [r.get("side", "") for r in runs]
    if schedule and len(runs) != len(schedule):
        invalid_reasons.append(f"INCOMPLETE_SET (got {len(runs)} runs, expected {len(schedule)} for {schedule_code(schedule)})")
    elif schedule and actual_sides != schedule:
        invalid_reasons.append(f"SCHEDULE_MISMATCH (got {actual_sides}, expected {schedule})")

    for r in runs:
        if not r.get("valid"):
            rid = r.get("run_id", "?")
            invalid_runs.append(rid)
            for reason in r.get("invalid_reasons") or ["UNKNOWN_INVALID"]:
                invalid_reasons.append(f"{rid} (side {r.get('side', '?')}): {reason}")

    if schedule and (not any(r.get("side") == "A" for r in runs) or not any(r.get("side") == "B" for r in runs)):
        invalid_reasons.append("MISSING_SIDE (both A and B runs are required)")

    meta_diag, meta_prod = _extract_non_prod_flags(None, None, meta)
    set_is_diag = meta_diag or any(bool(r.get("diagnostic")) for r in runs)
    set_valid = len(invalid_reasons) == 0
    set_qualifies_prod = bool(set_valid and meta_prod and all(bool(r.get("qualifies_production", True)) for r in runs))
    comparison: dict[str, Any] | None = None
    goal_info: dict[str, Any] | None = None

    if not set_valid:
        status = "INVALID"
        exit_code = EXIT_INVALID
    else:
        comparison, raw_meds = _compute_comparison(runs)
        if gates.goal_p99 is not None:
            p99_entry = comparison.get("frame_p99")
            p99_raw = raw_meds.get("frame_p99")
            if p99_entry is None or p99_raw is None:
                set_valid = False
                set_qualifies_prod = False
                status = "INVALID"
                exit_code = EXIT_INVALID
                invalid_reasons.append("MISSING_FRAME_P99_FOR_GOAL")
                comparison = None
            else:
                a_raw_med, b_raw_med = p99_raw
                met = b_raw_med <= gates.goal_p99
                production_pass = bool(met and set_qualifies_prod)
                goal_info = {
                    "metric": "frame_p99",
                    "target_ms": gates.goal_p99,
                    "a_median_ms": round(a_raw_med, 3),
                    "b_median_ms": round(b_raw_med, 3),
                    "a_median_raw_ms": a_raw_med,
                    "b_median_raw_ms": b_raw_med,
                    "met": met,
                    "qualifies_production": set_qualifies_prod,
                    "production_pass": production_pass,
                }
                if not set_qualifies_prod:
                    status = "DIAGNOSTIC"
                    exit_code = EXIT_FAIL
                else:
                    status = "PASS" if met else "FAIL"
                    exit_code = EXIT_PASS if met else EXIT_FAIL
        else:
            status = "VALID" if set_qualifies_prod else "DIAGNOSTIC"
            exit_code = EXIT_PASS

    out_runs = [{k: v for k, v in r.items() if k != "_raw_metrics"} for r in runs]
    return {
        "schema_version": 1,
        "status": status,
        "valid": set_valid,
        "diagnostic": set_is_diag,
        "qualifies_production": set_qualifies_prod,
        "exit_code": exit_code,
        "schedule": list(schedule),
        "schedule_code": schedule_code(schedule),
        "pairs": len(schedule) // 2,
        "temp": str(meta.get("temp") or (out_runs[0]["temp"] if out_runs else "warm")),
        "sides": meta.get("sides") or {},
        "config": meta.get("config") or {},
        "gates": dataclasses.asdict(gates),
        "invalid_runs": invalid_runs,
        "invalid_reasons": invalid_reasons,
        "runs": out_runs,
        "comparison": comparison,
        "goal": goal_info,
    }


# --- Formatting & persistence ------------------------------------------------------------------------------

def _fmt_num(val: Any, fmt: str = ".2f") -> str:
    return format(float(val), fmt) if _is_finite_number(val) else "-"


def format_markdown(summary: dict[str, Any]) -> str:
    """Render paired_summary.md with per-run validity, [profile] lines, and A-vs-B comparison."""
    cfg = summary.get("config") or {}
    view = cfg.get("view", "window")
    res = VIEW_RESOLUTIONS.get(view, "")
    view_str = f"{view} ({res})" if res else view
    lines = [
        f"# Paired Walk Benchmark ({summary.get('schedule_code', '')})",
        "",
        f"- **Status:** `{summary['status']}` (`valid={summary['valid']}`, exit `{summary['exit_code']}`)",
        f"- **Order:** `{summary.get('schedule_code', '')}` ({len(summary.get('runs') or [])} runs, A = switch-off baseline)",
        f"- **Temperature:** `{summary.get('temp', 'warm')}`",
        f"- **Route / View / Driver:** `{cfg.get('route', '-')}` / `{view_str}` / `{cfg.get('driver') or 'default'}`",
    ]
    profiles = sorted({r["profile_line"] for r in summary.get("runs") or [] if r.get("profile_line")})
    if profiles:
        for pl in profiles:
            lines.append(f"- **Profile:** `{pl}`")
    else:
        lines.append("- **Profile:** *(none captured)*")

    if not summary["valid"]:
        lines += ["", "## Set Rejected (INVALID)", ""]
        for reason in summary.get("invalid_reasons") or []:
            lines.append(f"- {reason}")

    lines += [
        "",
        "## Per-Run Results",
        "",
        "| Run | Side | Temp | Status | UPS | FPS (cap) | Frame p50 | Frame p99 | Frame max | Main p99 | RenderWait p99 | Stalls 100-300 / >300 | >16.7ms | Reasons |",
        "| --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |",
    ]
    for r in summary.get("runs") or []:
        m = r.get("metrics") or {}
        cap_s = f"{float(m['fps_cap']):.0f}" if _is_finite_number(m.get("fps_cap")) and float(m["fps_cap"]) > 0 else "uncapped"
        fps_cell = f"{_fmt_num(m.get('fps'))} ({cap_s})"
        stalls_cell = f"{m.get('stalls_100_300', 0)} / {m.get('stalls_over_300', 0)}"
        reason_cell = "; ".join(r.get("invalid_reasons") or []) or "-"
        lines.append(
            f"| {r['run_id']} | {r['side']} ({r['label']}) | {r['temp']} | {r['status']} | "
            f"{_fmt_num(m.get('ups'))} | {fps_cell} | {_fmt_num(m.get('frame_p50'))} | "
            f"{_fmt_num(m.get('frame_p99'))} | {_fmt_num(m.get('frame_max'))} | "
            f"{_fmt_num(m.get('main_p99'))} | {_fmt_num(m.get('render_wait_p99'))} | "
            f"{stalls_cell} | {m.get('over_16_7', 0)} | {reason_cell} |"
        )

    comp = summary.get("comparison")
    if summary["valid"] and isinstance(comp, dict):
        lines += [
            "",
            "## Comparison (B candidate vs A switch-off baseline)",
            "",
            "| Metric | A median (min..max) | B median (min..max) | Delta (B - A) | % Change | MW-U p |",
            "| --- | ---: | ---: | ---: | ---: | ---: |",
        ]
        for key, _unit, _hib in COMPARED_METRICS:
            entry = comp.get(key)
            if not entry:
                continue
            sa, sb = entry["a"], entry["b"]
            pct_s = f"{entry['pct_change']:+.2f}%" if entry["pct_change"] is not None else "-"
            p_s = f"{entry['p_value']:.4f}" if entry["p_value"] is not None else "-"
            lines.append(
                f"| {key} | {sa['median']:.2f} ({sa['min']:.2f}..{sa['max']:.2f}) | "
                f"{sb['median']:.2f} ({sb['min']:.2f}..{sb['max']:.2f}) | "
                f"{entry['delta']:+.2f} | {pct_s} | {p_s} |"
            )
        goal = summary.get("goal")
        if goal:
            if not goal.get("qualifies_production", True):
                verdict = "DIAGNOSTIC (non-production; does not qualify as PASS)"
            else:
                verdict = "MET" if goal["met"] else "MISSED"
            lines += [
                "",
                f"**Goal (`--goal-p99`):** candidate B median `frame_p99` = `{goal['b_median_ms']:.2f} ms` "
                f"vs target `<= {goal['target_ms']:.2f} ms` (A baseline `{goal['a_median_ms']:.2f} ms`) -> **{verdict}**.",
            ]
    else:
        lines += [
            "",
            "> Comparison suppressed: at least one run failed validity gates, so the entire paired set is **INVALID**.",
        ]
    return "\n".join(lines) + "\n"


def write_summary_files(out_dir: pathlib.Path, summary: dict[str, Any]) -> None:
    """Write paired_summary.json and paired_summary.md into out_dir."""
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "paired_summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    (out_dir / "paired_summary.md").write_text(format_markdown(summary), encoding="utf-8")


# --- Execution & re-summarization --------------------------------------------------------------------------

def _norm_abs_key(path: str | pathlib.Path) -> str:
    return os.path.normcase(os.path.abspath(os.fspath(path)))


def _norm_real_key(path: str | pathlib.Path) -> str:
    return os.path.normcase(os.path.realpath(os.path.abspath(os.fspath(path))))


def _is_same_or_under(child_key: str, parent_key: str) -> bool:
    try:
        return os.path.commonpath([child_key, parent_key]) == parent_key
    except ValueError:
        return False


def _is_strictly_under(child_key: str, parent_key: str) -> bool:
    return child_key != parent_key and _is_same_or_under(child_key, parent_key)


def _is_filesystem_root(path: str | pathlib.Path) -> bool:
    abs_p = os.path.abspath(os.fspath(path))
    return os.path.dirname(abs_p) == abs_p


def _has_git_ancestor(path: str | pathlib.Path) -> bool:
    cur = pathlib.Path(os.path.abspath(os.fspath(path)))
    for candidate in (cur, *cur.parents):
        try:
            if (candidate / ".git").exists():
                return True
        except OSError:
            continue
    return False


def _default_protected_paths(args: argparse.Namespace | None = None) -> list[pathlib.Path]:
    paths: list[pathlib.Path] = [ROOT]
    try:
        main_co = test_profile.main_checkout(ROOT)
        if main_co:
            paths.append(pathlib.Path(main_co))
    except Exception:
        pass
    if args is not None:
        for attr in ("worktree", "a_worktree", "b_worktree", "server_root", "a_server_root", "b_server_root", "out"):
            val = getattr(args, attr, "")
            if isinstance(val, str) and val.strip():
                paths.append(pathlib.Path(val))
        for attr in ("exe", "a_exe", "b_exe", "save"):
            val = getattr(args, attr, "")
            if isinstance(val, str) and val.strip():
                paths.append(pathlib.Path(val).parent)
    return paths


def _check_not_user_cache_or_home(key: str, label: str) -> None:
    temp_real = _norm_real_key(tempfile.gettempdir())
    home_str = str(pathlib.Path.home())
    exact_forbidden: list[tuple[str, str]] = [
        ("home directory", _norm_real_key(home_str)),
        ("temp directory root", temp_real),
    ]
    inside_forbidden: list[tuple[str, str]] = [
        ("user .cache directory", _norm_real_key(pathlib.Path(home_str) / ".cache")),
    ]
    for env_name, exact_only in (
        ("USERPROFILE", True),
        ("TEMP", True),
        ("TMP", True),
        ("APPDATA", False),
        ("XDG_CACHE_HOME", False),
    ):
        val = os.environ.get(env_name, "").strip()
        if not val:
            continue
        env_key = _norm_real_key(val)
        if exact_only:
            exact_forbidden.append((f"{env_name} directory", env_key))
        else:
            inside_forbidden.append((f"{env_name} directory", env_key))

    for desc, fkey in exact_forbidden:
        if key == fkey or _is_strictly_under(fkey, key):
            raise ValueError(f"refusing cold cache {label}: overlaps {desc}")
    for desc, fkey in inside_forbidden:
        if _is_same_or_under(key, fkey) or _is_strictly_under(fkey, key):
            raise ValueError(f"refusing cold cache {label}: inside or overlaps {desc}")

    local_app = os.environ.get("LOCALAPPDATA", "").strip()
    if local_app:
        local_key = _norm_real_key(local_app)
        if key == local_key or _is_strictly_under(local_key, key):
            raise ValueError(f"refusing cold cache {label}: overlaps LOCALAPPDATA")
        # Allow disposable fixtures strictly inside %TEMP% even though %TEMP% usually lives under %LOCALAPPDATA%.
        if _is_same_or_under(key, local_key) and not _is_strictly_under(key, temp_real):
            raise ValueError(f"refusing cold cache {label}: inside LOCALAPPDATA outside TEMP")


def _check_not_protected_keys(
    keys: tuple[str, str],
    label: str,
    cwd_key: str,
    cwd_real_key: str,
    protected_keys: list[tuple[str, str]],
) -> None:
    abs_key, real_key = keys
    for k in (abs_key, real_key):
        if _is_same_or_under(cwd_key, k) or _is_same_or_under(cwd_real_key, k):
            raise ValueError(f"refusing cold cache {label}: is CWD or an ancestor of CWD")
        for p_abs, p_real in protected_keys:
            if _is_same_or_under(k, p_abs) or _is_same_or_under(p_abs, k):
                raise ValueError(f"refusing cold cache {label}: overlaps protected checkout/worktree path")
            if _is_same_or_under(k, p_real) or _is_same_or_under(p_real, k):
                raise ValueError(f"refusing cold cache {label}: overlaps protected checkout/worktree path")
        _check_not_user_cache_or_home(k, label)


def validate_cold_cache_root(
    cache_root: str | pathlib.Path | None,
    *,
    protected_paths: list[pathlib.Path] | None = None,
    cwd: pathlib.Path | None = None,
) -> pathlib.Path:
    """Validate the explicitly disposable harness cache root before any cold-cache target check."""
    if not isinstance(cache_root, (str, pathlib.Path)):
        raise ValueError("cold cache root must be provided via --cold-cache-root")
    raw_root = os.fspath(cache_root)
    if not raw_root or not raw_root.strip() or "\x00" in raw_root:
        raise ValueError("cold cache root must not be blank or contain NUL bytes")
    if raw_root.strip() in (".", "..") or not os.path.isabs(raw_root):
        raise ValueError(f"cold cache root must be an absolute path (got {raw_root!r})")

    abs_root_str = os.path.abspath(raw_root)
    if _is_filesystem_root(abs_root_str):
        raise ValueError(f"refusing cold cache root {raw_root!r}: filesystem root")
    root_path = pathlib.Path(abs_root_str)
    if safe_delete.is_link(root_path):
        raise ValueError(f"refusing cold cache root {raw_root!r}: must not be a symlink or junction")
    real_root_str = os.path.realpath(abs_root_str)
    if _is_filesystem_root(real_root_str):
        raise ValueError(f"refusing cold cache root {raw_root!r}: resolves to filesystem root")

    cwd_dir = pathlib.Path(cwd) if cwd is not None else pathlib.Path.cwd()
    cwd_key = _norm_abs_key(cwd_dir)
    cwd_real_key = _norm_real_key(cwd_dir)
    prot_list = protected_paths if protected_paths is not None else _default_protected_paths()
    prot_keys = [(_norm_abs_key(p), _norm_real_key(p)) for p in prot_list]

    abs_key = _norm_abs_key(abs_root_str)
    real_key = _norm_real_key(real_root_str)
    _check_not_protected_keys((abs_key, real_key), f"root {raw_root!r}", cwd_key, cwd_real_key, prot_keys)
    if _has_git_ancestor(abs_root_str) or _has_git_ancestor(real_root_str):
        raise ValueError(f"refusing cold cache root {raw_root!r}: inside a git repository")
    return root_path


def _find_git_descendant(path: pathlib.Path) -> str | None:
    """Return the first descendant `.git` directory or worktree `.git` file inside `path` without following links."""
    if not path.exists() or safe_delete.is_link(path) or not path.is_dir():
        return None

    def _on_walk_err(exc: OSError) -> None:
        raise ValueError(f"refusing cold cache dir {str(path)!r}: unreadable descendant ({exc})")

    for root, dirs, files in os.walk(os.fspath(path), topdown=True, followlinks=False, onerror=_on_walk_err):
        for name in dirs:
            if name.lower() == ".git":
                return os.path.join(root, name)
        for name in files:
            if name.lower() == ".git":
                return os.path.join(root, name)
        dirs[:] = [d for d in dirs if not safe_delete.is_link(os.path.join(root, d))]
    return None


def _has_link_ancestor_below(root_path: pathlib.Path, target_path: pathlib.Path) -> bool:
    """Return True if any ancestor directory strictly between root_path and target_path is a link/junction."""
    rel_parts = target_path.relative_to(root_path).parts
    cur = root_path
    for part in rel_parts[:-1]:
        cur = cur / part
        if safe_delete.is_link(cur):
            return True
    return False


def validate_cold_cache_dirs(
    cache_dirs: list[str],
    *,
    cache_root: str | pathlib.Path | None,
    protected_paths: list[pathlib.Path] | None = None,
    cwd: pathlib.Path | None = None,
) -> list[pathlib.Path]:
    """Validate the ENTIRE cold-cache target list before any filesystem mutation occurs."""
    if not isinstance(cache_dirs, (list, tuple)) or not cache_dirs:
        raise ValueError("at least one --cold-cache-dir inside --cold-cache-root is required for --temp cold")

    cwd_dir = pathlib.Path(cwd) if cwd is not None else pathlib.Path.cwd()
    cwd_key = _norm_abs_key(cwd_dir)
    cwd_real_key = _norm_real_key(cwd_dir)
    prot_list = protected_paths if protected_paths is not None else _default_protected_paths()
    prot_keys = [(_norm_abs_key(p), _norm_real_key(p)) for p in prot_list]

    root_path = validate_cold_cache_root(cache_root, protected_paths=prot_list, cwd=cwd_dir)
    root_abs_key = _norm_abs_key(root_path)
    root_real_key = _norm_real_key(root_path)

    validated: list[pathlib.Path] = []
    for raw in cache_dirs:
        if not isinstance(raw, str) or not raw.strip() or "\x00" in raw:
            raise ValueError(f"refusing cold cache dir {raw!r}: blank, whitespace, or invalid path")
        if raw.strip() in (".", "..") or not os.path.isabs(raw):
            raise ValueError(f"refusing cold cache dir {raw!r}: must be an absolute path inside --cold-cache-root")

        abs_str = os.path.abspath(raw)
        if _is_filesystem_root(abs_str):
            raise ValueError(f"refusing cold cache dir {raw!r}: filesystem root")
        target = pathlib.Path(abs_str)
        target_abs_key = _norm_abs_key(target)
        if not _is_strictly_under(target_abs_key, root_abs_key):
            raise ValueError(
                f"refusing cold cache dir {raw!r}: must be a strict subdirectory inside disposable cache root"
            )
        # Relativize using the validated root path (preserving drive/case on Windows).
        if _has_link_ancestor_below(root_path, pathlib.Path(str(root_path)) / os.path.relpath(abs_str, str(root_path))):
            raise ValueError(f"refusing cold cache dir {raw!r}: traverses a symlink or junction parent")

        target_real_str = os.path.realpath(abs_str)
        if _is_filesystem_root(target_real_str):
            raise ValueError(f"refusing cold cache dir {raw!r}: resolves to filesystem root")
        target_real_key = _norm_real_key(target_real_str)
        if not _is_strictly_under(target_real_key, root_real_key):
            raise ValueError(
                f"refusing cold cache dir {raw!r}: resolves outside disposable cache root (link/junction escape)"
            )
        _check_not_protected_keys(
            (target_abs_key, target_real_key),
            repr(raw),
            cwd_key,
            cwd_real_key,
            prot_keys,
        )
        if _has_git_ancestor(abs_str) or _has_git_ancestor(target_real_str):
            raise ValueError(f"refusing cold cache dir {raw!r}: inside a git repository")
        nested_git = _find_git_descendant(target)
        if nested_git is not None:
            raise ValueError(f"refusing cold cache dir {raw!r}: contains nested git repository metadata ({nested_git!r})")
        if target.exists() and not safe_delete.is_link(target) and not target.is_dir():
            raise ValueError(f"refusing cold cache dir {raw!r}: target is a file, not a directory")
        validated.append(target)
    return validated


def clear_cold_caches(
    cache_dirs: list[str],
    *,
    cache_root: str | pathlib.Path | None = None,
    protected_paths: list[pathlib.Path] | None = None,
    cwd: pathlib.Path | None = None,
    deleter: Callable[[pathlib.Path], Any] | None = None,
) -> list[str]:
    """Validate ALL targets first, then delete and recreate disposable cache dirs safely (junction-safe)."""
    targets = validate_cold_cache_dirs(
        cache_dirs,
        cache_root=cache_root,
        protected_paths=protected_paths,
        cwd=cwd,
    )
    remove_fn = deleter if deleter is not None else safe_delete.remove_tree
    cleared: list[str] = []
    for p in targets:
        if p.exists() or safe_delete.is_link(p):
            remove_fn(p)
        p.mkdir(parents=True, exist_ok=True)
        cleared.append(p.name)
    return cleared


def _build_manifest(args: argparse.Namespace, plan: list[RunSpec], gates: GateConfig) -> dict[str, Any]:
    return {
        "schema_version": 1,
        "schedule": [r.side for r in plan],
        "schedule_code": schedule_code([r.side for r in plan]),
        "pairs": args.pairs,
        "temp": args.temp,
        "cold": args.temp == "cold",
        "cold_cache_dirs": [pathlib.Path(d).name for d in args.cold_cache_dir],
        "sides": {
            "A": {
                k: v for k, v in side_config(args, "A").items()
                if k in ("side", "label", "role", "worktree_name", "exe_name", "client_args", "side_client_args",
                         "settings", "side_settings", "engine_args", "side_engine_args")
            },
            "B": {
                k: v for k, v in side_config(args, "B").items()
                if k in ("side", "label", "role", "worktree_name", "exe_name", "client_args", "side_client_args",
                         "settings", "side_settings", "engine_args", "side_engine_args")
            },
        },
        "config": {
            "route": args.route,
            "at": args.at,
            "surface": args.surface,
            "view": args.view,
            "resolution": VIEW_RESOLUTIONS.get(args.view, ""),
            "camera": args.camera,
            "render_thread": args.render_thread,
            "driver": args.driver,
            "hold60": args.hold60,
            "ports": args.ports,
            "save_name": pathlib.Path(args.save).name if args.save else "",
            "warmup": args.warmup,
            "profile": args.effective_profile,
            "mock": bool(args.mock),
            "headless": bool(args.headless),
            "diagnostic": bool(args.diagnostic),
            "lock_hold": args.lock_hold if args.lock else "",
        },
        "gates": dataclasses.asdict(gates),
        "runs": [
            {"run_id": r.run_id, "index": r.index, "pair": r.pair, "side": r.side, "label": r.label, "temp": r.temp}
            for r in plan
        ],
    }


def format_dry_run(args: argparse.Namespace, plan: list[RunSpec], gates: GateConfig) -> str:
    """Format the full --dry-run plan showing schedule, gates, and exact walk_bench.py commands."""
    sched = [r.side for r in plan]
    res = VIEW_RESOLUTIONS.get(args.view, "")
    lines = [
        f"paired_walk dry-run: {schedule_code(sched)} ({len(plan)} runs, pairs={args.pairs})",
        f"  temp: {args.temp}  route: {args.route}  at: {args.at}  view: {args.view} ({res})  profile: {args.effective_profile}",
        f"  ports: {args.ports}  driver: {args.driver or 'default'}  render-thread: {args.render_thread}  hold60: {args.hold60}",
        f"  gates: min_ups={gates.min_ups}, fps_cap={gates.fps_cap if gates.fps_cap is not None else 'settings.cfg (default 60)'}, "
        f"min_fps_ratio={gates.min_fps_ratio}, goal_p99={gates.goal_p99}, allow_no_zenith_pack={gates.allow_no_zenith_pack}",
    ]
    if args.lock:
        lines.append(f"  lock: {args.lock} (hold={args.lock_hold})")
    if args.temp == "cold":
        lines.append(f"  cold cache dirs cleared per run: {args.cold_cache_dir or ['(none specified)']}")
    for side in ("A", "B"):
        sc = side_config(args, side)
        lines.append(
            f"  side {side} ({sc['label']}, {sc['role']}): "
            f"client_args={sc['client_args']} settings={sc['settings']}"
        )
    lines.append("commands:")
    for r in plan:
        lines.append(f"  [{r.index}/{len(plan)}] {r.run_id} ({r.side}={r.label}, {r.temp}): {walk_bench.format_cmd_line(r.cmd)}")
    return "\n".join(lines)


def _validate_manifest_structure(manifest: dict[str, Any]) -> list[str]:
    reasons: list[str] = []
    raw_runs = manifest.get("runs")
    if raw_runs is not None:
        if not isinstance(raw_runs, list) or not all(isinstance(r, dict) and r.get("run_id") and r.get("side") for r in raw_runs):
            reasons.append("CORRUPT_MANIFEST (manifest 'runs' must be a list of run objects with run_id and side)")
    raw_sched = manifest.get("schedule")
    if raw_sched is not None:
        if not isinstance(raw_sched, list) or not all(isinstance(s, str) for s in raw_sched):
            reasons.append("CORRUPT_MANIFEST (manifest 'schedule' must be a list of side strings)")
    return reasons


def _discover_runs(out_dir: pathlib.Path, manifest: dict[str, Any] | None) -> tuple[list[dict[str, Any]], list[str]]:
    if manifest and isinstance(manifest.get("runs"), list) and manifest["runs"]:
        if all(isinstance(r, dict) and r.get("run_id") and r.get("side") for r in manifest["runs"]):
            specs = list(manifest["runs"])
            raw_sched = manifest.get("schedule")
            if isinstance(raw_sched, list) and all(isinstance(s, str) for s in raw_sched):
                sched = list(raw_sched)
            else:
                sched = [str(s["side"]) for s in specs]
            return specs, sched
    found: list[tuple[int, str, pathlib.Path]] = []
    if out_dir.is_dir():
        for child in out_dir.iterdir():
            if not child.is_dir():
                continue
            m = RUN_DIR_RE.match(child.name)
            if m:
                found.append((int(m.group(1)), m.group(2), child))
    found.sort(key=lambda item: item[0])
    specs = [
        {"run_id": child.name, "index": idx, "pair": (pos // 2) + 1, "side": side, "label": side, "temp": "warm"}
        for pos, (idx, side, child) in enumerate(found)
    ]
    return specs, [s["side"] for s in specs]


def summarize_dir(out_dir: pathlib.Path, args: argparse.Namespace) -> dict[str, Any]:
    """Re-evaluate an existing paired benchmark directory and rewrite paired_summary.{json,md}."""
    out_dir = out_dir.resolve()
    if not out_dir.is_dir():
        gates = resolve_gates(args)
        return evaluate_set(
            [],
            schedule=[],
            gates=gates,
            extra_reasons=[f"MISSING_DIRECTORY (paired output directory does not exist: {out_dir.name})"],
        )
    manifest, manifest_err = _read_json_dict(out_dir / "paired_manifest.json")
    extra_reasons: list[str] = []
    if manifest_err is not None and manifest_err != "missing":
        extra_reasons.append(f"CORRUPT_MANIFEST ({manifest_err})")
    elif manifest is not None:
        extra_reasons.extend(_validate_manifest_structure(manifest))
    gates = resolve_gates(args, manifest)
    run_specs, schedule = _discover_runs(out_dir, manifest)
    runs = [evaluate_run(out_dir / spec["run_id"], spec, gates) for spec in run_specs]
    summary = evaluate_set(runs, schedule=schedule, gates=gates, metadata=manifest, extra_reasons=extra_reasons)
    write_summary_files(out_dir, summary)
    return summary


def _run_walk_bench_subprocess(cmd: list[str], out_dir: pathlib.Path) -> int:
    """Run walk_bench.py hidden on Windows (CREATE_NO_WINDOW) and capture output to walk_bench.out."""
    log_path = out_dir / "walk_bench.out"
    kwargs: dict[str, Any] = {
        "cwd": str(ROOT),
        "stdin": subprocess.DEVNULL,
        "stderr": subprocess.STDOUT,
        "check": False,
    }
    flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    if flags:
        kwargs["creationflags"] = flags
    with log_path.open("w", encoding="utf-8", errors="replace") as log_f:
        kwargs["stdout"] = log_f
        proc = subprocess.run(cmd, **kwargs)
    return int(proc.returncode)


def run_paired(
    args: argparse.Namespace,
    *,
    runner: Callable[[list[str]], Any] | None = None,
) -> dict[str, Any]:
    """Execute a paired AB/BA/AB walk benchmark set, write summaries, and return the summary dict."""
    gates = resolve_gates(args)
    out_dir = (
        pathlib.Path(args.out).resolve()
        if args.out
        else (test_profile.main_checkout(ROOT) / "art-src" / "bench" / "paired" / time.strftime("%Y%m%d-%H%M%S")).resolve()
    )
    if args.temp == "cold":
        if not getattr(args, "allow_cold_cache", False):
            raise ValueError(
                "--temp cold is disabled by default; pass --allow-cold-cache with an explicit disposable "
                "--cold-cache-root and --cold-cache-dir inside it"
            )
        validate_cold_cache_dirs(
            args.cold_cache_dir,
            cache_root=getattr(args, "cold_cache_root", ""),
            protected_paths=_default_protected_paths(args),
        )

    plan = build_plan(args, out_dir)
    if args.dry_run:
        print(format_dry_run(args, plan, gates), flush=True)
        return {"status": "DRY_RUN", "valid": True, "exit_code": EXIT_PASS, "schedule": [r.side for r in plan], "plan": plan}

    out_dir.mkdir(parents=True, exist_ok=True)
    manifest = _build_manifest(args, plan, gates)
    (out_dir / "paired_manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

    lock = None
    if args.lock and args.lock_hold == "set":
        import belt_view_check as bvc  # noqa: E402
        lock = bvc.Lock(args.lock, f"paired_walk {out_dir.name}")
        lock.acquire()

    runs: list[dict[str, Any]] = []
    try:
        for spec in plan:
            cleared: list[str] = []
            if spec.temp == "cold" and args.cold_cache_dir:
                cleared = clear_cold_caches(
                    args.cold_cache_dir,
                    cache_root=args.cold_cache_root,
                    protected_paths=_default_protected_paths(args),
                )
            spec.out_dir.mkdir(parents=True, exist_ok=True)
            print(
                f"[{spec.index}/{len(plan)}] {spec.run_id} (side {spec.side}={spec.label}, {spec.temp}) starting...",
                flush=True,
            )
            if runner is not None:
                proc = runner(spec.cmd)
                rc = int(getattr(proc, "returncode", proc))
            else:
                rc = _run_walk_bench_subprocess(spec.cmd, spec.out_dir)
            run_meta = {
                "run_id": spec.run_id,
                "index": spec.index,
                "pair": spec.pair,
                "side": spec.side,
                "label": spec.label,
                "temp": spec.temp,
                "cold": spec.temp == "cold",
                "walk_bench_rc": rc,
                "cleared_caches": cleared,
            }
            (spec.out_dir / "run_meta.json").write_text(json.dumps(run_meta, indent=2) + "\n", encoding="utf-8")
            rec = evaluate_run(spec.out_dir, run_meta, gates)
            runs.append(rec)
            m = rec["metrics"]
            print(
                f"[{spec.index}/{len(plan)}] {spec.run_id}: {rec['status']} "
                f"(ups={_fmt_num(m.get('ups'))}, fps={_fmt_num(m.get('fps'))}/{_fmt_num(m.get('fps_cap'), '.0f')}, "
                f"p99={_fmt_num(m.get('frame_p99'))} ms"
                + (f"; {'; '.join(rec['invalid_reasons'])}" if rec["invalid_reasons"] else "")
                + ")",
                flush=True,
            )
            if runner is None and rc != 0:
                tail = walk_bench.log_tail([spec.out_dir / "walk_bench.out"], lines=5)
                for line in tail:
                    print(f"    walk_bench.out: {line}", flush=True)
            if args.fail_fast and not rec["valid"]:
                print(f"fail-fast: stopping paired set after invalid run {spec.run_id}", flush=True)
                break
    finally:
        if lock is not None:
            lock.release()

    summary = evaluate_set(runs, schedule=[r.side for r in plan], gates=gates, metadata=manifest)
    write_summary_files(out_dir, summary)
    return summary


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if args.summarize:
        summary = summarize_dir(pathlib.Path(args.summarize), args)
    else:
        summary = run_paired(args)
        if summary.get("status") == "DRY_RUN":
            return EXIT_PASS
    if args.json:
        print(json.dumps(summary, indent=2), flush=True)
    else:
        print(format_markdown(summary), flush=True)
    return int(summary["exit_code"])


if __name__ == "__main__":
    sys.exit(main())
