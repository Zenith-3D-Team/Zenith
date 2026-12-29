#!/usr/bin/env python3
"""Headless unit tests for tools/bench/paired_walk.py (Row 0.8: AB/BA/AB paired walk driver).

Covers:
  - AB/BA/AB schedule generation (1, 2, 3, 4 pairs; invalid pair counts rejected)
  - --dry-run command structure (A switch-off baseline vs B switch-on candidate, Zenith pack, 1920x1080)
  - Multi-worktree, settings, lock-hold, and --temp cold cache clearing
  - Valid 6-run set -> VALID / PASS / FAIL, exit codes 0/1, accurate medians, B-vs-A deltas & Mann-Whitney U
  - Strict whole-set rejection (INVALID, exit code 2, offending run named) when ANY run has:
      * UPS < 59.5 (e.g., 58.2)
      * FPS < fps_cap * 0.98 (e.g., 54.0 under 60 fps cap)
      * summary.json valid=False / status != PASS
      * missing or malformed probe.json
      * walk_bench.py non-zero exit code
      * missing [profile] Zenith pack line (unless --allow-no-zenith-pack)
      * slow-frame share above --max-slow-pct
  - --summarize re-evaluation matches live evaluation identically (exit code, JSON, markdown)

    python tools/test_paired_walk.py
"""
from __future__ import annotations

import contextlib
import io
import json
import pathlib
import subprocess
import sys
import tempfile

TOOLS = pathlib.Path(__file__).resolve().parent
BENCH = TOOLS / "bench"
for _p in (str(TOOLS), str(BENCH)):
    if _p not in sys.path:
        sys.path.insert(0, _p)

import paired_walk as pw  # noqa: E402
import safe_delete  # noqa: E402
import walk_bench as wb  # noqa: E402

FAILURES: list[str] = []
ZENITH_PROFILE_LINE = "[profile] packs: Zenith (1842); add-ons: cinematic-shaders 0.6.1; look: factorio; model choices: 0"
NO_ZENITH_PROFILE_LINE = "[profile] packs: Built-in (312); add-ons: none; look: factorio; model choices: 0"


def check(name: str, ok: bool, detail: str = "") -> None:
    print(("ok   " if ok else "FAIL ") + name + (f": {detail}" if detail and not ok else ""), flush=True)
    if not ok:
        FAILURES.append(name)


def refused(argv: list[str]) -> bool:
    try:
        with contextlib.redirect_stderr(io.StringIO()):
            pw.parse_args(argv)
    except SystemExit as exc:
        return exc.code != 0
    return False


def make_probe_frame(ms: float, tick: int, *, flush: float = 2.0, ap_deferred: float = 0.5, process: float = 5.0) -> list:
    """Create a realistic stutter_probe frame row ([0]=ms, [11]=server_tick, [12]=_process, [19]=phases)."""
    phases = {"after_process": flush + 1.0, "flush": flush, "ap_deferred": ap_deferred, "rt_lag": 2.0}
    row = [ms] + [0.0] * 10 + [tick, process, 0.0, {}, 0, 0, 0, {}, phases, [0, 0, 0, 0]]
    return row


def write_synthetic_run(
    run_dir: pathlib.Path,
    *,
    fps: float = 60.0,
    ups: float = 60.0,
    p99_spike_ms: float | None = None,
    n_frames: int = 360,
    fps_cap_line: str | None = None,
    hold_ups: bool = True,
    summary_valid: bool = True,
    write_probe: bool = True,
    profile_line: str | None = ZENITH_PROFILE_LINE,
    log_name: str = "godot.log",
    extra_summary: dict | None = None,
) -> None:
    """Populate a run directory just as walk_bench.py + Godot would."""
    run_dir.mkdir(parents=True, exist_ok=True)
    base_ms = 1000.0 / fps
    frames: list[list] = []
    cum_s = 0.0
    start_tick = 10000
    for i in range(n_frames):
        ms = base_ms
        # Place a few high frames at the tail to dial exact p99 without altering average FPS noticeably.
        if p99_spike_ms is not None and i >= n_frames - 4:
            ms = p99_spike_ms
        if i > 0:
            cum_s += ms / 1000.0
        tick = start_tick + int(round(cum_s * ups))
        frames.append(make_probe_frame(ms, tick))

    probe = {"frames": frames, "engine": {"driver": "d3d12", "render_thread": "separate"}}
    if write_probe:
        (run_dir / "probe.json").write_text(json.dumps(probe), encoding="utf-8")

    s = wb.summarize(probe)
    s["status"] = "PASS" if summary_valid else "INVALID"
    s["valid"] = summary_valid
    s["diagnostic"] = False
    s["qualifies_production"] = summary_valid
    s["validation"] = {
        "valid": summary_valid,
        "status": "PASS" if summary_valid else "INVALID",
        "reasons": [] if summary_valid else ["INCOMPLETE_DURATION"],
    }
    if not summary_valid:
        s["invalid_reasons"] = ["INCOMPLETE_DURATION"]
    s["run"] = {"route": "short", "view": "window", "client_quit": summary_valid, "client_exit_code": 0 if summary_valid else 1}
    if extra_summary:
        s.update(extra_summary)
    (run_dir / "summary.json").write_text(json.dumps(s, indent=1), encoding="utf-8")

    cfg_lines = [
        "[graphics]",
        "",
        "belt_updates=-1",
        f"hold_ups={'true' if hold_ups else 'false'}",
        'window_mode="windowed"',
        'resolution="1920x1080"',
    ]
    if fps_cap_line is not None:
        cfg_lines.append(fps_cap_line)
    cfg_lines += ["", "[meta]", "", "belt_auto=true", "full_screen_resolution=true", "ssao_off=true", ""]
    (run_dir / "settings.cfg").write_text("\n".join(cfg_lines), encoding="utf-8")

    if profile_line is not None:
        (run_dir / log_name).write_text(f"D3D12 12_0 - Forward+ - Using Device #0: X\n{profile_line}\n", encoding="utf-8")


def _parse_out_from_cmd(cmd: list[str]) -> pathlib.Path:
    idx = cmd.index("--out")
    return pathlib.Path(cmd[idx + 1])


def test_schedule_and_cli() -> None:
    check("schedule 1 pair -> ['A', 'B']", pw.build_schedule(1) == ["A", "B"])
    check("schedule 2 pairs -> ['A', 'B', 'B', 'A']", pw.build_schedule(2) == ["A", "B", "B", "A"])
    check("schedule 3 pairs -> ['A', 'B', 'B', 'A', 'A', 'B'] (AB/BA/AB)",
          pw.build_schedule(3) == ["A", "B", "B", "A", "A", "B"] and pw.schedule_code(pw.build_schedule(3)) == "AB/BA/AB")
    check("schedule 4 pairs -> AB/BA/AB/BA",
          pw.build_schedule(4) == ["A", "B", "B", "A", "A", "B", "B", "A"])
    bad_pairs = False
    try:
        pw.build_schedule(0)
    except ValueError:
        bad_pairs = True
    check("schedule rejects pairs=0", bad_pairs)
    check("CLI refuses --pairs 0", refused(["--pairs", "0"]))
    check("CLI refuses --profile builtin without --allow-no-zenith-pack", refused(["--profile", "builtin"]))
    check("CLI refuses --view 4k-dlss with --render-thread safe", refused(["--view", "4k-dlss", "--render-thread", "safe"]))
    check("CLI refuses bad --ports", refused(["--ports", "36500,36501"]))
    check("CLI refuses --max-slow-pct > 1", refused(["--max-slow-pct", "1.5"]))

    # Space-separated negative / switch args (--a-client-arg --far-ring=off --at -62,-26) normalize cleanly.
    a = pw.parse_args([
        "--at", "-62,-26",
        "--a-client-arg", "--far-ring=off",
        "--b-client-arg", "--far-ring=on",
        "--a-setting", "shadows=medium",
        "--b-setting", "shadows=high",
    ])
    check("space-separated --a-client-arg / --b-client-arg / --at parsed cleanly",
          a.at == "-62,-26" and a.a_client_arg == ["--far-ring=off"] and a.b_client_arg == ["--far-ring=on"]
          and a.a_setting == ["shadows=medium"] and a.b_setting == ["shadows=high"],
          str((a.at, a.a_client_arg, a.b_client_arg)))


def test_dry_run_command_structure() -> None:
    with tempfile.TemporaryDirectory(prefix="paired-dry-") as tmp:
        base = pathlib.Path(tmp)
        wt_a = base / "wt-base"
        wt_b = base / "wt-cand"
        wt_a.mkdir()
        wt_b.mkdir()
        out = base / "paired-out"
        cache_root = base / "disposable-cache-root"
        argv = [
            "--a-worktree", str(wt_a),
            "--b-worktree", str(wt_b),
            "--a-label", "switch-off",
            "--b-label", "far-ring-on",
            "--a-client-arg=--far-ring=off",
            "--b-client-arg=--far-ring=on",
            "--a-setting", "view_distance=4",
            "--b-setting", "view_distance=12",
            "--save", str(base / "saves" / "Zenith Test Nauvis.zip"),
            "--route", "fast",
            "--at=-62,-26",
            "--view", "window",
            "--driver", "d3d12",
            "--ports", "36500,36501,36502",
            "--lock", str(base / "window.lock"),
            "--temp", "cold",
            "--allow-cold-cache",
            "--cold-cache-root", str(cache_root),
            "--cold-cache-dir", str(cache_root / "cache-a"),
            "--out", str(out),
            "--dry-run",
        ]
        args = pw.parse_args(argv)
        plan = pw.build_plan(args, out)
        check("dry-run plan has 6 runs in AB/BA/AB order",
              [(r.run_id, r.side) for r in plan] == [
                  ("run_01_A", "A"), ("run_02_B", "B"), ("run_03_B", "B"),
                  ("run_04_A", "A"), ("run_05_A", "A"), ("run_06_B", "B"),
              ],
              str([(r.run_id, r.side) for r in plan]))

        cmd_a = plan[0].cmd
        cmd_b = plan[1].cmd
        check("dry-run side A uses A worktree, switch-off arg, window (1920x1080), shipped Zenith pack profile",
              str(wt_a.resolve()) in cmd_a
              and "--client-arg=--far-ring=off" in cmd_a
              and "--client-arg=--far-ring=on" not in cmd_a
              and "--client-setting=view_distance=4" in cmd_a
              and "--view" in cmd_a and cmd_a[cmd_a.index("--view") + 1] == "window"
              and "--profile" in cmd_a and cmd_a[cmd_a.index("--profile") + 1] == "shipped"
              and "--lock" not in cmd_a,
              str(cmd_a))
        check("dry-run side B uses B worktree, switch-on arg, same ports/route/driver",
              str(wt_b.resolve()) in cmd_b
              and "--client-arg=--far-ring=on" in cmd_b
              and "--client-arg=--far-ring=off" not in cmd_b
              and "--client-setting=view_distance=12" in cmd_b
              and "--driver" in cmd_b and cmd_b[cmd_b.index("--driver") + 1] == "d3d12"
              and "--ports" in cmd_b and cmd_b[cmd_b.index("--ports") + 1] == "36500,36501,36502",
              str(cmd_b))

        # Verify CLI --dry-run subprocess prints all 6 commands and creates no output directory.
        proc = subprocess.run(
            [sys.executable, str(BENCH / "paired_walk.py"), *argv],
            capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=30,
        )
        check("CLI --dry-run exits 0, shows AB/BA/AB, 1920x1080, shipped profile, and all 6 runs without running",
              proc.returncode == 0
              and "AB/BA/AB" in proc.stdout
              and "1920x1080" in proc.stdout
              and "profile: shipped" in proc.stdout
              and all(f"run_0{i}_" in proc.stdout for i in range(1, 7))
              and not out.exists(),
              (proc.stdout or "")[-400:] + (proc.stderr or "")[-300:])

        # Verify --lock-hold run forwards --lock to each walk_bench command.
        args_run_lock = pw.parse_args(["--lock", str(base / "window.lock"), "--lock-hold", "run", "--out", str(out)])
        plan_rl = pw.build_plan(args_run_lock, out)
        check("--lock-hold run forwards --lock to child walk_bench commands",
              all("--lock" in r.cmd for r in plan_rl))


def test_valid_6_run_set_and_summarize_parity() -> None:
    with tempfile.TemporaryDirectory(prefix="paired-valid-") as tmp:
        base = pathlib.Path(tmp)
        out = base / "valid_set"
        cache_root = base / "cold_cache_root"
        cold_cache = cache_root / "cold_cache"
        cold_cache.mkdir(parents=True)
        (cold_cache / "stale.bin").write_bytes(b"old")
        cache_sibling = cache_root / "keep_sibling"
        cache_sibling.mkdir()
        (cache_sibling / "keep.txt").write_text("untouched-sibling", encoding="utf-8")
        cache_empty_checks: list[bool] = []

        # Deterministic A (baseline, p99 ~ 15.0 / 16.0 / 17.0 -> median 16.0) vs B (candidate, p99 ~ 11.0 / 12.0 / 13.0 -> median 12.0)
        spikes_by_run = {
            "run_01_A": 15.0,
            "run_02_B": 11.0,
            "run_03_B": 12.0,
            "run_04_A": 16.0,
            "run_05_A": 17.0,
            "run_06_B": 13.0,
        }
        executed_order: list[str] = []

        def fake_runner(cmd: list[str]) -> int:
            rdir = _parse_out_from_cmd(cmd)
            executed_order.append(rdir.name)
            # Verify cold cache was cleared before this run, then seed a marker for next run to clear.
            cache_empty_checks.append(not any(cold_cache.iterdir()))
            (cold_cache / f"from_{rdir.name}.bin").write_bytes(b"data")
            # Slightly above 60 fps (~60.5) when base is 16.5ms -> still >= 58.8; use fps=60.5 so p99=spike works cleanly.
            write_synthetic_run(
                rdir,
                fps=100.0,  # 10.0 ms base -> p50=10.0 ms, spike sets exact p99!
                ups=60.0,
                p99_spike_ms=spikes_by_run[rdir.name],
                n_frames=360,
                fps_cap_line="fps_cap=100",
            )
            return 0

        # 1. No --goal-p99 -> status VALID, exit 0
        args = pw.parse_args([
            "--out", str(out),
            "--temp", "cold",
            "--allow-cold-cache",
            "--cold-cache-root", str(cache_root),
            "--cold-cache-dir", str(cold_cache),
            "--a-client-arg=--far-ring=off",
            "--b-client-arg=--far-ring=on",
            "--lock", str(base / "set.lock"),
        ])
        live_summary = pw.run_paired(args, runner=fake_runner)

        check("live runner executed exact AB/BA/AB order",
              executed_order == ["run_01_A", "run_02_B", "run_03_B", "run_04_A", "run_05_A", "run_06_B"],
              str(executed_order))
        check("--temp cold cleared cache dir before every run and preserved sibling",
              len(cache_empty_checks) == 6 and all(cache_empty_checks)
              and (cache_sibling / "keep.txt").read_text(encoding="utf-8") == "untouched-sibling",
              str(cache_empty_checks))
        check("lock released after live run", not (base / "set.lock").exists())
        check("valid 6-run set without goal -> VALID, valid=True, exit 0",
              live_summary["status"] == "VALID" and live_summary["valid"] is True and live_summary["exit_code"] == 0,
              str((live_summary["status"], live_summary["valid"], live_summary["exit_code"], live_summary["invalid_reasons"])))

        comp = live_summary["comparison"]
        p99 = comp["frame_p99"]
        check("accurate medians & B-vs-A delta (A=16.0, B=12.0, delta=-4.0, -25.0%)",
              p99["a"]["median"] == 16.0 and p99["b"]["median"] == 12.0
              and p99["delta"] == -4.0 and p99["pct_change"] == -25.0
              and p99["a"]["min"] == 15.0 and p99["a"]["max"] == 17.0
              and p99["b"]["min"] == 11.0 and p99["b"]["max"] == 13.0,
              str(p99))
        check("Mann-Whitney U populated from bench_vet",
              p99["mann_whitney_u"] == 0.0 and p99["p_value"] is not None and abs(p99["p_value"] - 0.1) < 1e-6,
              str((p99["mann_whitney_u"], p99["p_value"])))
        check("paired_summary.json and paired_summary.md written",
              (out / "paired_summary.json").is_file() and (out / "paired_summary.md").is_file()
              and ZENITH_PROFILE_LINE in (out / "paired_summary.md").read_text(encoding="utf-8"))

        # 2. --summarize re-evaluation matches live evaluation identically!
        sum_args = pw.parse_args(["--summarize", str(out)])
        resum = pw.summarize_dir(out, sum_args)
        check("--summarize matches live evaluation identically",
              resum == live_summary,
              f"live={live_summary.get('status')} resum={resum.get('status')}")

        # 3. --summarize via CLI with --goal-p99 16.67 -> PASS (exit 0)
        p_pass = subprocess.run(
            [sys.executable, str(BENCH / "paired_walk.py"), "--summarize", str(out), "--goal-p99", "16.67", "--json"],
            capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=30,
        )
        d_pass = json.loads(p_pass.stdout)
        check("--summarize --goal-p99 16.67 -> PASS, exit 0",
              p_pass.returncode == 0 and d_pass["status"] == "PASS" and d_pass["goal"]["met"] is True,
              str((p_pass.returncode, d_pass.get("status"), d_pass.get("goal"))))

        # 4. --summarize via CLI with --goal-p99 10.0 -> FAIL (exit 1, still valid=True)
        p_fail = subprocess.run(
            [sys.executable, str(BENCH / "paired_walk.py"), "--summarize", str(out), "--goal-p99", "10.0", "--json"],
            capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=30,
        )
        d_fail = json.loads(p_fail.stdout)
        check("--summarize --goal-p99 10.0 -> FAIL, exit 1 (valid=True)",
              p_fail.returncode == 1 and d_fail["status"] == "FAIL" and d_fail["valid"] is True and d_fail["goal"]["met"] is False,
              str((p_fail.returncode, d_fail.get("status"), d_fail.get("goal"))))


def _build_6_run_set(out: pathlib.Path, modifier) -> dict:
    """Helper to run a 6-run set where `modifier(run_id)` returns kwargs for write_synthetic_run."""
    def runner(cmd: list[str]) -> int:
        rdir = _parse_out_from_cmd(cmd)
        kwargs = modifier(rdir.name)
        rc = kwargs.pop("_rc", 0)
        write_synthetic_run(rdir, **kwargs)
        return rc

    args = pw.parse_args(["--out", str(out), "--goal-p99", "16.67"])
    return pw.run_paired(args, runner=runner)


def test_invalid_run_voids_entire_set() -> None:
    with tempfile.TemporaryDirectory(prefix="paired-inv-") as tmp:
        base = pathlib.Path(tmp)

        # Case 1: Single run with UPS 58.2 (< 59.5) -> ENTIRE set INVALID, exit 2, offending run named
        d_ups = base / "low_ups"
        s_ups = _build_6_run_set(
            d_ups,
            lambda rid: {"fps": 60.0, "ups": 58.2 if rid == "run_03_B" else 60.0},
        )
        check("single run UPS 58.2 -> ENTIRE set INVALID, exit 2, run_03_B named, comparison suppressed",
              s_ups["status"] == "INVALID" and s_ups["valid"] is False and s_ups["exit_code"] == 2
              and s_ups["invalid_runs"] == ["run_03_B"]
              and s_ups["comparison"] is None
              and any("run_03_B" in r and "UPS_BELOW_THRESHOLD" in r for r in s_ups["invalid_reasons"]),
              str((s_ups["status"], s_ups["exit_code"], s_ups["invalid_reasons"])))

        # Verify CLI --summarize reproduces exit code 2 on the same directory
        proc_ups = subprocess.run(
            [sys.executable, str(BENCH / "paired_walk.py"), "--summarize", str(d_ups)],
            capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=30,
        )
        check("--summarize low-UPS set exits 2 with INVALID and offending run",
              proc_ups.returncode == 2 and "INVALID" in proc_ups.stdout and "run_03_B" in proc_ups.stdout,
              (proc_ups.stdout or "")[-400:])

        # Case 2: Single run with FPS 54.0 under 60 fps cap -> ENTIRE set INVALID, exit 2, offending run named
        d_fps = base / "low_fps"
        s_fps = _build_6_run_set(
            d_fps,
            lambda rid: {"fps": 54.0 if rid == "run_05_A" else 60.0, "ups": 60.0},
        )
        check("single run FPS 54.0 under 60 fps cap -> ENTIRE set INVALID, exit 2, run_05_A named",
              s_fps["status"] == "INVALID" and s_fps["valid"] is False and s_fps["exit_code"] == 2
              and s_fps["invalid_runs"] == ["run_05_A"]
              and any("run_05_A" in r and "FPS_BELOW_CAP" in r for r in s_fps["invalid_reasons"]),
              str((s_fps["status"], s_fps["exit_code"], s_fps["invalid_reasons"])))

        # Uncapped (--fps-cap 0): 54.0 fps is NOT rejected by FPS cap!
        s_uncapped = pw.summarize_dir(d_fps, pw.parse_args(["--summarize", str(d_fps), "--fps-cap", "0"]))
        check("uncapped (--fps-cap 0) allows 54.0 fps when UPS=60",
              s_uncapped["valid"] is True and s_uncapped["exit_code"] in (0, 1),
              str((s_uncapped["status"], s_uncapped["invalid_reasons"])))

        # Case 3: Single run with summary.json valid=False -> ENTIRE set INVALID, exit 2
        d_bad_sum = base / "bad_summary"
        s_bad_sum = _build_6_run_set(
            d_bad_sum,
            lambda rid: {"fps": 60.0, "ups": 60.0, "summary_valid": rid != "run_02_B"},
        )
        check("single run summary.json valid=False -> ENTIRE set INVALID, exit 2, run_02_B named",
              s_bad_sum["status"] == "INVALID" and s_bad_sum["valid"] is False and s_bad_sum["exit_code"] == 2
              and s_bad_sum["invalid_runs"] == ["run_02_B"]
              and any("run_02_B" in r and "WALK_BENCH_INVALID" in r for r in s_bad_sum["invalid_reasons"]),
              str((s_bad_sum["status"], s_bad_sum["invalid_reasons"])))

        # Case 4: Single run missing probe.json -> ENTIRE set INVALID, exit 2
        d_no_probe = base / "missing_probe"
        s_no_probe = _build_6_run_set(
            d_no_probe,
            lambda rid: {"fps": 60.0, "ups": 60.0, "write_probe": rid != "run_04_A"},
        )
        check("single run missing probe.json -> ENTIRE set INVALID, exit 2, run_04_A named",
              s_no_probe["status"] == "INVALID" and s_no_probe["valid"] is False and s_no_probe["exit_code"] == 2
              and s_no_probe["invalid_runs"] == ["run_04_A"]
              and any("run_04_A" in r and "MISSING_PROBE" in r for r in s_no_probe["invalid_reasons"]),
              str((s_no_probe["status"], s_no_probe["invalid_reasons"])))

        # Case 5: Single run with missing [profile] Zenith pack line -> INVALID unless --allow-no-zenith-pack
        d_no_pack = base / "no_zenith_pack"
        s_no_pack = _build_6_run_set(
            d_no_pack,
            lambda rid: {"fps": 60.0, "ups": 60.0, "profile_line": NO_ZENITH_PROFILE_LINE if rid == "run_06_B" else ZENITH_PROFILE_LINE},
        )
        check("single run without Zenith pack in [profile] -> ENTIRE set INVALID, exit 2",
              s_no_pack["status"] == "INVALID" and s_no_pack["exit_code"] == 2
              and any("run_06_B" in r and "NO_ZENITH_PACK" in r for r in s_no_pack["invalid_reasons"]),
              str(s_no_pack["invalid_reasons"]))
        s_allow = pw.summarize_dir(d_no_pack, pw.parse_args(["--summarize", str(d_no_pack), "--allow-no-zenith-pack"]))
        check("--allow-no-zenith-pack permits re-summarizing non-Zenith mock/unit runs",
              s_allow["valid"] is True, str(s_allow["invalid_reasons"]))

        # Case 6: Single run with non-zero walk_bench exit code -> INVALID, exit 2
        d_rc = base / "nonzero_rc"
        s_rc = _build_6_run_set(
            d_rc,
            lambda rid: {"fps": 60.0, "ups": 60.0, "_rc": 1 if rid == "run_01_A" else 0},
        )
        check("single run walk_bench rc=1 -> ENTIRE set INVALID, exit 2",
              s_rc["status"] == "INVALID" and s_rc["exit_code"] == 2
              and any("run_01_A" in r and "WALK_BENCH_EXIT_NONZERO" in r for r in s_rc["invalid_reasons"]),
              str(s_rc["invalid_reasons"]))

        # Case 7: Optional --max-slow-pct rejects run with too many frames > 16.7 ms
        d_slow = base / "slow_pct"
        s_slow = pw.summarize_dir(d_ups, pw.parse_args(["--summarize", str(d_ups), "--min-ups", "50.0", "--max-slow-pct", "0.0"]))
        # At 60.0 fps exactly (16.667 ms), over_16_7 is 0; test with explicit slow frames!
        _build_6_run_set(
            d_slow,
            lambda rid: {"fps": 60.0, "ups": 60.0, "p99_spike_ms": 25.0 if rid == "run_02_B" else None},
        )
        s_slow_strict = pw.summarize_dir(d_slow, pw.parse_args(["--summarize", str(d_slow), "--max-slow-pct", "0.005"]))
        check("--max-slow-pct rejects run exceeding slow-frame share -> ENTIRE set INVALID, exit 2",
              s_slow_strict["status"] == "INVALID" and s_slow_strict["exit_code"] == 2
              and any("run_02_B" in r and "SLOW_FRAMES_EXCEEDED" in r for r in s_slow_strict["invalid_reasons"]),
              str(s_slow_strict["invalid_reasons"]))

        # Case 8: --fail-fast aborts remaining runs and still voids the set (exit 2)
        d_ff = base / "fail_fast"
        ff_called: list[str] = []

        def ff_runner(cmd: list[str]) -> int:
            rdir = _parse_out_from_cmd(cmd)
            ff_called.append(rdir.name)
            write_synthetic_run(rdir, fps=60.0, ups=55.0 if rdir.name == "run_02_B" else 60.0)
            return 0

        s_ff = pw.run_paired(pw.parse_args(["--out", str(d_ff), "--fail-fast"]), runner=ff_runner)
        check("--fail-fast stops after first invalid run and marks set INVALID (exit 2)",
              ff_called == ["run_01_A", "run_02_B"] and s_ff["status"] == "INVALID" and s_ff["exit_code"] == 2,
              str((ff_called, s_ff["status"], s_ff["invalid_reasons"])))


def test_fps_cap_parsing() -> None:
    with tempfile.TemporaryDirectory(prefix="paired-cap-") as tmp:
        base = pathlib.Path(tmp)
        c_win = base / "win.cfg"
        c_win.write_text('[graphics]\n\nhold_ups=true\nresolution="1920x1080"\n', encoding="utf-8")
        c_dlss = base / "dlss.cfg"
        c_dlss.write_text("[graphics]\n\nhold_ups=true\nfps_cap=0\nvsync=false\n", encoding="utf-8")
        c_120 = base / "cap120.cfg"
        c_120.write_text("[graphics]\n\nfps_cap=120\n", encoding="utf-8")

        check("fps_cap unset + hold_ups=true -> 60.0", pw.parse_fps_cap(c_win) == 60.0)
        check("fps_cap=0 (4k-dlss) -> 0.0 (uncapped)", pw.parse_fps_cap(c_dlss) == 0.0)
        check("fps_cap=120 -> 120.0", pw.parse_fps_cap(c_120) == 120.0)
        check("explicit --fps-cap overrides settings.cfg", pw.parse_fps_cap(c_120, explicit_fps_cap=60.0) == 60.0)
        check("missing settings.cfg -> default 60.0", pw.parse_fps_cap(base / "missing.cfg") == 60.0)

        # Corrupt / edge settings.cfg files fall back cleanly to 60.0; duplicate keys follow last-key-wins.
        for label, content, expected in (
            ("non-numeric fps_cap", "[graphics]\nfps_cap=abc\n", 60.0),
            ("negative fps_cap", "[graphics]\nfps_cap=-60\n", 60.0),
            ("nan fps_cap", "[graphics]\nfps_cap=nan\n", 60.0),
            ("fps_cap=0 in wrong section [meta]", "[meta]\nfps_cap=0\n", 60.0),
            ("duplicate fps_cap=0 then fps_cap=60", "[graphics]\nfps_cap=0\nfps_cap=60\n", 60.0),
            ("duplicate fps_cap=60 then fps_cap=0", "[graphics]\nfps_cap=60\nfps_cap=0\n", 0.0),
        ):
            p = base / (label.replace(" ", "_").replace("[", "").replace("]", "") + ".cfg")
            p.write_text(content, encoding="utf-8")
            got = pw.parse_fps_cap(p)
            check(f"settings.cfg {label} -> {expected}", got == expected, f"got={got}")

        c_bin = base / "corrupt_bin.cfg"
        c_bin.write_bytes(b"\xff\xfe\x00\x01corrupt")
        check("corrupt binary settings.cfg -> default 60.0 without crash", pw.parse_fps_cap(c_bin) == 60.0)


def _eval_one(run_dir: pathlib.Path, gates: pw.GateConfig | None = None) -> dict:
    meta = {"run_id": "run_01_A", "index": 1, "pair": 1, "side": "A", "label": "A", "temp": "warm", "walk_bench_rc": 0}
    return pw.evaluate_run(run_dir, meta, gates or pw.GateConfig())


def test_ups_and_fps_boundaries() -> None:
    with tempfile.TemporaryDirectory(prefix="paired-bounds-") as tmp:
        base = pathlib.Path(tmp)

        # 601 frames at 60 fps => exactly 10.000 s between first and last server_tick.
        for target_ups, ok_default, ok_strict60 in (
            (59.4, False, False),
            (59.5, True, False),
            (60.0, True, True),
        ):
            rd = base / f"ups_{target_ups}"
            write_synthetic_run(rd, fps=60.0, ups=target_ups, n_frames=601)
            r_def = _eval_one(rd, pw.GateConfig())
            r_60 = _eval_one(rd, pw.GateConfig(min_ups=60.0))
            check(
                f"exact UPS {target_ups:.1f} under default min_ups=59.5 -> {'VALID' if ok_default else 'INVALID'}",
                r_def["metrics"]["ups"] == target_ups and r_def["valid"] is ok_default
                and (ok_default or any("UPS_BELOW_THRESHOLD" in x for x in r_def["invalid_reasons"])),
                str((r_def["metrics"]["ups"], r_def["valid"], r_def["invalid_reasons"])),
            )
            check(
                f"exact UPS {target_ups:.1f} under --min-ups 60.0 -> {'VALID' if ok_strict60 else 'INVALID'}",
                r_60["valid"] is ok_strict60
                and (ok_strict60 or any("UPS_BELOW_THRESHOLD" in x for x in r_60["invalid_reasons"])),
                str((r_60["metrics"]["ups"], r_60["valid"], r_60["invalid_reasons"])),
            )

        # Exact FPS cap boundary under fps_cap=60 (floor = 60 * 0.98 = 58.80) vs fps_cap=0 (uncapped).
        for label, fps_val, cap_line, expect_ok in (
            ("fps 58.7 under fps_cap=60 -> INVALID", 58.7, "fps_cap=60", False),
            ("fps 58.8 under fps_cap=60 -> VALID", 58.8, "fps_cap=60", True),
            ("fps 54.0 under fps_cap=0 (uncapped) -> VALID", 54.0, "fps_cap=0", True),
            ("fps 54.0 under fps_cap=60 -> INVALID", 54.0, "fps_cap=60", False),
        ):
            rd = base / label.split()[1].replace(".", "_") / (cap_line.replace("=", "_"))
            write_synthetic_run(rd, fps=fps_val, ups=60.0, n_frames=601, fps_cap_line=cap_line)
            rec = _eval_one(rd, pw.GateConfig())
            check(
                label,
                rec["valid"] is expect_ok
                and (expect_ok or any("FPS_BELOW_CAP" in x for x in rec["invalid_reasons"])),
                str((rec["metrics"]["fps"], rec["metrics"]["fps_cap"], rec["valid"], rec["invalid_reasons"])),
            )


def test_probe_anomalies_logs_and_recovery() -> None:
    with tempfile.TemporaryDirectory(prefix="paired-anom-") as tmp:
        base = pathlib.Path(tmp)

        # Frozen / paused server (server_tick never advances -> UPS 0.0) voids the entire 6-run set.
        d_frozen = base / "frozen_set"
        s_frozen = _build_6_run_set(
            d_frozen,
            lambda rid: {"fps": 60.0, "ups": 0.0 if rid == "run_04_A" else 60.0},
        )
        r4 = next(r for r in s_frozen["runs"] if r["run_id"] == "run_04_A")
        check(
            "frozen server_tick (UPS=0.0) voids entire set (INVALID, exit 2, comparison=None, goal=None)",
            s_frozen["status"] == "INVALID" and s_frozen["valid"] is False and s_frozen["exit_code"] == 2
            and r4["metrics"]["ups"] == 0.0 and s_frozen["invalid_runs"] == ["run_04_A"]
            and s_frozen["comparison"] is None and s_frozen["goal"] is None
            and any("run_04_A" in x and "UPS_BELOW_THRESHOLD" in x for x in s_frozen["invalid_reasons"]),
            str((r4["metrics"]["ups"], s_frozen["status"], s_frozen["invalid_reasons"])),
        )

        # Backwards server_tick, missing tick column, single-frame, empty frames, truncated probe, missing summary.
        def _strip_summary_ups(rd: pathlib.Path) -> None:
            sp = rd / "summary.json"
            d = json.loads(sp.read_text(encoding="utf-8"))
            d.pop("ups", None)
            sp.write_text(json.dumps(d), encoding="utf-8")

        rd_back = base / "backwards_tick"
        write_synthetic_run(rd_back, fps=60.0, ups=60.0)
        _strip_summary_ups(rd_back)
        p_back = json.loads((rd_back / "probe.json").read_text(encoding="utf-8"))
        p_back["frames"][-1][11] = 5000
        (rd_back / "probe.json").write_text(json.dumps(p_back), encoding="utf-8")
        r_back = _eval_one(rd_back)
        check("backwards server_tick -> INVALID (UPS_MISSING)",
              not r_back["valid"] and any("UPS_MISSING" in x for x in r_back["invalid_reasons"]),
              str(r_back["invalid_reasons"]))

        rd_notick = base / "no_tick_col"
        write_synthetic_run(rd_notick, fps=60.0, ups=60.0)
        _strip_summary_ups(rd_notick)
        (rd_notick / "probe.json").write_text(json.dumps({"frames": [[16.667, 0.0, 0.0] for _ in range(60)]}), encoding="utf-8")
        r_notick = _eval_one(rd_notick)
        check("missing server_tick column -> INVALID (UPS_MISSING)",
              not r_notick["valid"] and any("UPS_MISSING" in x for x in r_notick["invalid_reasons"]),
              str(r_notick["invalid_reasons"]))

        rd_one = base / "one_frame"
        write_synthetic_run(rd_one, fps=60.0, ups=60.0)
        _strip_summary_ups(rd_one)
        (rd_one / "probe.json").write_text(json.dumps({"frames": [make_probe_frame(16.667, 10000)]}), encoding="utf-8")
        r_one = _eval_one(rd_one)
        check("single-frame probe -> INVALID (UPS_MISSING)",
              not r_one["valid"] and any("UPS_MISSING" in x for x in r_one["invalid_reasons"]),
              str(r_one["invalid_reasons"]))

        rd_empty = base / "empty_frames"
        write_synthetic_run(rd_empty, fps=60.0, ups=60.0)
        (rd_empty / "probe.json").write_text('{"frames": []}', encoding="utf-8")
        r_empty = _eval_one(rd_empty)
        check("empty probe frames -> INVALID (EMPTY_PROBE_FRAMES)",
              not r_empty["valid"] and "EMPTY_PROBE_FRAMES" in r_empty["invalid_reasons"],
              str(r_empty["invalid_reasons"]))

        rd_trunc = base / "trunc_probe"
        write_synthetic_run(rd_trunc, fps=60.0, ups=60.0)
        (rd_trunc / "probe.json").write_text('{"frames": [[16.6', encoding="utf-8")
        r_trunc = _eval_one(rd_trunc)
        check("truncated probe.json -> INVALID (MALFORMED_PROBE)",
              not r_trunc["valid"] and any("MALFORMED_PROBE" in x for x in r_trunc["invalid_reasons"]),
              str(r_trunc["invalid_reasons"]))

        rd_nosum = base / "missing_summary"
        write_synthetic_run(rd_nosum, fps=60.0, ups=60.0)
        (rd_nosum / "summary.json").unlink()
        r_nosum = _eval_one(rd_nosum)
        check("missing summary.json -> INVALID (MISSING_SUMMARY)",
              not r_nosum["valid"] and "MISSING_SUMMARY" in r_nosum["invalid_reasons"],
              str(r_nosum["invalid_reasons"]))

        # [profile] fallback to client.out when godot.log is absent; missing both logs -> MISSING_PROFILE_LINE.
        rd_cout = base / "client_out"
        write_synthetic_run(rd_cout, fps=60.0, ups=60.0, log_name="client.out")
        r_cout = _eval_one(rd_cout)
        check("[profile] read from client.out when godot.log absent -> VALID",
              r_cout["valid"] and r_cout["zenith_pack_ok"] is True, str(r_cout["invalid_reasons"]))

        rd_nolog = base / "no_log"
        write_synthetic_run(rd_nolog, fps=60.0, ups=60.0, profile_line=None)
        r_nolog = _eval_one(rd_nolog)
        check("missing both godot.log and client.out -> INVALID (MISSING_PROFILE_LINE)",
              not r_nolog["valid"] and any("MISSING_PROFILE_LINE" in x for x in r_nolog["invalid_reasons"]),
              str(r_nolog["invalid_reasons"]))

        # Multiple invalid runs in one set are ALL reported; lock is released if runner raises.
        d_multi = base / "multi_invalid"
        s_multi = _build_6_run_set(
            d_multi,
            lambda rid: (
                {"fps": 60.0, "ups": 55.0} if rid == "run_02_B"
                else {"fps": 60.0, "ups": 60.0, "write_probe": False} if rid == "run_05_A"
                else {"fps": 60.0, "ups": 60.0}
            ),
        )
        check("multiple invalid runs all listed in invalid_runs (exit 2)",
              s_multi["status"] == "INVALID" and s_multi["exit_code"] == 2
              and s_multi["invalid_runs"] == ["run_02_B", "run_05_A"],
              str((s_multi["invalid_runs"], s_multi["invalid_reasons"])))

        lock_p = base / "exc.lock"
        raised = False
        try:
            pw.run_paired(
                pw.parse_args(["--out", str(base / "boom"), "--lock", str(lock_p)]),
                runner=lambda _cmd: (_ for _ in ()).throw(RuntimeError("boom")),
            )
        except RuntimeError:
            raised = True
        check("set lock released even when runner raises", raised and not lock_p.exists())


def test_cold_cache_junction_safety_and_wb_compat() -> None:
    with tempfile.TemporaryDirectory(prefix="paired-junc-") as tmp:
        base = pathlib.Path(tmp)
        cache_root = base / "cache_root"
        cache_root.mkdir()
        sibling_keep = cache_root / "sibling_keep"
        sibling_keep.mkdir()
        (sibling_keep / "keep.txt").write_text("precious-sibling", encoding="utf-8")
        target_inner = base / "target_inner"
        target_outer = base / "target_outer"
        target_in_root = cache_root / "target_in_root"
        cache_with_link = cache_root / "cache_with_link"
        cache_is_link_escape = cache_root / "cache_is_link_escape"
        cache_is_link_internal = cache_root / "cache_is_link_internal"
        try:
            target_inner.mkdir()
            (target_inner / "keep_inner.txt").write_text("precious-inner", encoding="utf-8")
            cache_with_link.mkdir()
            (cache_with_link / "stale.bin").write_bytes(b"old")
            safe_delete.make_link(cache_with_link / "linked_sub", target_inner)

            pw.clear_cold_caches([str(cache_with_link)], cache_root=str(cache_root))
            check(
                "clear_cold_caches empties dir containing junction without deleting junction target or sibling",
                cache_with_link.is_dir() and not any(cache_with_link.iterdir())
                and (target_inner / "keep_inner.txt").read_text(encoding="utf-8") == "precious-inner"
                and (sibling_keep / "keep.txt").read_text(encoding="utf-8") == "precious-sibling",
            )

            target_outer.mkdir()
            (target_outer / "keep_outer.txt").write_text("precious-outer", encoding="utf-8")
            safe_delete.make_link(cache_is_link_escape, target_outer)
            escape_calls: list[str] = []
            escape_rejected = False
            try:
                pw.clear_cold_caches(
                    [str(cache_is_link_escape)],
                    cache_root=str(cache_root),
                    deleter=lambda p: escape_calls.append(str(p)),
                )
            except ValueError:
                escape_rejected = True
            check(
                "clear_cold_caches rejects junction-as-cache-dir escaping cache_root with zero deletions",
                escape_rejected and not escape_calls
                and safe_delete.is_link(cache_is_link_escape)
                and (target_outer / "keep_outer.txt").read_text(encoding="utf-8") == "precious-outer",
            )

            target_in_root.mkdir()
            (target_in_root / "keep_in_root.txt").write_text("precious-in-root", encoding="utf-8")
            safe_delete.make_link(cache_is_link_internal, target_in_root)

            pw.clear_cold_caches([str(cache_is_link_internal)], cache_root=str(cache_root))
            check(
                "clear_cold_caches unlinks internal junction-as-cache-dir without deleting its target",
                cache_is_link_internal.is_dir() and not safe_delete.is_link(cache_is_link_internal)
                and not any(cache_is_link_internal.iterdir())
                and (target_in_root / "keep_in_root.txt").read_text(encoding="utf-8") == "precious-in-root",
            )
        finally:
            for p in (cache_with_link, cache_is_link_escape, cache_is_link_internal):
                if p.exists() or safe_delete.is_link(p):
                    safe_delete.remove_tree(p)

        # Generated walk_bench.py commands round-trip cleanly through walk_bench.parse_args.
        combos = (
            ["--a-client-arg=--far-ring=off", "--b-client-arg=--far-ring=on", "--at=-62,-26", "--camera=-45,35,60"],
            ["--view", "4k-dlss", "--driver", "d3d12", "--exe", str(base / "Zenith.exe")],
            ["--mock", "--headless", "--diagnostic", "--profile", "builtin", "--allow-no-zenith-pack"],
        )
        all_parsed = True
        err_detail = ""
        for argv in combos:
            try:
                plan = pw.build_plan(pw.parse_args(argv), base / "wb_compat")
                for spec in plan[:2]:
                    wb.parse_args(spec.cmd[2:])
            except (SystemExit, Exception) as exc:
                all_parsed = False
                err_detail = f"{argv}: {exc}"
                break
        check("build_walk_bench_command output parses cleanly in walk_bench.parse_args", all_parsed, err_detail)


def test_hardening_and_regression_fixes() -> None:
    with tempfile.TemporaryDirectory(prefix="paired-hard-") as tmp:
        base = pathlib.Path(tmp)

        # 1. Hidden child process on Windows (CREATE_NO_WINDOW) + walk_bench.out capture.
        sub_dir = base / "sub_run"
        sub_dir.mkdir()
        captured_kwargs: dict = {}
        orig_run = pw.subprocess.run

        class _FakeCompleted:
            returncode = 0

        def _spy_run(cmd, **kwargs):
            captured_kwargs.clear()
            captured_kwargs.update(kwargs)
            stdout_f = kwargs.get("stdout")
            if stdout_f is not None:
                stdout_f.write("captured via spy\n")
            return _FakeCompleted()

        pw.subprocess.run = _spy_run
        try:
            rc_spy = pw._run_walk_bench_subprocess(["python", "walk_bench.py"], sub_dir)
        finally:
            pw.subprocess.run = orig_run

        want_flag = getattr(subprocess, "CREATE_NO_WINDOW", 0)
        check(
            "default subprocess runner uses CREATE_NO_WINDOW (on Windows), DEVNULL stdin, STDOUT->walk_bench.out",
            rc_spy == 0
            and captured_kwargs.get("stdin") == subprocess.DEVNULL
            and captured_kwargs.get("stderr") == subprocess.STDOUT
            and (captured_kwargs.get("creationflags") == want_flag if want_flag else "creationflags" not in captured_kwargs)
            and (sub_dir / "walk_bench.out").read_text(encoding="utf-8").strip() == "captured via spy",
            str(captured_kwargs),
        )

        real_dir = base / "real_sub"
        real_dir.mkdir()
        rc_real = pw._run_walk_bench_subprocess(
            [sys.executable, "-c", "import sys; print('wb-stdout'); print('wb-stderr', file=sys.stderr)"],
            real_dir,
        )
        wb_out = (real_dir / "walk_bench.out").read_text(encoding="utf-8")
        check(
            "_run_walk_bench_subprocess captures both stdout and stderr into walk_bench.out",
            rc_real == 0 and "wb-stdout" in wb_out and "wb-stderr" in wb_out,
            repr((rc_real, wb_out)),
        )

        # 2. Corrupt paired_manifest.json -> INVALID (CORRUPT_MANIFEST, exit 2, comparison suppressed).
        d_corrupt = base / "corrupt_manifest"
        _build_6_run_set(d_corrupt, lambda _rid: {"fps": 60.0, "ups": 60.0})
        (d_corrupt / "paired_manifest.json").write_text("{not valid json", encoding="utf-8")
        s_corrupt = pw.summarize_dir(d_corrupt, pw.parse_args(["--summarize", str(d_corrupt)]))
        check(
            "corrupt paired_manifest.json -> INVALID (CORRUPT_MANIFEST, exit 2, comparison=None)",
            s_corrupt["status"] == "INVALID" and s_corrupt["valid"] is False and s_corrupt["exit_code"] == 2
            and s_corrupt["comparison"] is None
            and any("CORRUPT_MANIFEST" in r for r in s_corrupt["invalid_reasons"]),
            str((s_corrupt["status"], s_corrupt["exit_code"], s_corrupt["invalid_reasons"])),
        )

        (d_corrupt / "paired_manifest.json").write_text("[]", encoding="utf-8")
        s_nonobj = pw.summarize_dir(d_corrupt, pw.parse_args(["--summarize", str(d_corrupt)]))
        check(
            "non-object paired_manifest.json -> INVALID (CORRUPT_MANIFEST, exit 2)",
            s_nonobj["status"] == "INVALID" and s_nonobj["exit_code"] == 2
            and any("CORRUPT_MANIFEST" in r for r in s_nonobj["invalid_reasons"]),
            str(s_nonobj["invalid_reasons"]),
        )

        # 3. Unbalanced 3-run & non-alternating 4-run no-manifest dirs -> INVALID (INVALID_SCHEDULE, exit 2).
        d_unbal = base / "unbalanced_3"
        for rid in ("run_01_A", "run_02_B", "run_03_B"):
            write_synthetic_run(d_unbal / rid, fps=60.0, ups=60.0)
        s_unbal = pw.summarize_dir(d_unbal, pw.parse_args(["--summarize", str(d_unbal)]))
        check(
            "unbalanced 3-run no-manifest dir -> INVALID (INVALID_SCHEDULE, exit 2)",
            s_unbal["status"] == "INVALID" and s_unbal["valid"] is False and s_unbal["exit_code"] == 2
            and s_unbal["comparison"] is None
            and any("INVALID_SCHEDULE" in r for r in s_unbal["invalid_reasons"]),
            str((s_unbal["status"], s_unbal["invalid_reasons"])),
        )

        d_nonalt = base / "non_alternating_4"
        for rid in ("run_01_A", "run_02_B", "run_03_A", "run_04_B"):
            write_synthetic_run(d_nonalt / rid, fps=60.0, ups=60.0)
        s_nonalt = pw.summarize_dir(d_nonalt, pw.parse_args(["--summarize", str(d_nonalt)]))
        check(
            "non-alternating AB/AB 4-run no-manifest dir -> INVALID (INVALID_SCHEDULE, exit 2)",
            s_nonalt["status"] == "INVALID" and s_nonalt["valid"] is False and s_nonalt["exit_code"] == 2
            and any("INVALID_SCHEDULE" in r for r in s_nonalt["invalid_reasons"]),
            str((s_nonalt["status"], s_nonalt["invalid_reasons"])),
        )

        d_valid_nom = base / "valid_no_manifest_6"
        for rid in ("run_01_A", "run_02_B", "run_03_B", "run_04_A", "run_05_A", "run_06_B"):
            write_synthetic_run(d_valid_nom / rid, fps=60.0, ups=60.0)
        s_valid_nom = pw.summarize_dir(d_valid_nom, pw.parse_args(["--summarize", str(d_valid_nom)]))
        check(
            "valid 6-run AB/BA/AB no-manifest dir -> VALID, exit 0",
            s_valid_nom["status"] == "VALID" and s_valid_nom["valid"] is True and s_valid_nom["exit_code"] == 0,
            str((s_valid_nom["status"], s_valid_nom["invalid_reasons"])),
        )

        # 4. Nonexistent --summarize dir -> INVALID (exit 2) WITHOUT creating the directory on disk.
        missing_dir = base / "does_not_exist_at_all"
        proc_miss = subprocess.run(
            [sys.executable, str(BENCH / "paired_walk.py"), "--summarize", str(missing_dir), "--json"],
            capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=30,
        )
        d_miss = json.loads(proc_miss.stdout)
        check(
            "nonexistent --summarize dir exits 2 (INVALID) without creating directory",
            proc_miss.returncode == 2 and d_miss["status"] == "INVALID" and d_miss["valid"] is False
            and any("MISSING_DIRECTORY" in r for r in d_miss["invalid_reasons"])
            and not missing_dir.exists(),
            str((proc_miss.returncode, missing_dir.exists(), d_miss.get("invalid_reasons"))),
        )

        # 5. Non-finite (NaN / inf / -inf) CLI thresholds refused.
        for bad_argv in (
            ["--min-ups", "nan"],
            ["--min-ups", "inf"],
            ["--min-ups=-inf"],
            ["--fps-cap", "nan"],
            ["--fps-cap", "inf"],
            ["--goal-p99", "nan"],
            ["--goal-p99", "inf"],
            ["--min-fps-ratio", "nan"],
            ["--max-slow-pct", "nan"],
        ):
            check(f"CLI refuses non-finite {' '.join(bad_argv)}", refused(bad_argv))

        # 6. Unrounded threshold comparison: genuine 59.4996 UPS probe (rounds to 59.5) rejected at min_ups=59.5;
        #    58.7996 FPS (rounds to 58.8) rejected under fps_cap=60, min_fps_ratio=0.98.
        rd_ups_edge = base / "ups_59_4996"
        rd_ups_edge.mkdir(parents=True, exist_ok=True)
        dt_edge_ms = (595.0 / 59.4996) * 1000.0 / 600.0
        probe_edge = {
            "frames": [make_probe_frame(dt_edge_ms, 10000 + int(round((i / 600.0) * 595))) for i in range(601)],
            "engine": {"driver": "d3d12", "render_thread": "separate"},
        }
        (rd_ups_edge / "probe.json").write_text(json.dumps(probe_edge), encoding="utf-8")
        s_edge = wb.summarize(probe_edge)
        s_edge.update({
            "status": "PASS", "valid": True, "diagnostic": False, "qualifies_production": True,
            "validation": {"valid": True, "status": "PASS", "reasons": []},
            "run": {"route": "short", "view": "window", "client_quit": True, "client_exit_code": 0},
        })
        (rd_ups_edge / "summary.json").write_text(json.dumps(s_edge, indent=1), encoding="utf-8")
        (rd_ups_edge / "settings.cfg").write_text("[graphics]\n\nhold_ups=true\n", encoding="utf-8")
        (rd_ups_edge / "godot.log").write_text(f"D3D12 12_0\n{ZENITH_PROFILE_LINE}\n", encoding="utf-8")
        r_ups_edge = _eval_one(rd_ups_edge, pw.GateConfig(min_ups=59.5))
        check(
            "unrounded UPS 59.4996 rejected at min_ups=59.5 despite display rounding to 59.5",
            r_ups_edge["metrics"]["ups"] == 59.5 and not r_ups_edge["valid"]
            and any("UPS_BELOW_THRESHOLD" in x and "59.4996" in x for x in r_ups_edge["invalid_reasons"]),
            str((r_ups_edge["metrics"]["ups"], r_ups_edge["valid"], r_ups_edge["invalid_reasons"])),
        )

        rd_fps_edge = base / "fps_58_7996"
        write_synthetic_run(rd_fps_edge, fps=58.7996, ups=60.0, n_frames=601, fps_cap_line="fps_cap=60")
        r_fps_edge = _eval_one(rd_fps_edge, pw.GateConfig())
        check(
            "unrounded FPS 58.7996 rejected at fps_cap=60 ratio=0.98 despite display rounding to 58.8",
            r_fps_edge["metrics"]["fps"] == 58.8 and not r_fps_edge["valid"]
            and any("FPS_BELOW_CAP" in x and "58.7996" in x for x in r_fps_edge["invalid_reasons"]),
            str((r_fps_edge["metrics"]["fps"], r_fps_edge["valid"], r_fps_edge["invalid_reasons"])),
        )


def test_p0_cold_cache_and_evidence_regressions() -> None:
    """Regression tests for Astra review findings:
    - P0 cold-cache validation & default-disabled opt-in (mocked deleter asserts 0 calls)
    - Real producer->consumer 59.4996 UPS precision preservation
    - Original-summary-present counterparts for backwards tick, missing ticks, single frame
    - Summary/probe frame-count and UPS consistency checks
    """
    import os
    import test_profile

    with tempfile.TemporaryDirectory(prefix="paired-p0-reg-") as tmp:
        base = pathlib.Path(tmp)
        cache_root = base / "disposable_cache_root"
        cache_root.mkdir()
        valid_first = cache_root / "valid_first"
        valid_first.mkdir()
        (valid_first / "keep.txt").write_text("keep-if-batch-invalid", encoding="utf-8")
        outside = base / "outside"
        outside.mkdir()
        (outside / "precious.txt").write_text("never-delete", encoding="utf-8")
        fake_repo = base / "fake_repo"
        (fake_repo / ".git").mkdir(parents=True)
        fake_repo_sub = fake_repo / "sub_cache"
        fake_repo_sub.mkdir()
        cwd_path = pathlib.Path.cwd().resolve()
        main_co = test_profile.main_checkout(pw.ROOT).resolve()

        # 1. Cold mode disabled by default unless explicitly opted in.
        check("CLI refuses --temp cold without --allow-cold-cache",
              refused(["--temp", "cold", "--cold-cache-dir", str(valid_first)]))
        check("CLI refuses --temp cold --allow-cold-cache without --cold-cache-root",
              refused(["--temp", "cold", "--allow-cold-cache", "--cold-cache-dir", str(valid_first)]))
        check("CLI refuses --temp cold --allow-cold-cache with blank --cold-cache-dir",
              refused(["--temp", "cold", "--allow-cold-cache", "--cold-cache-root", str(cache_root), "--cold-cache-dir", ""]))
        check("CLI refuses --temp cold --allow-cold-cache with dot --cold-cache-dir",
              refused(["--temp", "cold", "--allow-cold-cache", "--cold-cache-root", str(cache_root), "--cold-cache-dir", "."]))

        # 2. Every unsafe path rejected BEFORE any mutation using mocked deleter.
        deleted_calls: list[str] = []

        def spy_deleter(path: pathlib.Path) -> None:
            deleted_calls.append(str(path))

        junc_escape = cache_root / "junc_escape"
        junc_parent = cache_root / "junc_parent"
        safe_delete.make_link(junc_escape, outside)
        safe_delete.make_link(junc_parent, outside)
        try:
            unsafe_cases: list[tuple[str, list[str]]] = [
                ("blank string", [""]),
                ("whitespace string", ["   "]),
                ("single dot '.'", ["."]),
                ("double dot '..'", [".."]),
                ("relative subdir", ["sub_rel"]),
                ("filesystem root", [str(pathlib.Path(base.anchor))]),
                ("CWD itself", [str(cwd_path)]),
                ("ancestor of CWD", [str(cwd_path.parent)]),
                ("worktree ROOT", [str(pw.ROOT)]),
                ("main checkout", [str(main_co)]),
                ("subdir inside main checkout", [str(main_co / "art-src")]),
                ("inside synthetic git repo", [str(fake_repo_sub)]),
                ("home directory", [str(pathlib.Path.home())]),
                ("cache_root itself", [str(cache_root)]),
                ("sibling outside cache_root", [str(outside)]),
                ("junction escaping cache_root", [str(junc_escape)]),
                ("child under escaping junction parent", [str(junc_parent / "child")]),
                ("valid 1st + blank 2nd (atomic zero deletions)", [str(valid_first), ""]),
                ("valid 1st + dot 2nd (atomic zero deletions)", [str(valid_first), "."]),
                ("valid 1st + outside 2nd (atomic zero deletions)", [str(valid_first), str(outside)]),
                ("valid 1st + escaping junction 2nd (atomic zero deletions)", [str(valid_first), str(junc_escape)]),
            ]
            local_app = os.environ.get("LOCALAPPDATA")
            if local_app:
                unsafe_cases.append(("LOCALAPPDATA user cache", [str(pathlib.Path(local_app) / "Godot")]))
            app_data = os.environ.get("APPDATA")
            if app_data:
                unsafe_cases.append(("APPDATA user folder", [str(pathlib.Path(app_data) / "Factorio")]))

            for label, targets in unsafe_cases:
                deleted_calls.clear()
                raised = False
                try:
                    pw.clear_cold_caches(targets, cache_root=str(cache_root), deleter=spy_deleter)
                except ValueError:
                    raised = True
                except TypeError as exc:
                    raised = False
                    check(f"unsafe cold cache rejected ({label})", False, f"missing cache_root/deleter API: {exc}")
                    continue
                check(
                    f"unsafe cold cache rejected with zero deletions ({label})",
                    raised and not deleted_calls and (valid_first / "keep.txt").is_file() and (outside / "precious.txt").is_file(),
                    f"raised={raised}, calls={deleted_calls}",
                )

            # Reject cache_root inside checkout or equal to TEMP itself.
            for label, bad_root in (
                ("cache_root is ROOT", str(pw.ROOT)),
                ("cache_root is main checkout", str(main_co)),
                ("cache_root is temp dir itself", tempfile.gettempdir()),
                ("cache_root is filesystem root", str(pathlib.Path(base.anchor))),
                ("cache_root is blank", ""),
            ):
                deleted_calls.clear()
                raised = False
                try:
                    pw.clear_cold_caches([str(valid_first)], cache_root=bad_root, deleter=spy_deleter)
                except ValueError:
                    raised = True
                check(f"unsafe cache_root rejected with zero deletions ({label})",
                      raised and not deleted_calls, f"raised={raised}, calls={deleted_calls}")

            # Reject cache_root that is itself a junction pointing outside.
            root_is_link = base / "root_is_link"
            safe_delete.make_link(root_is_link, outside)
            try:
                deleted_calls.clear()
                raised = False
                try:
                    pw.clear_cold_caches([str(root_is_link / "sub")], cache_root=str(root_is_link), deleter=spy_deleter)
                except ValueError:
                    raised = True
                check("unsafe cache_root rejected with zero deletions (cache_root is junction)",
                      raised and not deleted_calls and (outside / "precious.txt").is_file(),
                      f"raised={raised}, calls={deleted_calls}")
            finally:
                if safe_delete.is_link(root_is_link):
                    safe_delete.remove_link(root_is_link)
        finally:
            for lk in (junc_escape, junc_parent):
                if safe_delete.is_link(lk):
                    safe_delete.remove_link(lk)

        # 3. Real producer->consumer 59.4996 UPS precision (NO extra_summary override).
        rd_594996 = base / "producer_594996"
        rd_594996.mkdir()
        dt_ms = (595.0 / 59.4996) * 1000.0 / 600.0
        frames_594996 = [make_probe_frame(dt_ms, 10000 + int(round((i / 600.0) * 595))) for i in range(601)]
        probe_594996 = {"frames": frames_594996, "engine": {"driver": "d3d12", "render_thread": "separate"}}
        (rd_594996 / "probe.json").write_text(json.dumps(probe_594996), encoding="utf-8")
        s_594996 = wb.summarize(probe_594996)
        s_594996.update({
            "status": "PASS", "valid": True, "diagnostic": False, "qualifies_production": True,
            "validation": {"valid": True, "status": "PASS", "reasons": []},
            "run": {"route": "short", "view": "window", "client_quit": True, "client_exit_code": 0},
        })
        (rd_594996 / "summary.json").write_text(json.dumps(s_594996, indent=1), encoding="utf-8")
        (rd_594996 / "settings.cfg").write_text("[graphics]\n\nhold_ups=true\n", encoding="utf-8")
        (rd_594996 / "godot.log").write_text(f"D3D12 12_0\n{ZENITH_PROFILE_LINE}\n", encoding="utf-8")
        r_594996 = _eval_one(rd_594996, pw.GateConfig(min_ups=59.5))
        check(
            "producer->consumer 59.4996 UPS rejected at min_ups=59.5",
            not r_594996["valid"]
            and any("UPS_BELOW_THRESHOLD" in x and "59.4996" in x for x in r_594996["invalid_reasons"]),
            str((s_594996.get("ups"), r_594996["valid"], r_594996["invalid_reasons"])),
        )

        # 4. Counterparts WITH original valid summary.json present (must all be INVALID!).
        rd_back_sum = base / "backwards_tick_with_summary"
        write_synthetic_run(rd_back_sum, fps=60.0, ups=60.0)
        p_back_s = json.loads((rd_back_sum / "probe.json").read_text(encoding="utf-8"))
        p_back_s["frames"][-1][11] = 5000
        (rd_back_sum / "probe.json").write_text(json.dumps(p_back_s), encoding="utf-8")
        r_back_s = _eval_one(rd_back_sum)
        check("backwards last server_tick WITH valid summary.json -> INVALID",
              not r_back_s["valid"] and any("UPS_MISSING" in x or "BACKWARDS_SERVER_TICK" in x for x in r_back_s["invalid_reasons"]),
              str(r_back_s["invalid_reasons"]))

        rd_mid_back_sum = base / "mid_backwards_tick_with_summary"
        write_synthetic_run(rd_mid_back_sum, fps=60.0, ups=60.0)
        p_mid_s = json.loads((rd_mid_back_sum / "probe.json").read_text(encoding="utf-8"))
        p_mid_s["frames"][100][11] = 5000
        (rd_mid_back_sum / "probe.json").write_text(json.dumps(p_mid_s), encoding="utf-8")
        r_mid_s = _eval_one(rd_mid_back_sum)
        check("backwards mid server_tick WITH valid summary.json -> INVALID",
              not r_mid_s["valid"] and any("UPS_MISSING" in x or "BACKWARDS_SERVER_TICK" in x for x in r_mid_s["invalid_reasons"]),
              str(r_mid_s["invalid_reasons"]))

        # The tick of the message handled last: it steps back briefly in sound walks (up to 47 ticks, 0.3 s).
        def _ticks_run(name: str, ticks: list[int], *, own_ups: bool = True) -> dict:
            rd = base / name
            write_synthetic_run(rd, n_frames=len(ticks))
            probe = {"frames": [make_probe_frame(1000.0 / 60.0, t) for t in ticks], "engine": {"driver": "d3d12", "render_thread": "separate"}}
            (rd / "probe.json").write_text(json.dumps(probe), encoding="utf-8")
            s = json.loads((rd / "summary.json").read_text(encoding="utf-8"))
            s["ups"] = wb.summarize(probe)["ups"] if own_ups else None
            (rd / "summary.json").write_text(json.dumps(s), encoding="utf-8")
            r = _eval_one(rd)
            r["test_ups"] = s["ups"]
            return r

        def _dip(ticks: list[int], at: int, frames: int, by: int) -> list[int]:
            return [t - by if at <= i < at + frames else t for i, t in enumerate(ticks)]

        steady = [10000 + i for i in range(600)]
        for name, ticks, own in (("dip_brief", _dip(steady, 300, 1, 15), True), ("dip_old_summary", _dip(steady, 300, 1, 15), False),
                                 ("dip_last_frame", _dip(steady, 599, 1, 3), True), ("dip_at_limit", _dip(steady, 300, 30, 60), True)):
            r_dip = _ticks_run(name, ticks, own_ups=own)
            check(f"brief step back of the tick -> VALID ({name})",
                  r_dip["valid"] and (not own or r_dip["test_ups"] is not None) and abs(r_dip["metrics"]["ups"] - 60.0) < 0.5,
                  str((r_dip["invalid_reasons"], r_dip["test_ups"], r_dip["metrics"].get("ups"))))
        for name, ticks in (("dip_too_far", _dip(steady, 300, 1, 62)), ("dip_too_long", [10279 if 300 <= i < 390 else t for i, t in enumerate(steady)]),
                            ("dip_never_back", _dip(steady, 300, 300, 200))):
            r_dip = _ticks_run(name, ticks)
            check(f"step back too far or too long -> INVALID, no UPS ({name})",
                  not r_dip["valid"] and r_dip["test_ups"] is None and any("BACKWARDS_SERVER_TICK" in x for x in r_dip["invalid_reasons"]),
                  str((r_dip["invalid_reasons"], r_dip["test_ups"])))
        slow = [10000 + int(i * 55 / 60) for i in range(600)]
        r_slow = _ticks_run("dip_slow_game", _dip(slow, 300, 1, 15))
        check("a 55 UPS game with a step back -> INVALID", any("UPS_BELOW_THRESHOLD" in x for x in r_slow["invalid_reasons"]), str(r_slow["invalid_reasons"]))
        # Messages waiting at the start (30 ticks behind for 60 frames) read as extra UPS from end to end.
        late_ok = _ticks_run("late_start", [t - (30 if i < 60 else 0) for i, t in enumerate(steady)])
        check("a counter that starts behind a 60 UPS game -> VALID", late_ok["valid"] and late_ok["metrics"]["ups"] > 62.0, str(late_ok["invalid_reasons"]))
        late_slow = _ticks_run("late_start_slow", [10000 + int(i * 57 / 60) - (30 if i < 60 else 0) for i in range(600)])
        check("a counter that starts behind can't hide a 57 UPS game -> INVALID",
              late_slow["metrics"]["ups"] > 59.5 and any("UPS_BELOW_THRESHOLD" in x and "caught up" in x for x in late_slow["invalid_reasons"]),
              str((late_slow["metrics"]["ups"], late_slow["invalid_reasons"])))

        rd_notick_sum = base / "no_tick_col_with_summary"
        write_synthetic_run(rd_notick_sum, fps=60.0, ups=60.0)
        (rd_notick_sum / "probe.json").write_text(json.dumps({"frames": [[16.667, 0.0, 0.0] for _ in range(360)]}), encoding="utf-8")
        r_notick_s = _eval_one(rd_notick_sum)
        check("missing server_tick column WITH valid summary.json -> INVALID",
              not r_notick_s["valid"] and any("UPS_MISSING" in x or "MISSING_SERVER_TICKS" in x for x in r_notick_s["invalid_reasons"]),
              str(r_notick_s["invalid_reasons"]))

        rd_one_sum = base / "one_frame_with_summary"
        write_synthetic_run(rd_one_sum, fps=60.0, ups=60.0)
        (rd_one_sum / "probe.json").write_text(json.dumps({"frames": [make_probe_frame(16.667, 10000)]}), encoding="utf-8")
        r_one_s = _eval_one(rd_one_sum)
        check("single-frame probe WITH valid summary.json -> INVALID",
              not r_one_s["valid"]
              and any("UPS_MISSING" in x or "INSUFFICIENT_PROBE_FRAMES" in x or "SUMMARY_FRAME_COUNT_MISMATCH" in x for x in r_one_s["invalid_reasons"]),
              str(r_one_s["invalid_reasons"]))

        # 5. Summary/probe frame-count and UPS mismatch rejected.
        rd_fcount = base / "summary_frame_count_mismatch"
        write_synthetic_run(rd_fcount, fps=60.0, ups=60.0, extra_summary={"frames": 999})
        r_fcount = _eval_one(rd_fcount)
        check("summary frame count mismatch vs probe -> INVALID",
              not r_fcount["valid"] and any("SUMMARY_FRAME_COUNT_MISMATCH" in x for x in r_fcount["invalid_reasons"]),
              str(r_fcount["invalid_reasons"]))

        rd_ups_mm = base / "summary_ups_mismatch"
        write_synthetic_run(rd_ups_mm, fps=60.0, ups=60.0, extra_summary={"ups": 58.0})
        r_ups_mm = _eval_one(rd_ups_mm)
        check("summary UPS mismatch vs probe -> INVALID",
              not r_ups_mm["valid"] and any("SUMMARY_UPS_MISMATCH" in x for x in r_ups_mm["invalid_reasons"]),
              str(r_ups_mm["invalid_reasons"]))


def test_followup_verdict_and_nested_git_safeguards() -> None:
    """Astra follow-up regressions: raw goal metrics, diagnostic separation, nested .git cold-cache block, view_radius."""
    with tempfile.TemporaryDirectory(prefix="paired-followup-") as tmp:
        base = pathlib.Path(tmp)

        # 2A. Stale summary vs mutated raw frames (total time, ticks, and count identical, raw p99 = 25.00 ms).
        d_stale = base / "stale_summary_set"
        sched = pw.build_schedule(3)
        runs_stale = []
        for idx, side in enumerate(sched, 1):
            rid = f"run_{idx:02d}_{side}"
            rd = d_stale / rid
            rd.mkdir(parents=True)
            dt_base = 1000.0 / 60.0
            frames = [make_probe_frame(dt_base, 10000 + i) for i in range(601)]
            probe_orig = {"frames": [list(fr) for fr in frames], "engine": {"driver": "d3d12", "render_thread": "separate"}}
            s_orig = wb.summarize(probe_orig)
            s_orig.update({
                "status": "PASS", "valid": True, "diagnostic": False, "qualifies_production": True,
                "validation": {"valid": True, "status": "PASS", "reasons": []},
                "run": {"route": "short", "view": "window", "client_quit": True, "client_exit_code": 0},
            })
            if side == "B":
                for j in range(1, 11):
                    frames[j][0] = dt_base + (25.0 / 3.0)
                for j in range(11, 21):
                    frames[j][0] = dt_base - (25.0 / 3.0)
            probe_mut = {"frames": frames, "engine": {"driver": "d3d12", "render_thread": "separate"}}
            (rd / "probe.json").write_text(json.dumps(probe_mut), encoding="utf-8")
            (rd / "summary.json").write_text(json.dumps(s_orig, indent=1), encoding="utf-8")
            (rd / "settings.cfg").write_text("[graphics]\n\nhold_ups=true\n", encoding="utf-8")
            (rd / "godot.log").write_text(f"D3D12 12_0\n{ZENITH_PROFILE_LINE}\n", encoding="utf-8")
            runs_stale.append(pw.evaluate_run(rd, {"run_id": rid, "index": idx, "pair": (idx + 1) // 2, "side": side, "label": side}, pw.GateConfig(goal_p99=16.67)))
        s_stale = pw.evaluate_set(runs_stale, schedule=sched, gates=pw.GateConfig(goal_p99=16.67))
        check(
            "stale summary with mutated raw frames (raw p99=25.00 vs summary 16.67) -> INVALID, never PASS",
            s_stale["status"] == "INVALID" and s_stale["valid"] is False and s_stale["exit_code"] == 2
            and any("SUMMARY_METRICS_MISMATCH" in x for x in s_stale["invalid_reasons"]),
            str((s_stale["status"], s_stale["exit_code"], s_stale["invalid_reasons"][:4])),
        )

        # 2B. Unrounded boundary precision: raw 16.674 ms must FAIL 16.67; exact 16.670 ms must PASS 16.67.
        for label, p99_val, expect_status, expect_met, expect_rc in (
            ("raw 16.674 ms fails goal 16.67", 16.674, "FAIL", False, 1),
            ("raw 16.670 ms passes goal 16.67", 16.670, "PASS", True, 0),
        ):
            d_bnd = base / f"bnd_{p99_val}"
            runs_bnd = []
            for idx, side in enumerate(sched, 1):
                rid = f"run_{idx:02d}_{side}"
                rd = d_bnd / rid
                write_synthetic_run(rd, fps=60.0, ups=60.0, p99_spike_ms=p99_val if side == "B" else 16.667, n_frames=360)
                runs_bnd.append(pw.evaluate_run(rd, {"run_id": rid, "index": idx, "pair": (idx + 1) // 2, "side": side, "label": side}, pw.GateConfig(goal_p99=16.67)))
            s_bnd = pw.evaluate_set(runs_bnd, schedule=sched, gates=pw.GateConfig(goal_p99=16.67))
            check(
                label,
                s_bnd["status"] == expect_status and s_bnd["exit_code"] == expect_rc
                and s_bnd["goal"] is not None and s_bnd["goal"]["met"] is expect_met,
                str((s_bnd["status"], s_bnd["exit_code"], s_bnd.get("goal"))),
            )

        # 2C. Diagnostic / mock / headless sets must NEVER return production PASS.
        for tag, extra_sum, cfg_meta in (
            ("diagnostic=true", {"diagnostic": True, "qualifies_production": False}, {"diagnostic": True}),
            ("mock=true", {"mock": True, "qualifies_production": False}, {"mock": True}),
            ("headless=true", {"headless": True, "qualifies_production": False}, {"headless": True}),
        ):
            d_diag = base / f"diag_{tag.split('=')[0]}"
            runs_diag = []
            for idx, side in enumerate(sched, 1):
                rid = f"run_{idx:02d}_{side}"
                rd = d_diag / rid
                write_synthetic_run(rd, fps=60.0, ups=60.0, extra_summary=extra_sum)
                runs_diag.append(pw.evaluate_run(rd, {"run_id": rid, "index": idx, "pair": (idx + 1) // 2, "side": side, "label": side}, pw.GateConfig(goal_p99=16.67)))
            s_diag_goal = pw.evaluate_set(runs_diag, schedule=sched, gates=pw.GateConfig(goal_p99=16.67), metadata={"config": cfg_meta})
            check(
                f"{tag} with --goal-p99 16.67 -> DIAGNOSTIC (not PASS, non-zero exit)",
                s_diag_goal["status"] == "DIAGNOSTIC" and s_diag_goal["qualifies_production"] is False
                and s_diag_goal["exit_code"] == 1
                and s_diag_goal["goal"] is not None and s_diag_goal["goal"].get("production_pass") is False,
                str((s_diag_goal["status"], s_diag_goal.get("qualifies_production"), s_diag_goal["exit_code"], s_diag_goal.get("goal"))),
            )
            s_diag_nogoal = pw.evaluate_set(runs_diag, schedule=sched, gates=pw.GateConfig(), metadata={"config": cfg_meta})
            check(
                f"{tag} without goal -> DIAGNOSTIC (qualifies_production=False)",
                s_diag_nogoal["status"] == "DIAGNOSTIC" and s_diag_nogoal["qualifies_production"] is False,
                str((s_diag_nogoal["status"], s_diag_nogoal.get("qualifies_production"))),
            )

        # 2D. Cold-cache nested .git safeguard (directory repo + worktree .git file + atomic list + link not followed).
        cache_root = base / "nested_git_root"
        valid_sib = cache_root / "valid_sib"
        valid_sib.mkdir(parents=True)
        (valid_sib / "keep.txt").write_text("ok", encoding="utf-8")

        child_git_dir = cache_root / "child_git_dir"
        (child_git_dir / "nested_repo" / ".git").mkdir(parents=True)
        child_git_file = cache_root / "child_git_file"
        (child_git_file / "nested_wt").mkdir(parents=True)
        (child_git_file / "nested_wt" / ".git").write_text("gitdir: ../somewhere\n", encoding="utf-8")

        outside_git = base / "outside_git_target"
        (outside_git / "repo" / ".git").mkdir(parents=True)
        child_with_link = cache_root / "child_with_link"
        child_with_link.mkdir(parents=True)
        link_to_git = child_with_link / "link_in"
        safe_delete.make_link(link_to_git, outside_git)
        deleted_calls: list[str] = []

        def spy_deleter(p: pathlib.Path) -> None:
            deleted_calls.append(str(p))

        try:
            for label, targets in (
                ("nested repo .git dir", [str(valid_sib), str(child_git_dir)]),
                ("nested worktree .git file", [str(valid_sib), str(child_git_file)]),
            ):
                deleted_calls.clear()
                raised = False
                try:
                    pw.clear_cold_caches(targets, cache_root=str(cache_root), deleter=spy_deleter)
                except ValueError:
                    raised = True
                check(
                    f"cold-cache rejects {label} atomically with zero deletions",
                    raised and not deleted_calls and (valid_sib / "keep.txt").is_file(),
                    f"raised={raised}, calls={deleted_calls}",
                )
            # Symlink/junction inside cache dir pointing to a repo outside must NOT be followed during .git scan.
            deleted_calls.clear()
            pw.clear_cold_caches([str(child_with_link)], cache_root=str(cache_root), deleter=spy_deleter)
            check(
                "cold-cache .git scan does not follow link/junction into external repo",
                deleted_calls == [str(child_with_link)] and (outside_git / "repo" / ".git").is_dir(),
                f"calls={deleted_calls}",
            )
        finally:
            if safe_delete.is_link(link_to_git):
                safe_delete.remove_link(link_to_git)

        # 3.3 view_radius capture and mismatch rejection.
        rd_vr_ok = base / "vr_match"
        write_synthetic_run(rd_vr_ok, fps=60.0, ups=60.0)
        (rd_vr_ok / "settings.cfg").write_text("[graphics]\n\nhold_ups=true\nview_radius=12\n", encoding="utf-8")
        p_ok = json.loads((rd_vr_ok / "probe.json").read_text(encoding="utf-8"))
        p_ok["world_view_radius"] = 12
        (rd_vr_ok / "probe.json").write_text(json.dumps(p_ok), encoding="utf-8")
        r_vr_ok = _eval_one(rd_vr_ok)
        check("view_radius match captured and valid",
              r_vr_ok["valid"] and r_vr_ok.get("requested_view_radius") == 12
              and r_vr_ok.get("effective_view_radius") == 12 and r_vr_ok.get("view_radius_mismatch") is False,
              str(r_vr_ok))

        rd_vr_bad = base / "vr_mismatch"
        write_synthetic_run(rd_vr_bad, fps=60.0, ups=60.0)
        (rd_vr_bad / "settings.cfg").write_text("[graphics]\n\nhold_ups=true\nview_radius=15\n", encoding="utf-8")
        p_bad = json.loads((rd_vr_bad / "probe.json").read_text(encoding="utf-8"))
        p_bad["world_view_radius"] = 10
        (rd_vr_bad / "probe.json").write_text(json.dumps(p_bad), encoding="utf-8")
        r_vr_bad = _eval_one(rd_vr_bad)
        check("view_radius mismatch rejected as INVALID",
              not r_vr_bad["valid"] and r_vr_bad.get("view_radius_mismatch") is True
              and any("VIEW_RADIUS_MISMATCH" in x for x in r_vr_bad["invalid_reasons"]),
              str((r_vr_bad["valid"], r_vr_bad.get("invalid_reasons"))))

        # Reviewer regressions: malformed over/stalls types do not raise or coerce; status/view strings downgrade to DIAGNOSTIC.
        for label, bad_over, bad_stalls in (
            ("string in summary.over", {"16.7": "bad", "33": 0, "50": 0}, None),
            ("bool in summary.over", {"16.7": True, "33": 0, "50": 0}, None),
            ("float in summary.stalls", None, {"100_300": 0.5, "over_300": 0}),
        ):
            rd_m = base / label.replace(" ", "_")
            extra = {}
            if bad_over is not None:
                extra["over"] = bad_over
            if bad_stalls is not None:
                extra["stalls"] = bad_stalls
            write_synthetic_run(rd_m, fps=60.0, ups=60.0, extra_summary=extra)
            r_m = _eval_one(rd_m)
            check(f"{label} -> SUMMARY_METRICS_MISMATCH (no ValueError)",
                  not r_m["valid"] and any("SUMMARY_METRICS_MISMATCH" in x for x in r_m["invalid_reasons"]),
                  str(r_m["invalid_reasons"]))

        for label, extra_str in (
            ("status=DIAGNOSTIC string", {"status": "DIAGNOSTIC"}),
            ("view=headless string", {"run": {"route": "short", "view": "headless", "client_quit": True, "client_exit_code": 0}}),
            ("view=mock string", {"run": {"route": "short", "view": "mock", "client_quit": True, "client_exit_code": 0}}),
        ):
            rd_s = base / label.replace(" ", "_").replace("=", "_")
            write_synthetic_run(rd_s, fps=60.0, ups=60.0, extra_summary=extra_str)
            r_s = _eval_one(rd_s)
            check(f"{label} -> qualifies_production=False",
                  r_s["qualifies_production"] is False and r_s["diagnostic"] is True,
                  str((r_s["status"], r_s["diagnostic"], r_s["qualifies_production"])))


def main() -> int:
    test_schedule_and_cli()
    test_dry_run_command_structure()
    test_valid_6_run_set_and_summarize_parity()
    test_invalid_run_voids_entire_set()
    test_fps_cap_parsing()
    test_ups_and_fps_boundaries()
    test_probe_anomalies_logs_and_recovery()
    test_cold_cache_junction_safety_and_wb_compat()
    test_hardening_and_regression_fixes()
    test_p0_cold_cache_and_evidence_regressions()
    test_followup_verdict_and_nested_git_safeguards()
    print("all passed" if not FAILURES else f"{len(FAILURES)} failed: {', '.join(FAILURES)}", flush=True)
    return 1 if FAILURES else 0


if __name__ == "__main__":
    sys.exit(main())
