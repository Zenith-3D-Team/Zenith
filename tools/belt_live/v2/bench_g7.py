#!/usr/bin/env python3
"""G7 benchmark runner: measures today's belt drawing cost (standing and walking) via walk_bench.py.

Wraps tools/bench/walk_bench.py without editing it, adding:
- Pre-run owner window check (aborts if any Godot/Factorio/Zenith window with MainWindowHandle != 0 is open)
- Isolated model folder (hardlink/copy of Zenith.zip only) and isolated save copy
- RCON game.tick polling during each run for UPS validity verification
- zenith-main-try.cmd's client switches + --probe-fine
- Optional diagnostic passes (--diag) for post-warmup belt_path_probe / item-bench / drawn-census counts
"""
from __future__ import annotations

import argparse
import json
import os
import pathlib
import shutil
import subprocess
import sys
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tools" / "bench"))

import belt_view_check as bvc  # noqa: E402
import rcon  # noqa: E402
import test_profile  # noqa: E402
import walk_bench as wb  # noqa: E402

MAIN_TRY_SWITCHES = [
    "--turret-ranges=off",
    "--belt-clock-margin=smooth",
    "--belt-draw-lattice-tail=off",
    "--belt-verify-predict",
    "--belt-verify-loader",
    "--belt-verify-keep",
    "--bridge-bs=sched=on,sched_send=on,sched_loader=on,sched_noread=on",
]
PORTS_DEFAULT = "38160,38161,38162"
UPS_MIN = wb.UPS_HELD
SLOW_FRAME = 1.25
SLOW_SHARE_MAX = 1.0


def check_no_owner_window() -> list[dict]:
    """Return any open Godot/Factorio/Zenith processes with MainWindowHandle != 0."""
    cmd = (
        "Get-Process -Name '*godot*','*factorio*','*zenith*' -ErrorAction SilentlyContinue | "
        "Where-Object { $_.MainWindowHandle -ne 0 } | "
        "Select-Object Id,ProcessName,MainWindowHandle,MainWindowTitle | ConvertTo-Json -Compress"
    )
    res = subprocess.run(["powershell", "-NoProfile", "-Command", cmd], capture_output=True, text=True)
    raw = res.stdout.strip()
    if not raw:
        return []
    data = json.loads(raw)
    return data if isinstance(data, list) else [data]


def ensure_isolated_inputs(main_repo: pathlib.Path, g7_dir: pathlib.Path) -> tuple[pathlib.Path, pathlib.Path]:
    """Ensure isolated Zenith Test Nauvis.zip copy and Zenith.zip-only models dir under g7_dir."""
    g7_dir.mkdir(parents=True, exist_ok=True)
    save_src = main_repo / "server" / "saves" / "Zenith Test Nauvis.zip"
    save_dst = g7_dir / "Zenith Test Nauvis.zip"
    if not save_dst.exists() and save_src.exists():
        shutil.copyfile(save_src, save_dst)
    if not save_dst.exists():
        raise SystemExit(f"missing save copy at {save_dst} (source {save_src})")

    models_dir = g7_dir / "models"
    models_dir.mkdir(parents=True, exist_ok=True)
    zenith_src = main_repo / "models" / "Zenith.zip"
    zenith_dst = models_dir / "Zenith.zip"
    if not zenith_dst.exists() and zenith_src.exists():
        try:
            os.link(zenith_src, zenith_dst)
        except OSError:
            shutil.copyfile(zenith_src, zenith_dst)
    if not zenith_dst.exists():
        raise SystemExit(f"missing Zenith.zip at {zenith_dst}")
    return save_dst, models_dir


class RconTickPoller:
    """Polls game.tick over RCON while walk_bench runs, writing JSONL rows."""

    def __init__(self, server_root: pathlib.Path, rcon_port: int, out_jsonl: pathlib.Path, every: float = 2.0):
        self.server_root = server_root
        self.rcon_port = rcon_port
        self.out_jsonl = out_jsonl
        self.every = every
        self._stop = threading.Event()
        self.rows: list[dict] = []
        self._thread = threading.Thread(target=self._run, daemon=True)

    def start(self) -> "RconTickPoller":
        self._thread.start()
        return self

    def stop(self) -> list[dict]:
        self._stop.set()
        self._thread.join(timeout=10.0)
        return self.rows

    def _run(self) -> None:
        pw_file = self.server_root / "server" / "data" / "rcon-password.txt"
        while not self._stop.is_set():
            if pw_file.exists():
                break
            self._stop.wait(0.5)
        n = 0
        with open(self.out_jsonl, "w", encoding="utf-8") as f:
            while not self._stop.wait(self.every):
                tick = None
                status = None
                try:
                    pw = pw_file.read_text(encoding="utf-8").strip()
                    reply = rcon.run("/sc rcon.print(game.tick)", port=self.rcon_port, password=pw, timeout=5.0)
                    lines = [ln.strip() for ln in reply.splitlines() if ln.strip()]
                    tick = int(lines[-1]) if lines and lines[-1].isdigit() else None
                    if n % 3 == 0:
                        status = rcon.run("/f3d-status", port=self.rcon_port, password=pw, timeout=5.0).strip()
                except (OSError, ValueError, PermissionError):
                    tick = None
                n += 1
                if tick is not None:
                    row = {"t": time.time(), "tick": tick}
                    if status:
                        row["status"] = status
                    self.rows.append(row)
                    f.write(json.dumps(row) + "\n")
                    f.flush()


def evaluate_validity(run_dir: pathlib.Path, fps_cap: int = 0) -> dict:
    """Check UPS >= 59.0 and frame gate <= 1.0% slow frames (> 1.25 * target_ms)."""
    probe_path = run_dir / "probe.json"
    ups_path = run_dir / "ups.jsonl"
    if not probe_path.exists():
        return {"valid": False, "why": ["missing probe.json"]}
    probe = json.loads(probe_path.read_text(encoding="utf-8"))
    frames = [r for r in probe.get("frames", []) if isinstance(r, list) and len(r) > 11]
    if len(frames) < 10:
        return {"valid": False, "why": [f"too few frames ({len(frames)})"]}

    # Client-observed server tick UPS over the measured window
    wall_s = sum(float(r[0]) for r in frames) / 1000.0
    tick_span = int(frames[-1][11]) - int(frames[0][11])
    client_ups = round(tick_span / wall_s, 2) if wall_s > 0 else None

    # RCON-polled UPS over the same final wall_s window
    rcon_rows = []
    if ups_path.exists():
        for line in ups_path.read_text(encoding="utf-8").splitlines():
            if line.strip():
                rcon_rows.append(json.loads(line))
    rcon_ups = None
    rcon_min = None
    rcon_n = 0
    if len(rcon_rows) >= 2:
        t_end = probe_path.stat().st_mtime
        t_start = t_end - wall_s
        win = [r for r in rcon_rows if t_start - 1.0 <= r["t"] <= t_end + 1.0]
        if len(win) < 2:
            win = rcon_rows[-max(2, int(wall_s / 2)):]
        dt = win[-1]["t"] - win[0]["t"]
        if dt > 0:
            rcon_ups = round((win[-1]["tick"] - win[0]["tick"]) / dt, 2)
            segs = [(b["tick"] - a["tick"]) / (b["t"] - a["t"]) for a, b in zip(win, win[1:]) if b["t"] - a["t"] >= 0.5]
            rcon_min = round(min(segs), 2) if segs else rcon_ups
            rcon_n = len(win)

    # Frame gate (belt_truth_run.py formula)
    fts = [float(r[0]) for r in frames]
    target_ms = 1000.0 / (fps_cap if fps_cap else 60)
    slow_thresh = target_ms * SLOW_FRAME
    slow_n = sum(1 for x in fts if x > slow_thresh)
    slow_pct = round(100.0 * slow_n / len(fts), 2)
    sorted_ft = sorted(fts)
    p99_ms = sorted_ft[min(len(sorted_ft) - 1, int(len(sorted_ft) * 0.99))]
    fps_avg = round(1000.0 * len(fts) / max(1e-3, sum(fts)), 1)
    fps_low1 = round(1000.0 / max(1e-3, p99_ms), 1)

    # Zenith pack log check
    log_text = (run_dir / "godot.log").read_text(encoding="utf-8", errors="replace") if (run_dir / "godot.log").exists() else ""
    zenith_ok = test_profile.zenith_in_client_log(log_text)

    ups_used = rcon_ups if rcon_ups is not None else client_ups
    why = []
    if ups_used is None:
        why.append("UPS unmeasured")
    elif ups_used < UPS_MIN:
        why.append(f"UPS {ups_used:.1f} < {UPS_MIN}")
    if slow_pct > SLOW_SHARE_MAX:
        why.append(f"{slow_pct:.2f}% frames > {slow_thresh:.2f} ms (max {SLOW_SHARE_MAX}%)")
    if zenith_ok is not True:
        why.append(f"Zenith model pack not verified in log ({zenith_ok})")

    return {
        "valid": not why,
        "why": why,
        "ups_rcon": rcon_ups,
        "ups_rcon_min": rcon_min,
        "ups_rcon_n": rcon_n,
        "ups_client": client_ups,
        "fps_avg": fps_avg,
        "fps_low1": fps_low1,
        "frames": len(fts),
        "wall_s": round(wall_s, 2),
        "slow_pct": slow_pct,
        "slow_n": slow_n,
        "slow_thresh_ms": round(slow_thresh, 2),
        "zenith_pack": bool(zenith_ok),
    }


def run_one(
    route: str,
    out_dir: pathlib.Path,
    save_path: pathlib.Path,
    models_dir: pathlib.Path,
    lock_file: pathlib.Path,
    ports: str,
    warmup: float,
    camera: str,
    extra_client_args: list[str],
    extra_client_settings: list[str],
    dry_run: bool = False,
) -> int:
    if not dry_run:
        owners = check_no_owner_window()
        if owners:
            print(f"ABORT: owner window open: {owners}", file=sys.stderr)
            return 2

    out_dir.mkdir(parents=True, exist_ok=True)
    port_list = [int(p) for p in ports.split(",")]
    argv = [
        "--worktree", str(ROOT),
        "--server-root", str(ROOT),
        "--save", str(save_path),
        "--at=-62,-26",
        "--route", route,
        "--warmup", str(int(warmup)),
        "--view", "window",
        "--render-thread", "separate",
        "--ports", ports,
        "--lock", str(lock_file),
        "--out", str(out_dir),
    ]
    if camera:
        argv += ["--camera", camera]
    for sw in MAIN_TRY_SWITCHES + extra_client_args:
        argv += ["--client-arg=" + sw]
    for cs in extra_client_settings:
        argv += ["--client-setting", cs]
    if dry_run:
        argv.append("--dry-run")

    env = dict(os.environ)
    env["ZENITH_MODELS_DIR"] = str(models_dir)

    if dry_run:
        r = subprocess.run([sys.executable, str(ROOT / "tools" / "bench" / "walk_bench.py")] + argv, env=env)
        return r.returncode

    poller = RconTickPoller(ROOT, port_list[2], out_dir / "ups.jsonl").start()
    try:
        r = subprocess.run([sys.executable, str(ROOT / "tools" / "bench" / "walk_bench.py")] + argv, env=env)
    finally:
        poller.stop()
        bvc.stop_server(ROOT)

    val = evaluate_validity(out_dir)
    if r.returncode == 1:  # walk_bench's own INVALID stands, whatever this tool's gate says
        val["valid"] = False
        val["why"] = val["why"] + ["walk_bench INVALID"]
    (out_dir / "validity.json").write_text(json.dumps(val, indent=1), encoding="utf-8")
    print("VALIDITY:", json.dumps(val), flush=True)
    return r.returncode


def main(argv: list[str] | None = None) -> int:
    main_repo = test_profile.main_checkout(ROOT)
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--scene", choices=("stand", "fast", "both"), default="stand")
    ap.add_argument("--count", type=int, default=1, help="runs per scene")
    ap.add_argument("--until-valid", type=int, default=0, help="stop once N valid runs are collected per scene (overrides --count)")
    ap.add_argument("--max-attempts", type=int, default=8, help="safety cap when --until-valid > 0")
    ap.add_argument("--start-index", type=int, default=1, help="run index suffix start")
    ap.add_argument("--warmup", type=float, default=70.0)
    ap.add_argument("--camera", default="", help="walk_bench --camera override (default: walk_bench window default 'top')")
    ap.add_argument("--ports", default=PORTS_DEFAULT)
    ap.add_argument("--g7-dir", default=str(main_repo / "art-src" / "belt-v2" / "G7"))
    ap.add_argument("--lock", default=str(main_repo / "art-src" / "alt" / "runs" / "window.lock"))
    ap.add_argument("--diag", choices=("none", "path", "bench", "census", "bench_census"), default="none",
                    help="diagnostic mode (not counted as timed runs): path (--belt-path-probe), bench (--item-bench), census (--probe-unload-walk), bench_census (both)")
    ap.add_argument("--dry-run", action="store_true")
    import test_telemetry
    test_telemetry.add_turn_arguments(ap)
    a = ap.parse_args(argv)
    if not a.dry_run:
        test_telemetry.refuse_if_locked()
        test_telemetry.perf_turn("Belt drawing cost", "bench_g7", now=a.now, turn_wait=a.turn_wait)

    g7_dir = pathlib.Path(a.g7_dir)
    save_path, models_dir = ensure_isolated_inputs(main_repo, g7_dir)
    lock_file = pathlib.Path(a.lock)
    scenes = ["stand", "fast"] if a.scene == "both" else [a.scene]

    for sc in scenes:
        extra_args = ["--probe-fine"]
        label = sc
        if a.diag == "path":
            # Stop slightly before stutter_probe finishes? No: if belt-path-probe stops after, stutter_probe finishes first;
            # if belt-path-probe stops 1s early, it logs post-warmup belt_stats delta cleanly.
            dur = 29 if sc == "stand" else 83
            extra_args.append(f"--belt-path-probe=-@{dur}@{int(a.warmup)}")
            label = f"{sc}-diag-path"
        elif a.diag == "bench":
            extra_args.append("--item-bench")
            label = f"{sc}-diag-bench"
        elif a.diag == "census":
            extra_args += ["--probe-unload", "--probe-unload-walk"]
            label = f"{sc}-diag-census"
        elif a.diag == "bench_census":
            extra_args += ["--item-bench", "--probe-unload", "--probe-unload-walk"]
            label = f"{sc}-diag-bc"

        valid_got = 0
        attempts = a.max_attempts if a.until_valid > 0 and a.diag == "none" else a.count
        for off in range(attempts):
            idx = a.start_index + off
            out_dir = g7_dir / f"{label}-r{idx}"
            print(f"\n=== G7 run {label}-r{idx} -> {out_dir} ===", flush=True)
            rc = run_one(
                route=sc,
                out_dir=out_dir,
                save_path=save_path,
                models_dir=models_dir,
                lock_file=lock_file,
                ports=a.ports,
                warmup=a.warmup,
                camera=a.camera,
                extra_client_args=extra_args,
                extra_client_settings=[],
                dry_run=a.dry_run,
            )
            if rc == 2:
                return 2
            # A slow run is a result, not the series' end: walk_bench exits 3 (p99 over the limit) or 1 (INVALID, with a
            # probe written). Anything else (locked, no probe) stops it.
            measured = rc == 3 or (rc == 1 and (out_dir / "probe.json").exists())
            if rc != 0 and a.diag == "none" and not measured:
                return rc
            if a.until_valid > 0 and a.diag == "none" and not a.dry_run:
                v = json.loads((out_dir / "validity.json").read_text(encoding="utf-8"))
                if v.get("valid"):
                    valid_got += 1
                    print(f"valid {sc}: {valid_got}/{a.until_valid}", flush=True)
                    if valid_got >= a.until_valid:
                        break
        if a.until_valid > 0 and a.diag == "none" and not a.dry_run and valid_got < a.until_valid:
            print(f"FAIL: only {valid_got}/{a.until_valid} valid runs for {sc} in {attempts} attempts", file=sys.stderr)
            return 1
    return 0


if __name__ == "__main__":
    import test_telemetry
    sys.exit(test_telemetry.run_main(main))
