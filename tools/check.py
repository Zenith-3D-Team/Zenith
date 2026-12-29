#!/usr/bin/env python3
"""The fast checks for what changed: picks them from the files changed against a base commit, runs
them, and logs how long each took.

    python tools/check.py                    against where this branch left main, uncommitted work too
    python tools/check.py --base HEAD~3      against another commit
    python tools/check.py --list             say what would run, run nothing
    python tools/check.py --ui _terrain,_belt_paths   and those sections of the UI test
    python tools/check.py --done             the change is finished: the slower checks for it as well
                                             (the whole UI test, model loading, model textures)
    python tools/check.py --all              every fast suite, whatever changed, then a pass/fail table:
                                             the Lua suites, the mock's, gdparse, the models' check
    python tools/check.py --all godot        the headless Godot tests CI's ui job runs (UI test, fuzz,
                                             decoratives, mods' files, add-ons, VR, model loading)
    python tools/check.py --all both         both, fast ones first
    python tools/check.py --area belts,inserters --fast -j auto
                                             targeted area run, skip slow suites, parallel-safe first
    python tools/check.py --list-areas       list all 16 system areas and check counts
    python tools/check.py --name "belt_g*"   run checks matching name/glob
    python tools/check.py                    the checks for what changed; of the bridge suite and the launcher's only what the
                                             change can reach (tools/mod_tests/bridge_cover.py; --done runs all of both)
    python tools/check.py --downstream       also run downstream consumer checks for shared files
    python tools/check.py --bridge-only <sl> pass --only <slices> to test_bridge during iteration
    python tools/check.py --done --beside-window   run gently beside a belt window test: every child at idle
                                             priority, on the last quarter of the cores, one check at a time, time limits
                                             doubled (automatic while art-src/alt/runs/window.lock is held by a
                                             live process; --no-beside turns that off)
    python tools/check.py --keep-going       run every check even after a failure
    python tools/check.py --done --stop-on-fail   stop at the first failure here too
    python tools/check.py --full-speed       don't follow the owner's Agent Board (only when the owner asked)

While the owner's Agent Board runs on this PC, a run follows it (tools/check_pace.py): with the owner at the PC one check
runs at a time, at idle priority on the last cores with time limits times three (timing checks, `serial`, keep normal
priority and all cores), and no check starts while a performance test measures. Without a board nothing changes.
In the public source some checks have nothing to check, because what they are for isn't published: they are skipped, each with a
line that says so. Every other file that is missing is a failure.
A check that passed but left a part out (no Factorio install, say) prints a line "NOT RUN: ...": it stands under the check, in
--all's table and in the last line; the exit code stays 0.
Exit code: 0 all passed, 1 a check failed, 75 the owner's test lock before any check ran, 2 locked after some had passed.

See docs/TESTING-CHEAT-SHEET.md for when to use check.py vs targeted sub-runners vs real Factorio.

The quick everyday runs (plain, --fast, --area, --name) stop at the first failure (--stop-on-fail, after the one
retry): nothing more starts, running checks are ended with all they started, the rest are listed as NOT RUN.
--done and --all run everything, for the full list. Checks that failed last time (art-src/check-logs/last-failed.json)
run first either way.

Nothing here starts Factorio or opens a window. In the default mode a check that fails is run once
more; passing then, it is reported as flaky and doesn't fail the run. --all runs each once: a
failure is a failure (CI runs it so), and each check's whole output goes to --logs (default
art-src/check-logs/ in the main checkout). Godot checks have a time limit and also fail on a
SCRIPT ERROR, which a test's exit code can't show. Each check's time and result go to
art-src/check-log.jsonl in the main checkout (git-ignored, one log for every worktree). On GitHub
Actions the table also goes to the job's summary ($GITHUB_STEP_SUMMARY), and each failure is an
error annotation naming the check.

Each Godot run writes its own log, art-src/check-logs/<check>.godot.log (`--log-file`), never the
Zenith project's user://logs/ (%APPDATA%/Godot/app_userdata/Zenith/logs), which keeps the player's own logs.

Godot (4.8 only, see godot_path()): $GODOT, else our 4.8 build in the main checkout's
art-src/godot-build/out/4.8*/, else a `godot` on PATH, under ~/Tools/Godot or winget's that reports 4.8.
Python: this checkout's .venv, else the main checkout's, else the one running this.
"""
from __future__ import annotations

import argparse
import concurrent.futures
import fnmatch
import glob
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import threading
import time

# A FAIL line can hold any character: on Windows, output to a file or pipe is in the system's code page,
# and one character it lacks stopped the run with UnicodeEncodeError.
sys.stdout.reconfigure(errors="backslashreplace")

REPO = pathlib.Path(__file__).resolve().parents[1]
if str(REPO / "tools") not in sys.path:
    sys.path.insert(0, str(REPO / "tools"))
import check_pace  # noqa: E402
import stop_on  # noqa: E402
import test_telemetry  # noqa: E402

_IO_LOCK = threading.Lock()
# Seconds; the tests' own watchdog (client/tests/test_watchdog.gd, 300 s) stops them first and says so.
GODOT_LIMIT = 360
# Every check's output read as UTF-8 (a FAIL line can hold any character), and printed as it comes.
CHILD_ENV = {**os.environ, "PYTHONIOENCODING": "utf-8", "PYTHONUNBUFFERED": "1"}


# --- running beside a window test (belt_truth.py's window run is INVALID under 59 UPS / over 1% slow frames) ---
BESIDE = {"on": False, "cores": 0}
DRAIN_S = 10.0  # for a killed check's last output: a program it started may hold the pipe
IDLE_PRIORITY, NORMAL_PRIORITY = 0x00000040, 0x00000020
CREATE_SUSPENDED = 0x00000004


def window_lock_held(main: pathlib.Path) -> bool:
    """True when art-src/alt/runs/window.lock exists and a pid inside it is alive (same test as belt_truth_run). Not while
    headless commands share it ("perf-shared", with_lock.py): no window test runs then, and one of its pids may be the
    with_lock.py that started this very run, which so ran beside itself, one check at a time."""
    lock = main / "art-src" / "alt" / "runs" / "window.lock"
    try:
        text = lock.read_text(errors="replace")
    except OSError:
        return False
    if text.startswith("perf-shared"):
        return False
    pids = [int(w) for w in text.replace("\n", " ").split() if w.isdigit()]
    for pid in pids:
        try:
            out = subprocess.run(["tasklist", "/FI", f"PID eq {pid}", "/NH"], capture_output=True, text=True).stdout
        except OSError:
            return True
        if str(pid) in out.split():
            return True
    return False


def set_beside(cores: int) -> None:
    """Gentle mode: children at idle priority on the last `cores` logical cores (0 = a quarter)."""
    total = os.cpu_count() or 1
    BESIDE["on"] = True
    BESIDE["cores"] = cores if 0 < cores < total else max(1, total // 4)


def _limit_affinity(pid: int, n: int) -> None:
    if sys.platform != "win32":
        return
    import ctypes
    total = os.cpu_count() or 1
    mask = ((1 << n) - 1) << (total - n)  # the last n cores: a window run's threads like the first ones
    k32 = ctypes.windll.kernel32
    k32.OpenProcess.restype = ctypes.c_void_p
    k32.OpenProcess.argtypes = [ctypes.c_uint32, ctypes.c_int, ctypes.c_uint32]
    k32.SetProcessAffinityMask.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
    k32.CloseHandle.argtypes = [ctypes.c_void_p]
    handle = k32.OpenProcess(0x0200 | 0x0400, False, pid)  # SET_INFORMATION | QUERY_INFORMATION
    if handle:
        k32.SetProcessAffinityMask(handle, mask)
        k32.CloseHandle(handle)


def _say(line: str) -> None:
    with _IO_LOCK:
        print(line, flush=True)


class Ended(Exception):
    """--stop-on-fail ended this check while it ran: it has no result."""


class StopOnFail:
    """One run's --stop-on-fail: after fail() nothing more starts and what runs is ended, its whole process tree."""

    def __init__(self, on: bool) -> None:
        self.on = on
        self.by = ""  # the check that failed first
        self.notes: dict[str, str] = {}  # NOT RUN check -> why, where it had started
        self._lock = threading.Lock()
        self._trees: set = set()

    def add(self, tree) -> None:
        with self._lock:
            self._trees.add(tree)
            if self.by:
                tree.end()

    def remove(self, tree) -> None:
        with self._lock:
            self._trees.discard(tree)
            tree.close()

    def end_all(self) -> None:
        with self._lock:
            for tree in self._trees:
                tree.end()

    def fail(self, name: str) -> None:
        if not self.on:
            return
        with self._lock:
            if self.by:
                return
            self.by = name
        PACER.stop()
        _say(f"{name} failed: stopping here (--keep-going runs the rest)")
        self.end_all()


STOP = StopOnFail(False)  # main() makes the run's own


def stops_on_fail(args) -> bool:
    return bool(args.stop_on_fail or not (args.keep_going or args.done or args.all))


def _last_failed_path() -> pathlib.Path:
    return main_checkout() / "art-src" / "check-logs" / "last-failed.json"


def last_failed() -> set[str]:
    try:
        return set(json.loads(_last_failed_path().read_text(encoding="utf-8")))
    except (OSError, ValueError, TypeError):
        return set()


def keep_failed(results: list) -> None:
    """The names that failed, kept until they pass (a check that didn't run keeps its place)."""
    names = last_failed() - {c.name for c, result, *_ in results if result != "failed"}
    names |= {c.name for c, result, *_ in results if result == "failed"}
    try:
        path = _last_failed_path()
        path.parent.mkdir(parents=True, exist_ok=True)
        temp = path.with_suffix(f".{os.getpid()}.tmp")
        temp.write_text(json.dumps(sorted(names)), encoding="utf-8")
        os.replace(temp, path)
    except OSError:
        pass  # (only the next run's order)


def say_not_run(checks: list, results: list) -> None:
    ran = {c.name for c, *_ in results}
    left = [c.name for c in checks if c.name not in ran]
    print(f"stopped at the first failure ({STOP.by}): {len(left)} check(s) NOT RUN")
    for name in left:
        print(f"NOT RUN  {name}" + (f"  ({STOP.notes[name]})" if name in STOP.notes else ""))


PACER = check_pace.Pacer(on=False)  # main() makes the run's own


def _child_start(serial: bool, slowed: bool, pace: dict | None, env: dict) -> tuple[int, int, dict]:
    """(priority class, cores, environment) for a child; 0, 0: as this process is."""
    if BESIDE["on"]:
        return IDLE_PRIORITY, BESIDE["cores"], {**env, test_telemetry.PACE_ENV: "own"}
    if slowed:
        return IDLE_PRIORITY, pace["cores"], {**env, test_telemetry.GENTLE_ENV: "1"}
    own = PACER.full_speed or serial and PACER.on
    if own:
        env = {**env, test_telemetry.PACE_ENV: "own"}
    if own and test_telemetry.pace() is not None or PACER.left_slowed():  # (a child starts as its parent is, slowed or not)
        return NORMAL_PRIORITY, os.cpu_count() or 1, env
    return 0, 0, env


def _start_child(command, flags: int, cores: int, tree=None, **kwargs) -> subprocess.Popen:
    """Popen with a priority class and, `cores` > 0, its cores. Those are set before its first instruction: a program that
    starts another at once (a venv's Python, Godot's console exe) would hand it this process's own, so a timing check
    started by a slowed check.py kept its few cores. `tree` (stop_on.Tree): it and all it starts, to end together."""
    if sys.platform != "win32":
        if tree is None:
            return subprocess.Popen(command, **kwargs)
        proc = subprocess.Popen(command, **tree.popen_args(), **kwargs)
        tree.add(proc)
        return proc
    if not cores and tree is None:
        return subprocess.Popen(command, creationflags=flags, **kwargs)
    import ctypes
    proc = subprocess.Popen(command, creationflags=flags | CREATE_SUSPENDED, **kwargs)
    try:
        if tree is not None:
            tree.add(proc)
        if cores:
            _limit_affinity(proc.pid, cores)
        status = ctypes.WinDLL("ntdll").NtResumeProcess(ctypes.c_void_p(int(proc._handle)))
        if status != 0:
            raise OSError(f"the check's process couldn't be started ({status & 0xffffffff:#x})")
    except BaseException:
        proc.kill()
        raise
    return proc


def run_child(command, limit: int, serial: bool = False, marks: dict | None = None, env: dict = CHILD_ENV):
    """subprocess.run(capture_output, text, UTF-8, timeout) that starts the child as the run's pace says: beside a window
    test, or gently, at idle priority on the last cores (its threads inherit both). Limits are doubled beside a window
    test, and three times as long for a check slowed at its start or while it runs (`marks["gentle"]` is set then). A
    timing check (`serial`) is never slowed. Raises TimeoutExpired, or Ended when --stop-on-fail ended it."""
    never = BESIDE["on"] or serial
    pace = PACER.pace()
    slowed = not never and PACER.gentle(pace)
    flags, cores, env = _child_start(serial, slowed, pace, env)
    tree = stop_on.Tree() if STOP.on else None
    extra = {} if tree is None else {"tree": tree}
    proc = _start_child(command, flags, cores, cwd=REPO, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                        encoding="utf-8", errors="replace", env=env, **extra)
    if tree is not None:
        STOP.add(tree)
    start = time.monotonic()
    out = err = None
    try:
        while out is None:
            slowed = slowed or not never and PACER.gentle(PACER.pace())
            allowed = limit * (2 if BESIDE["on"] else check_pace.GENTLE_LIMITS if slowed else 1)
            left = start + allowed - time.monotonic()
            try:
                out, err = proc.communicate(timeout=max(0.0, min(left, check_pace.LOOK_S)))
            except subprocess.TimeoutExpired as e:
                if tree is not None and tree.ended:
                    raise Ended from e
                if left <= check_pace.LOOK_S and (slowed or never or not PACER.gentle(PACER.pace())):
                    if tree is not None:
                        tree.end()
                        tree.ended = False  # (the time limit's end, a result like any other)
                    proc.kill()
                    try:
                        out, _ = proc.communicate(timeout=DRAIN_S)
                    except subprocess.TimeoutExpired as late:
                        out = late.output
                    raise subprocess.TimeoutExpired(command, allowed, output=out) from e
    except BaseException:
        if tree is not None:
            tree.end()
        proc.kill()
        raise
    finally:
        if tree is not None:
            STOP.remove(tree)
        if marks is not None and slowed:
            marks["gentle"] = True
    if tree is not None and tree.ended:
        raise Ended
    return subprocess.CompletedProcess(command, proc.returncode, out, err)


def git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=REPO, capture_output=True, text=True, encoding="utf-8", check=True).stdout.strip()


def main_checkout() -> pathlib.Path:
    """The main checkout, also from a worktree (git's common folder is its .git)."""
    return pathlib.Path(git("rev-parse", "--path-format=absolute", "--git-common-dir")).parent


def python_path() -> str:
    for root in (REPO, main_checkout()):
        for rel in ("Scripts/python.exe", "bin/python"):
            p = root / ".venv" / rel
            if p.exists():
                return str(p)
    return sys.executable


# Zenith runs on Godot 4.8 only: every tool that starts Godot finds it through godot_path() below.
GODOT_SERIES = "4.8"
GODOT_MISSING = ("Godot 4.8 not found: set $GODOT to a Godot 4.8 console binary, or build ours into "
                 "art-src/godot-build/out/4.8-clang/ of the main checkout (tools/godot/build_template.ps1).")
_GODOT_FOUND: dict = {}


def godot_version(exe: str) -> str:
    """What `exe --version` prints (e.g. 4.8.stable.zenith.6b1d9928d), or "" when it doesn't run."""
    try:
        out = subprocess.run([exe, "--version"], capture_output=True, text=True, timeout=60).stdout
    except (OSError, subprocess.SubprocessError):
        return ""
    lines = [line.strip() for line in out.splitlines() if line.strip()]
    return lines[-1] if lines else ""


def is_godot_series(version: str) -> bool:
    return version == GODOT_SERIES or version.startswith(GODOT_SERIES + ".")


def own_godot_builds() -> list[str]:
    """Our 4.8 editor builds (art-src/godot-build/out/4.8*/), this checkout's then the main checkout's."""
    found: list[str] = []
    for root in dict.fromkeys((REPO, main_checkout())):
        out = root / "art-src" / "godot-build" / "out"
        for folder in sorted(out.glob(GODOT_SERIES + "*")):
            for pattern in ("godot_editor_*_console.exe", "godot.*.editor.*"):
                found += [str(p) for p in sorted(folder.glob(pattern)) if p.is_file()]
    return found


def _find_godot() -> str | None:
    own = own_godot_builds()
    if own:
        return own[0]
    others = [shutil.which("godot"), shutil.which("godot4")]
    others += sorted(glob.glob(os.path.expanduser("~/Tools/Godot/Godot_*_console.exe")), reverse=True)
    others += sorted(glob.glob(os.path.expandvars(
        r"%LOCALAPPDATA%\Microsoft\WinGet\Packages\GodotEngine*\*console.exe")), reverse=True)
    for exe in dict.fromkeys(e for e in others if e):
        if is_godot_series(godot_version(exe)):  # never an older engine that happens to be installed
            return exe
    return None


def godot_path() -> str | None:
    """$GODOT, else our 4.8 build, else a 4.8 found on PATH / ~/Tools/Godot / winget; None without one."""
    given = os.environ.get("GODOT")
    if given:
        return given
    if "exe" not in _GODOT_FOUND:
        _GODOT_FOUND["exe"] = _find_godot()
    return _GODOT_FOUND["exe"]


def godot_log(name: str, logs: pathlib.Path | None = None) -> list[str]:
    """`--log-file` for one Godot run: Godot opens its log before any script runs, so only the command line
    keeps a test's log out of the project's user://logs/, where it would rotate the player's own logs away.
    Absolute: Godot reads a relative --log-file from the user folder."""
    folder = (logs or main_checkout() / "art-src" / "check-logs").resolve()  # a relative path is user://'s
    folder.mkdir(parents=True, exist_ok=True)
    return ["--log-file", str(folder / (name.replace(" ", "_").replace("/", "_") + ".godot.log"))]


def changed_files(base: str) -> list[str]:
    """Committed since `base`, changed in the working tree and new, as paths from the repo's root. New .uid files don't count:
    Godot's import makes them for scripts that came without one, and in every fresh worktree the ones of three belt tests
    started eleven belt checks whatever had changed."""
    files = set(git("diff", "--name-only", base).splitlines())
    files |= {f for f in git("ls-files", "--others", "--exclude-standard").splitlines() if not f.endswith(".uid")}
    return sorted(f for f in files if f)


def default_base() -> str:
    for ref in ("main", "origin/main"):
        try:
            return git("merge-base", "HEAD", ref)
        except subprocess.CalledProcessError:
            continue
    raise SystemExit("no main branch to compare with: pass --base <commit>")


SYSTEM_AREAS: dict[str, str] = {
    "bridge": "Factorio 2.1 Lua bridge mod, fake API, event guards, data stage",
    "protocol": "5-place wire protocol sync, binary frames, packet fuzzers, decoders",
    "belts": "Belt simulation, native twins, lattice, drawing, splitters, replay/truth tools",
    "inserters": "Inserter arm IK, swing, native pose/ingest, resting arm regions",
    "movers": "Vehicles, trains, rolling stock, robots, rail heights, turret ranges",
    "world": "Chunk streaming, ground height, cliffs, pipes, decoratives, nature, world state",
    "lod": "Distant Horizon quadtree, far chunk gather/merge caches, zoom/char LODs",
    "render": "Shaders, materials, lighting, shadows, render-thread sync, upscalers, contact shade",
    "ui": "Factorio-style HUD, machine screens, tooltips, icons, map/territory, Alt-mode",
    "menu": "Front end, boot screen, shader refresh/warmup, settings, keybindings, quit trace",
    "audio": "Sound bank decoding, caching, pools, open/world/item/utility/combat sounds",
    "models": "3D .glb pack loading, geometry/budget checks, textures, caps, previews",
    "addons": "Add-on host/API, immersive enemies native sims, mod files/graphics",
    "net": "Mock UDP server, TCP relay, multiplayer bridge load, UPS governor",
    "perf": "Frame budgets, worker job pool, CPU/GPU microbenchmarks, native speedup checks",
    "tools": "Check registry, release packaging, leak scan, safe delete, code health, logs",
}

SLOW_CHECKS: set[str] = {
    "test_bridge",
    "test_bridge --binary",
    "ui_test",
    "belt_sim_native_test",
    "model_load_test",
    "model_packs_test",
    "test_quit_trace",
    "inserter_loop_native_test",
    "inserter_ingest_native_test",
    "test_bridge_load",
    "factorio_keys_test",
    "model_preview_test",
    "chunk_streaming_test",
    "fluids_burner_scan_test",
    "megabase_prio_test",
}

# Checks that must run strictly one-by-one on a quiet CPU (wall-clock timing thresholds, known CPU-load
# flakers, socket/multi-process suites, or Godot tests mutating user:// or Settings without TestEnv.isolate).
SERIAL_CHECKS: set[str] = {
    # Wall-clock timing / speedup assertions
    "alt_perf_test",
    "anim_sweep_perf_test",
    "belt_v2_worker_cost_test",
    "bridge_coalesce_scan_test",
    "bridge_fuzz_test",
    "chunk_build_native_test",
    "core_split_test",
    "core_split_test off",
    "hover_first_build_test",
    "inserter_ingest_native_test",
    "item_scene_reads_test",
    "job_pool_test",
    "lod_cache_invalidate_test",
    "lod_mesher_test",
    "main_cores_test",
    "model_load_test",
    "model_make_steps_test",
    "mover_burst_perf_test",
    "rail_avoid_test",
    "slots_lag_test",
    "sound_decode_test",
    "stutter_probe_reads_test",
    "test_formal_suite",
    # Load-sensitive / socket / multi-process suites
    "ui_test",
    "megabase_prio_test",
    "mover_skip_still_test",
    "fluids_burner_scan_test",
    "dh_sections_test",
    "render_sync_check --run",
    "test_quit_trace",
    "test_godot_logs",
    "test_relay",
    "test_bridge_load",
    "test_mock_server",
    "test_mock_fuzz",
    "test_test_profile",
    "test_tool_profiles",
    "test_belt_truth_lock",
    # Non-isolated user:// or Settings.* Godot tests
    "autosave_indicator_test",
    "belt_hsw_test",
    "belt_lines_v2_gpu_test",
    "belt_replay_lockstep_test",
    "biter_ragdoll_native_test",
    "boot_skip_menu_e2e_test",
    "boot_skip_real_test",
    "cliff_fit_test",
    "decor_test",
    "factorio_keys_test",
    "factorio_keys_test --keys-defaults=old",
    "far_merge_cache_test",
    "hud_walk_spikes_test",
    "machine_plumes_test",
    "menu_core_native_test",
    "mod_files_test",
    "render_warm_match_test",
    "safe_delete_test",
    "server_first_test",
    "settings_wind_test",
    "sfx_native_test",
    "shader_refresh_test",
    "switches_test",
    "update_check_test",
    "upscaler_look_test",
    "acid_goo_native_test",
    "belt_band_sweep_test",
    "belt_clock_sync_test",
    "belt_lattice_stack_test",
    "biter_gore_native_test",
    "cliff_wall_test",
    "inserter_hand_stack_test",
    "inserter_rest_look_test",
    "robot_items_test",
}


class Check:
    """A single runnable check command."""

    def __init__(
        self,
        name: str,
        command: list[str],
        godot: bool = False,
        serial: bool | None = None,
        slow: bool | None = None,
        rerun: bool = True,
    ) -> None:
        self.name = name
        self.command = command
        self.rerun = rerun  # False: the same input always gives the same result, so a failure isn't run once more
        self.godot = godot
        self.serial = (name in SERIAL_CHECKS or name.startswith("ui_test")) if serial is None else serial
        self.slow = (name in SLOW_CHECKS) if slow is None else slow

    def __repr__(self) -> str:
        return f"Check(name={self.name!r}, command={self.command!r}, godot={self.godot!r})"

    def __eq__(self, other: object) -> bool:
        if not isinstance(other, Check):
            return NotImplemented
        return (self.name, self.command, self.godot) == (other.name, other.command, other.godot)


# In a test's args: the Zenith model pack's client arguments (tools/test_profile.py), nothing where it isn't found.
ZENITH_PACK = "@zenith-pack"


def _zenith_pack_args() -> list[str]:
    import test_profile

    return [a for a in test_profile.args_for("bare", REPO) if a.startswith(("--models-dir=", "--pack-cache="))]


class TestEntry:
    """One test or suite in the unified registry driving both plan() and all_checks()."""

    def __init__(
        self,
        name: str,
        kind: str,
        target: str = "",
        args: tuple[str, ...] = (),
        suite: str = "fast",
        triggers: tuple[str, ...] = (),
        done_only: bool = False,
        private: str = "",
        with_area: bool = False,
        areas: tuple[str, ...] = (),
        slow: bool | None = None,
        serial: bool | None = None,
        rerun: bool = True,
        window: bool = False,
    ) -> None:
        self.name = name
        self.rerun = rerun
        # It opens a window: never run from here, but every run it belongs to says that it is still to be done (not_here).
        self.window = window
        self.kind = kind
        self.target = target
        self.args = args
        self.suite = suite
        self.triggers = triggers
        self.done_only = done_only
        # A file it needs that isn't published ("tools/..."): in the public source, without it, the check is skipped (not_here).
        self.private = private
        # with_area: the files it triggers on still run their UI test area too (a focused test beside it).
        self.with_area = with_area
        self.areas = areas
        self.slow = (name in SLOW_CHECKS) if slow is None else slow
        self.serial = (name in SERIAL_CHECKS or name.startswith("ui_test")) if serial is None else serial

    def to_check(self, py: str, extra_args: tuple[str, ...] = ()) -> Check:
        if ZENITH_PACK in self.args:
            at = self.args.index(ZENITH_PACK)
            args = (*self.args[:at], *_zenith_pack_args(), *self.args[at + 1:])
        else:
            args = self.args
        if self.kind == "godot_scene":
            return Check(self.name, ["res://tests/" + self.target, *args, *extra_args], godot=True,
                         serial=self.serial, slow=self.slow)
        if self.kind == "godot_script":
            return Check(self.name, ["-s", "res://tests/" + self.target, *args, *extra_args], godot=True,
                         serial=self.serial, slow=self.slow)
        if self.kind == "gdparse":
            # All of them by a name each is longer than a command line may be on Windows (32,767 characters).
            return Check(self.name, [py, "tools/parse_scripts.py", *extra_args],
                         serial=self.serial, slow=self.slow)
        if self.kind == "models_check":
            return Check(self.name, [py, self.target, *extra_args], serial=self.serial, slow=self.slow)
        return Check(self.name, [py, self.target, *args, *extra_args], serial=self.serial, slow=self.slow, rerun=self.rerun)


def any_match(files: list[str], *patterns: str) -> bool:
    return any(fnmatch.fnmatch(f, p) for f in files for p in patterns)


def godot_scene(name: str, scene: str, *args: str) -> Check:
    return Check(name, ["res://tests/" + scene, *args], godot=True)


def godot_script(name: str, script: str, *args: str) -> Check:
    return Check(name, ["-s", "res://tests/" + script, *args], godot=True)


# The splitter crossing hints (BeltSim.split_hints) on their lab fixture, belt_sim.gd's: the one-tick wait the game made
# is reproduced from the bridge's hints (nothing off), missed without them (client/tests/belt_sim_replay.gd's header).
_SPLIT_WAIT = ("--", "res://tests/data/belt_sim_split_wait.json", "--gd", "--split-wake=off")
SPLIT_HINTS_ON = godot_script("belt_sim_replay split_wait hints on", "belt_sim_replay.gd", *_SPLIT_WAIT, "--split-hints=6", "--max-off=0")
SPLIT_HINTS_OFF = godot_script("belt_sim_replay split_wait hints off", "belt_sim_replay.gd", *_SPLIT_WAIT, "--min-off=1")
_WALK_BLOCK = ("--", "res://tests/data/belt_walk_block.json", "--gd")
_WALK_SIDE = ("--", "res://tests/data/belt_walk_side.json", "--gd")
_WALK_ALL = ("--belt-sim-walk=on", "--belt-sim-side-rule=on", "--belt-sim-side-limit=on")
_SPLIT_RESET = ("--", "res://tests/data/belt_split_reset.json", "--gd")
def _v2_fixture() -> str:
    """The belt truth fixture the v2 adapter test replays (git-ignored, in the main checkout: the test skips without it)."""
    try:
        return str(main_checkout() / "art-src" / "belt-fixtures" / "track-uncapped")
    except (OSError, subprocess.CalledProcessError):
        return "art-src/belt-fixtures/track-uncapped"


def _playback_args() -> tuple:
    """belt_v2_playback_test's fixture and its two sample files (tools/belt_playback_make.py), in the main checkout's
    art-src; the test skips that part without them."""
    try:
        art = main_checkout() / "art-src"
    except (OSError, subprocess.CalledProcessError):
        art = REPO / "art-src"
    files = [art / "belt-playback" / ("bus-stand-v2_save_e%d.zbp" % n) for n in (6, 1)]
    return ("--", str(art / "belt-fixtures" / "bus-stand-v2"), *map(str, files))


_V2_TRIGGERS = ("client/scripts/world/belt_v2_adapter.gd", "client/native/belt_sim/src/lines_v2*",
                "client/native/belt_sim/src/belt_lines_native*", "client/native/belt_sim/src/belt_lane_router_native*",
                "client/native/bin/*", "client/tests/belt_v2_*")
_WALK_TRIGGERS = ("client/scripts/world/belt_sim.gd", "client/native/belt_sim/**", "client/tests/belt_sim_replay*",
                  "client/tests/data/belt_walk_*")


# Issue #26's switch for one run: factorio_keys_test checks --keys-defaults=old on its own command line.
FACTORIO_KEYS_OLD = godot_script("factorio_keys_test --keys-defaults=old", "factorio_keys_test.gd", "--", "--keys-defaults=old")


# Not docs/PROTOCOL.md: its text is read by test_mock_server (its table of messages) and none of these.
_FAKE_BRIDGE = ("mod/*.lua", "mod/factorio-3d-bridge/info.json", "tools/mod_tests/fake_factorio.lua", "tools/protocol.py")
_MOD_LUA_TRIGGERS = (*_FAKE_BRIDGE, "tools/mod_tests/bridge_harness.py", "tools/mod_tests/bridge_swallowed.json", "tools/mod_tests/test_bridge.py", "tools/mod_tests/bridge_world/*",
                     "client/data/first_player.lua")  # (slice 93 runs its lines)
_MOCK_TRIGGERS = ("tools/mock*.py", "tools/test_mock*.py", "tools/protocol.py", "docs/PROTOCOL.md")
_MODEL_DONE_TRIGGERS = ("client/scripts/world/model_*.gd", "client/shaders/factorio_material*")
_UI_TRIGGERS = ("client/scripts/*", "client/tests/ui_test*", "client/tests/test_*")

# Tests intentionally excluded from --all godot (live-server probes or tests blocked by a client bug).
MANUAL: dict[str, str] = {
    "belt_quick_test.gd": "the client half of tools/quick_belts.py, which starts it with what the bridge sent (needs recordings)",
    "udp_burst_test.gd": "interactive UDP listener waiting on an external burst sender (--port/--timeout=30)",
    "tools/test_profile.py": "not a test: the test profile helper (tested by tools/test_test_profile.py)",
    "tools/test_telemetry.py": "not a test: live test telemetry emitter (tested by tools/test_test_telemetry.py)",
}

# Area rules mapping runtime files (including UI, menu, player, debug, fx, world, shaders) to
# targeted ui_test --only=<sections> checks when --ui and --done are not passed.
# Tuple: (check_name, patterns, ui_sections, always_run). Narrower areas come before broad ones;
# always_run=False rules only apply to files not already matched by a dedicated test or earlier area.
AREAS: list[tuple[str, tuple[str, ...], str, bool]] = [
    ("ui_test contact", ("client/scripts/world/contact_shade.gd", "client/shaders/contact_shade.gdshader*",
                         "client/scripts/world/chunk_view.gd", "client/scripts/world/model_library.gd"),
     "_contact_shade,_contact_drills,_contact_chunk", True),
    ("ui_test map", ("client/scripts/ui/factorio/map_*.gd", "client/scripts/ui/factorio/minimap.gd",
                     "client/scripts/ui/factorio/alert*.gd", "client/scripts/ui/factorio/remote_frame.gd",
                     "client/scripts/world/player_tags.gd"),
     "_map,_map_layers_cache,_minimap_alerts,_map_title,_map_planning", False),
    ("ui_test space", ("client/scripts/ui/factorio/space_*.gd", "client/scripts/ui/factorio/planet_*.gd",
                       "client/scripts/ui/factorio/platform_*.gd", "client/scripts/world/planet_spin.gd",
                       "client/scripts/world/rockets.gd", "client/scripts/world/rocket_vfx.gd",
                       "client/scripts/world/collectors.gd", "client/shaders/space_sky*",
                       "client/shaders/planet_sky*", "client/shaders/rocket_*", "client/shaders/silo_shaft*"),
     "_space,_modded_planets,_asteroid_chunks,_rocket_launch_vfx", False),
    ("ui_test planners", ("client/scripts/ui/factorio/bp_*.gd", "client/scripts/ui/factorio/blueprint_*.gd",
                          "client/scripts/ui/factorio/book_window.gd", "client/scripts/ui/factorio/planner_*.gd",
                          "client/scripts/ui/factorio/library_window.gd", "client/scripts/player/blueprint_preview.gd",
                          "client/scripts/player/tile_brush.gd", "client/scripts/player/rail_planner.gd"),
     "_planners,_blueprint_preview", False),
    ("ui_test circuits", ("client/scripts/ui/factorio/circuit_*.gd", "client/scripts/ui/factorio/logic_*.gd",
                          "client/scripts/ui/factorio/switch.gd", "client/scripts/player/wire_tool.gd",
                          "client/scripts/world/wires.gd", "client/shaders/wire*"),
     "_parity,_wires", False),
    ("ui_test ui", ("client/scripts/ui/factorio/*.gd", "client/scripts/ui/*.gd"),
     "_hud,_play,_parity,_info,_gear,_layout,_help,_icons,_esc_tooltip,_smooth_bars", False),
    ("ui_test backdrop", ("client/scripts/menu/backdrop_*.gd", "client/scripts/menu/menu_background.gd"),
     "_menu_backdrop,_menu_backdrop_cases,_menu_backdrop_list,_menu_backdrop_ground,"
     "_menu_backdrop_live,_menu_backdrop_window,_menu_backdrop_detail,_menu_backdrop_pace,_menu_backdrop_flight,_menu_backdrop_picture", False),
    ("ui_test menu", ("client/scripts/menu/*.gd",),
     "_menus,_load_mods,_mod_windows,_window_bounds,_model_packs_window,_perf_test", False),
    ("ui_test player", ("client/scripts/player/*.gd",),
     "_play,_build_tools,_wall_drag,_wires,_planners,_mine_reach,_first_person_aim,_center_aim", False),
    ("ui_test debug", ("client/scripts/debug/*.gd",),
     "_debug_menu,_debug_sim_switches,_debug_light_sliders,_debug_live_sliders,_dev_tools,_update_overlays", False),
    ("ui_test fx", ("client/scripts/fx/*.gd", "client/shaders/fx_*", "client/shaders/lightning*",
                    "client/shaders/smog*", "client/shaders/pollution*"),
     "_fx_movers,_lightning,_weapons,_acid_aim", False),
    ("ui_test world", ("client/scripts/world/*.gd", "client/scripts/net/game_pause.gd"),
     "_terrain,_lamps,_signal_lights,_states_sliced,_predictions,_pipe_covers,_underground_clear,_working_near,_view_priority,_gpu_anim,_gate_open,_creature_motion,_tree_crowns", False),
    ("ui_test shaders", ("client/shaders/*.gdshader", "client/shaders/*.gdshaderinc"),
     "_terrain,_pbr_look,_pack_shading_look,_predictions,_lamps", False),
]

TESTS: list[TestEntry] = [
    # --- Fast Python / static suites (CI's tests job) ---
    # Belt Lab's pure-Python units and reference stepper (its Godot end-to-end class runs by hand: python tools/test_belt_lab.py)
    TestEntry("test_belt_lab units", "py", "tools/test_belt_lab.py", args=("TestBeltLabUnit", "TestBeltLabBuildCompile", "TestBeltLabReference"), suite="fast",
              triggers=("tools/belt_lab.py", "tools/test_belt_lab.py", "tools/belt_lab_scenarios/*"), areas=("belts", "tools")),
    TestEntry("test_belt_lab forensics", "py", "tools/tests/test_belt_lab.py", suite="fast",
              triggers=("tools/belt_lab.py", "tools/tests/test_belt_lab.py"), areas=("belts", "tools")),
    # (v2-build-flicker) a belt mined and placed mid-line in Belt Lab, drawn behind the patch: --belt-v2-patch-rehome
    TestEntry("test_belt_lab build/remove", "py", "tools/test_belt_lab.py", args=("TestBeltLabBuildRemove",), suite="godot",
              triggers=("tools/belt_lab.py", "tools/test_belt_lab.py", "tools/belt_lab_scenarios/build_remove_*",
                        "client/tests/belt_lab_runner.gd", "client/native/belt_sim/src/belt_lines_draw_native.*",
                        "client/native/belt_sim/src/lines_v2.*", "client/scripts/world/belt_lines_draw.gd",
                        "client/scripts/world/belt_v2_adapter.gd", "client/native/bin/belt_sim.windows*"), areas=("belts", "tools")),
    # Both run in BRIDGE_SHARDS parts side by side with --jobs (bridge_shards()).
    TestEntry("test_bridge", "py", "tools/mod_tests/test_bridge.py", suite="fast", rerun=False, triggers=_MOD_LUA_TRIGGERS, areas=("bridge", "protocol")),
    # (Every check again with every hello asking for binary frames: mv, bs and bfar through protocol.py.)
    TestEntry("test_bridge --binary", "py", "tools/mod_tests/test_bridge.py", args=("--binary",), suite="fast", rerun=False, triggers=_MOD_LUA_TRIGGERS, areas=("bridge", "protocol")),
    TestEntry("test_data_stage", "py", "tools/mod_tests/test_data_stage.py", suite="fast",
              triggers=("mod/*/data*.lua", "mod/*/scripts/gfx_extract.lua", "tools/mod_tests/test_data_stage.py"), areas=("bridge", "models")),
    TestEntry("test_mock_server", "py", "tools/test_mock_server.py", suite="fast", triggers=_MOCK_TRIGGERS, areas=("protocol", "net")),
    # The messages behind the newer hello flags, each with one bad row refused (two seconds).
    TestEntry("test_mock_flags", "py", "tools/test_mock_flags.py", suite="fast", triggers=_MOCK_TRIGGERS, areas=("protocol", "net")),
    # One Python start for them all: no names, every script of the client (tools/parse_scripts.py).
    TestEntry("gdparse", "gdparse", suite="fast", areas=("tools", "ui", "world")),
    TestEntry("models check.py", "models_check", "tools/models/check.py", suite="fast", triggers=("tools/models/*.py",), areas=("models",)),
    TestEntry("test_fix_pack", "py", "tools/models/test_fix_pack.py", suite="fast",
              triggers=("tools/models/fix_pack.py", "tools/models/fixes/*", "tools/models/test_fix_pack.py",
                        "tools/models/check.py", "tools/models/specs.py"), areas=("models", "tools")),
    # character_smg.py: the submachine gun and its clips into the Zenith pack.
    TestEntry("test_character_smg", "py", "tools/models/test_character_smg.py", suite="fast",
              triggers=("tools/models/character_smg.py", "tools/models/test_character_smg.py"), areas=("models", "tools")),
    TestEntry("test_pack_sampler", "py", "tools/models/test_pack_sampler.py", suite="fast",
              triggers=("tools/models/pack_sampler.py", "tools/models/character_smg.py", "tools/models/test_pack_sampler.py"),
              areas=("models", "tools")),
    # pack_srgb.py: the Zenith pack's pictures that hold linear colours stored as sRGB.
    TestEntry("test_pack_srgb", "py", "tools/models/test_pack_srgb.py", suite="fast",
              triggers=("tools/models/pack_srgb.py", "tools/models/character_smg.py", "tools/models/test_pack_srgb.py"),
              areas=("models", "tools")),
    # compress_pack.py: a pack's pictures as WebP by role, the rest of each .glb kept; package.py's --pack-textures.
    TestEntry("test_compress_pack", "py", "tools/models/test_compress_pack.py", suite="fast",
              triggers=("tools/models/compress_pack.py", "tools/models/test_compress_pack.py", "tools/release/package.py"), areas=("models", "tools")),
    # The model pack standard: the page, the schema, the validator and the client's ranges agree; the entity list is current.
    TestEntry("test_validate_pack", "py", "tools/models/test_validate_pack.py", suite="fast",
              triggers=("docs/MODEL-PACK-STANDARD.md", "tools/models/validate_pack.py", "tools/models/test_validate_pack.py",
                        "client/native/belt_sim/src/model_check_native.cpp",
                        "tools/models/pack.schema.json", "tools/models/pack_entities.json", "tools/models/glb_write.py",
                        "client/scripts/world/model_motion.gd", "model-packs/starter/*"), areas=("models", "tools")),
    # The Cozy pack's builder: heights, glows, signs and colours that went wrong in the game once.
    TestEntry("test_cozy_pack", "py", "tools/models/test_cozy_pack.py", suite="fast",
              triggers=("tools/models/stylized/cozy_*.py", "tools/models/stylized/build_cozy_pack.py", "tools/models/bake.py",
                        "tools/models/test_cozy_pack.py", "client/data/creature_skins.json", "client/data/creature_rigs.json",
                        "client/shaders/factorio_material.gdshaderinc"), areas=("models",)),
    TestEntry("test_pack_entities", "py", "tools/models/test_pack_entities.py", suite="fast",
              triggers=("docs/MODEL-PACK-ENTITIES.md", "tools/models/pack_entities.*", "tools/models/test_pack_entities.py",
                        "tools/models/specs.py", "tools/models/check.py", "client/scripts/world/model_library.gd",
                        "client/scripts/world/creature_models.gd", "client/assets/models/packs/*"), areas=("models", "tools")),
    TestEntry("test_creature_corpses", "py", "tools/models/test_creature_corpses.py", suite="fast",
              triggers=("tools/models/creature_corpses.py", "tools/models/creature_corpse_poses.json", "tools/models/test_creature_corpses.py",
                        "tools/models/biter.py", "tools/models/spitter.py", "client/data/creature_poses.json", "client/data/creature_rigs.json",
                        "client/assets/models/packs/*/big-*-corpse*.glb"), areas=("models",)),
    TestEntry("test_fuzz", "py", "tools/mod_tests/test_fuzz.py", suite="fast", triggers=(*_FAKE_BRIDGE, "tools/mod_tests/test_fuzz.py"), areas=("bridge", "protocol")),
    # Binary frames (transport.lua) decode as their JSON does.
    TestEntry("test_binary", "py", "tools/mod_tests/test_binary.py", suite="fast", triggers=(*_FAKE_BRIDGE, "tools/mod_tests/test_binary.py"), areas=("bridge", "protocol")),
    TestEntry("test_events", "py", "tools/mod_tests/test_events.py", suite="fast",
              triggers=("mod/*.lua", "tools/mod_tests/test_events.py"), areas=("bridge",)),
    TestEntry("test_refusal_words", "py", "tools/mod_tests/test_refusal_words.py", suite="fast",
              triggers=("mod/factorio-3d-bridge/scripts/refusal_words.lua", "mod/factorio-3d-bridge/scripts/puppet.lua", "tools/mod_tests/test_refusal_words.py"), areas=("bridge",)),
    TestEntry("test_weapon_fx_index", "py", "tools/test_weapon_fx_index.py", suite="fast",
              triggers=("tools/weapon_fx_index.py", "tools/test_weapon_fx_index.py", "client/data/weapon_fx.json"), areas=("render", "tools")),
    TestEntry("test_remnant_tones", "py", "tools/test_remnant_tones.py", suite="fast",
              triggers=("tools/remnant_tones.py", "tools/test_remnant_tones.py", "client/data/remnant_tones.json"), areas=("render", "tools")),
    TestEntry("test_mock_fuzz", "py", "tools/test_mock_fuzz.py", suite="fast",
              triggers=("tools/mock*.py", "tools/test_mock_fuzz.py", "tools/protocol.py", "mod/factorio-3d-bridge/scripts/session.lua"), areas=("protocol", "net")),
    # The relay for a server on another PC, and the mock behind it losing packets.
    TestEntry("test_relay", "py", "tools/test_relay.py", suite="fast",
              triggers=("server/relay.py", "tools/relay_check.py", "tools/test_relay.py"), areas=("net", "protocol")),
    # The menu's built-in backdrops hold nothing of who recorded them; the tool that cleans them.
    TestEntry("test_make_menu_backdrop", "py", "tools/test_make_menu_backdrop.py", suite="fast",
              triggers=("client/data/menu_world*", "tools/make_menu_backdrop.py", "tools/menu_backdrop_sounds.py",
                        "tools/test_make_menu_backdrop.py"), areas=("tools",)),
    # package.py's Zenith.zip: a pack's items/ folder goes in.
    TestEntry("test_package", "py", "tools/release/test_package.py", suite="fast",
              triggers=("tools/release/*.py", "tools/fetch_addons.py"), areas=("tools",)),
    # native_check.py on made-up libraries: one not built from these sources is refused, and package.py stops.
    TestEntry("test_native_check", "py", "tools/release/test_native_check.py", suite="fast",
              triggers=("tools/release/native_check.py", "tools/release/test_native_check.py", "tools/release/package.py",
                        "client/native/belt_sim/src/register_types.cpp", "client/native/bin/*belt_sim*"), with_area=True, areas=("tools",)),
    # build_mod_zip.py: the mod zip carries the licences of what is in it (writes dist/).
    TestEntry("test_build_mod_zip", "py", "tools/release/test_build_mod_zip.py", suite="fast",
              triggers=("tools/release/build_mod_zip.py", "tools/release/test_build_mod_zip.py"), areas=("tools",)),
    # leak_scan.py: private dot-paths match, public lines carry no generic worktree path.
    TestEntry("test_leak_scan", "py", "tools/release/test_leak_scan.py", suite="fast",
              triggers=("tools/release/leak_scan.py", "tools/release/test_leak_scan.py",
                        "client/scripts/menu/game_swap.gd", "tools/models/review.py"), areas=("tools",)),
    # Deleting a folder that holds a junction (a linked mod) never empties the junction's target.
    # A local with a uniform's name: Godot compiles it into the uniform, and no run without a screen says so.
    TestEntry("test_shader_names", "py", "tools/test_shader_names.py", suite="fast", with_area=True,
              triggers=("client/shaders/*.gdshader*", "tools/shader_names.py", "tools/test_shader_names.py"), areas=("render", "tools")),
    TestEntry("shader_compile", "py", "tools/shader_compile.py", suite="godot", window=True, with_area=True,
              triggers=("client/shaders/*.gdshader*", "client/tests/shader_compile.gd", "tools/shader_compile.py"), areas=("render",)),
    TestEntry("test_glow_shaders", "py", "tools/test_glow_shaders.py", suite="fast",
              triggers=("client/shaders/glow_layer.gdshader", "client/shaders/glow_ore.gdshader", "client/scripts/world/glow_layers.gd",
                        "client/native/belt_sim/src/anim_native*", "tools/test_glow_shaders.py"), areas=("render", "world", "tools")),
    TestEntry("test_safe_delete", "py", "tools/test_safe_delete.py", suite="fast",
              triggers=("tools/safe_delete.py", "tools/test_safe_delete.py", "tools/belt_view_check.py",
                        "tools/bench/hybrid_cost.py", "tools/look/factorio_reference.py"), areas=("tools",)),
    # Test tools stop only the Factorio they started (made-up process lists, sleeping pythons of its own).
    TestEntry("test_own_server", "py", "tools/test_own_server.py", suite="fast",
              triggers=("tools/own_server.py", "tools/test_own_server.py", "tools/belt_view_check.py", "tools/belt_live/det.py",
                        "tools/bench/bridge_load.py", "tools/bench/compare_builds.py", "tools/bench/hybrid_cost.py",
                        "tools/bench/run_matrix.ps1", "tools/look/factorio_reference.py"), areas=("tools",)),
    TestEntry("test_live_check_guard", "py", "tools/test_live_check_guard.py", suite="fast",
              triggers=("tools/live_check.py", "tools/test_live_check_guard.py"), areas=("tools",)),
    TestEntry("test_not_run", "py", "tools/test_not_run.py", suite="fast",
              triggers=("tools/check.py", "tools/render_sync_check.py", "tools/test_not_run.py", "tools/belt_live/v2/bench_g7.py"), areas=("tools", "render")),
    # The merge-to-main skill's docs conflicts: ours + theirs, CRLF kept, no BOM.
    TestEntry("test_merge_union", "py", "tools/test_merge_union.py", suite="fast",
              triggers=("tools/merge_union.py", "tools/test_merge_union.py"), areas=("tools",)),
    # The launcher (launcher/): its own runner, every check of it.
    TestEntry("launcher", "py", "launcher/tools/check.py", suite="godot", private="launcher/tools/check.py", triggers=("launcher/*",), areas=("tools",)),
    TestEntry("test_code_health", "py", "tools/test_code_health.py", suite="fast",
              triggers=("tools/code_health.py", "tools/test_code_health.py"), areas=("tools",)),
    TestEntry("test_rule_enforcer", "py", "tools/test_rule_enforcer.py", suite="fast",
              triggers=("tools/rule_enforcer.py", "tools/test_rule_enforcer.py"), areas=("tools",)),
    TestEntry("test_eval_instructions", "py", "tools/test_eval_instructions.py", suite="fast", private="tools/test_eval_instructions.py",
              triggers=("tools/eval_instructions.py", "tools/test_eval_instructions.py",
                        "AGENTS.md", "GEMINI.md", "CLAUDE.md",
                        ".agents/skills/**", ".codex/agents/*.toml",
                        ".agents/plugins/zenith-workflow/**/*.md", ".claude/skills/**/*.md"), areas=("tools",)),
    TestEntry("test_agent_skills", "py", "tools/test_agent_skills.py", suite="fast", private="tools/test_agent_skills.py",
              triggers=("tools/test_agent_skills.py", "AGENTS.md",
                        ".agents/skills/**", ".codex/agents/*.toml",
                        ".agents/plugins/zenith-workflow/**/*.md", ".claude/skills/**/*.md"), areas=("tools",)),
    TestEntry("test_bench_forensics", "py", "tools/bench/test_bench_forensics.py", suite="fast",
              triggers=("tools/bench/trace_forensics.py", "tools/bench/bench_vet.py",
                        "tools/bench/hillclimb_log.py", "tools/bench/test_bench_forensics.py",
                        "tools/bench/walk_bench.py"), areas=("perf", "tools")),
    TestEntry("test_visual_diff", "py", "tools/ui_reference/test_visual_diff.py", suite="fast",
              triggers=("tools/ui_reference/visual_diff.py", "tools/ui_reference/compare.py",
                        "tools/ui_reference/test_visual_diff.py"), areas=("ui", "render", "tools")),
    TestEntry("test_look_run", "py", "tools/ui_reference/test_look_run.py", suite="fast",
              triggers=("tools/ui_reference/look_run.py", "tools/ui_reference/look_seconds.json",
                        "tools/ui_reference/test_look_run.py"), areas=("tools",)),
    TestEntry("test_closer_looks", "py", "tools/look/test_closer_looks.py", suite="fast",
              triggers=("tools/look/closer_looks.py", "tools/look/closer_points.py", "tools/look/look_measures.py", "tools/look/zenith_side.py",
                        "tools/look/test_closer_looks.py", "tools/ui_reference/look_run.py", "docs/FACTORIO-CHECKS.md"), areas=("tools",)),
    TestEntry("test_formal_suite", "py", "tools/formal/test_formal_suite.py", suite="fast",
              triggers=("tools/formal/*.py", "tools/formal/manifest.json"),
              areas=("belts", "protocol", "render", "tools")),
    # CI's Linux (GCC) build of belt_sim: MSVC-only C++ found by pattern (0.3.0's std::cosf), plus the lint's own test.
    TestEntry("test_native_portability_check", "py", "tools/test_native_portability_check.py", suite="fast",
              triggers=("client/native/belt_sim/src/*", "tools/native_portability_check.py",
                        "tools/test_native_portability_check.py"), areas=("belts", "tools")),
    # Linux is case-sensitive: every res:// path in the client's scripts, scenes and resources as on disk. (Not
    # triggered by .gd files: that would mark every script covered and skip the UI test's areas; --all fast has it.)
    TestEntry("test_res_path_case", "py", "tools/test_res_path_case.py", suite="fast",
              triggers=("client/*.tscn", "client/*.tres", "client/project.godot", "tools/res_path_case.py",
                        "tools/test_res_path_case.py"), areas=("tools",)),
    # The "as shipped" / bare client arguments (tools/test_profile.py) from a fake main checkout and worktree.
    TestEntry("test_test_profile", "py", "tools/test_test_profile.py", suite="fast",
              triggers=("tools/test_profile.py", "tools/test_test_profile.py", "tools/release/package.py"), areas=("tools",)),
    # Live test telemetry sidecar emitter (tools/test_telemetry.py).
    TestEntry("test_test_telemetry", "py", "tools/test_test_telemetry.py", suite="fast",
              triggers=("tools/test_telemetry.py", "tools/bench/*.py", "tools/test_test_telemetry.py", "tools/fake_board.py",
                        "tools/test_run_tests_skill.py"), areas=("tools",)),
    # check.py under the owner's test pace: held, gentle, both ways (small checks of its own; their times are looked at).
    # tools/stop_on.py and check.py --stop-on-fail: what ends a run, and that nothing it started is left.
    TestEntry("test_stop_on", "py", "tools/test_stop_on.py", suite="fast",
              triggers=("tools/stop_on.py", "tools/test_stop_on.py", "tools/check.py", "tools/bench/walk_bench.py",
                        "tools/bench/soak/soak.py"), areas=("tools",)),
    TestEntry("test_check_pace", "py", "tools/test_check_pace.py", suite="fast", serial=True,
              triggers=("tools/check.py", "tools/check_pace.py", "tools/test_telemetry.py", "tools/test_check_pace.py"), areas=("tools",)),
    # The run-tests skill's script (the owner's Agent Board) against a small fake board.
    TestEntry("test_run_tests_skill", "py", "tools/test_run_tests_skill.py", suite="fast", private=".claude/skills/run-tests/run_tests.py",
              triggers=(".claude/skills/run-tests/run_tests.py", "tools/test_run_tests_skill.py", "tools/fake_board.py"), areas=("tools",)),
    TestEntry("test_validate_launcher", "py", "tools/test_validate_launcher.py", suite="fast",
              triggers=("tools/validate_launcher.py", "tools/test_validate_launcher.py"), areas=("tools",)),
    TestEntry("test_check_docs", "py", "tools/test_check_docs.py", suite="fast",
              triggers=("tools/check_docs.py", "tools/test_check_docs.py", "README.md", "ARCHITECTURE.md",
                        "AGENTS.md", "COORDINATION.md", "STATUS.md", "PROGRESS.md", "docs/*.md",
                        "client/scripts/net/bridge.gd", "mod/factorio-3d-bridge/scripts/session.lua"),
              with_area=True, areas=("tools",)),
    # The Guide's pages name only settings, menu pages, switches and files that are there.
    TestEntry("test_guide_names", "py", "tools/test_guide_names.py", suite="fast",
              triggers=("docs/systems/*.html", "tools/test_guide_names.py", "client/scripts/menu/settings_window.gd", "client/scripts/menu/front_end.gd",
                        "client/scripts/switches.gd", "mod/factorio-3d-bridge/settings.lua", "launcher/app/data/addon-settings.json"),
              with_area=True, areas=("tools",)),
    # docs/REPO-MAP.md names every script of the mod, the client, the native library and tools/live.
    TestEntry("test_repo_map_check", "py", "tools/test_repo_map_check.py", suite="fast", private="docs/REPO-MAP.md",
              triggers=("docs/REPO-MAP.md", "tools/repo_map_check.py", "tools/test_repo_map_check.py", "mod/factorio-3d-bridge/*.lua",
                        "client/scripts/*.gd", "client/native/belt_sim/src/*", "tools/live/*.py"),
              with_area=True, areas=("tools",)),
    # The measured tools' client commands as shipped (default) and bare, soak.py's --dry-run.
    TestEntry("test_walk_bench", "py", "tools/test_walk_bench.py", suite="fast",
              triggers=("tools/bench/walk_bench.py", "tools/bench/governor_log.py", "tools/bench/compare_builds.py",
                        "tools/test_walk_bench.py"), areas=("perf", "tools")),
    # Row 0.7 pop-in counters: horizon brightness steps (flicker_count.py) + ground jump aggregation (walk_bench.py).
    TestEntry("test_pop_counters", "py", "tools/test_pop_counters.py", suite="fast",
              triggers=("tools/flicker_count.py", "tools/bench/walk_bench.py", "tools/test_pop_counters.py"),
              areas=("perf", "render", "tools")),
    # Far-view fixed-camera screenshots (160/320/480 tiles) and side-by-side comparison.
    TestEntry("test_far_shots", "py", "tools/test_far_shots.py", suite="fast",
              triggers=("tools/bench/far_shots.py", "tools/test_far_shots.py"), areas=("perf", "tools")),
    TestEntry("test_request_spikes", "py", "tools/test_request_spikes.py", suite="fast",
              triggers=("tools/request_spikes.py", "tools/test_request_spikes.py"), areas=("perf", "tools")),
    TestEntry("test_paired_walk", "py", "tools/test_paired_walk.py", suite="fast",
              triggers=("tools/bench/paired_walk.py", "tools/bench/walk_bench.py", "tools/bench/bench_vet.py",
                        "tools/test_paired_walk.py"), areas=("perf", "tools")),
    # The multiplayer bridge load test's profiles, maths and a 2-player smoke run against the mock.
    TestEntry("test_bridge_load", "py", "tools/test_bridge_load.py", suite="fast",
              triggers=("tools/bench/bridge_load.py", "tools/bench/player_profiles/*.json", "tools/test_bridge_load.py",
                        "tools/mock_server.py", "tools/protocol.py"), areas=("net", "bridge", "perf")),
    # Belt v2 measurements' per-tick corpus (G2): every recording loads and its index is whole (no Factorio).
    TestEntry("test_belt_v2_corpus", "py", "tools/belt_live/v2/test_corpus.py", suite="fast",
              triggers=("tools/belt_live/v2/*.py", "docs/belt-v2/*.md"), areas=("belts", "tools")),
    TestEntry("test_belt_v2_junctions", "py", "tools/belt_live/v2/test_junctions.py", suite="fast",
              triggers=("tools/belt_live/v2/score_junctions.py", "tools/belt_live/v2/tier_join_check.py"), areas=("belts", "tools")),
    TestEntry("test_tool_profiles", "py", "tools/test_tool_profiles.py", suite="fast",
              triggers=("tools/test_profile.py", "tools/test_tool_profiles.py", "tools/bench/compare_builds.py",
                        "tools/bench/hybrid_cost.py", "tools/bench/mem_ab.py", "tools/bench/soak/soak.py", "tools/quit_soak.py",
                        "tools/belt_view_check.py", "tools/belt_walk_check.py", "tools/belt_sim_suite.py"), areas=("tools", "perf")),
    # build_template.ps1 -DryRun: the default patch list/out folder unchanged, -Optional's own out folder; patches apply.
    TestEntry("test_build_template", "py", "tools/godot/test_build_template.py", suite="fast",
              triggers=("tools/godot/build_template.ps1", "tools/godot/test_build_template.py",
                        "tools/godot-patches/*"), areas=("tools", "render")),
    TestEntry("test_check", "py", "tools/test_check.py", suite="fast",
              triggers=("tools/check.py", "tools/test_check.py", "client/tests/*_test.gd", "tools/*test_*.py", "tools/mod_tests/bridge_*"), areas=("tools",)),
    TestEntry("test_protocol_sync", "py", "tools/test_protocol_sync.py", suite="fast",
              triggers=("tools/protocol.py", "docs/PROTOCOL.md", "mod/factorio-3d-bridge/scripts/session.lua",
                        "mod/factorio-3d-bridge/scripts/space.lua", "mod/factorio-3d-bridge/scripts/transport.lua",
                        "client/scripts/net/bridge.gd", "client/scripts/net/wire_decode.gd",
                        "tools/mock_server.py", "tools/test_protocol_sync.py"), areas=("protocol", "bridge", "net")),
    TestEntry("test_belt_view_check", "py", "tools/test_belt_view_check.py", suite="fast",
              triggers=("tools/belt_view_check.py", "tools/test_belt_view_check.py"), areas=("belts", "tools")),
    TestEntry("test_belt_ring_census", "py", "tools/test_belt_ring_census.py", suite="fast",
              triggers=("tools/belt_ring_census.py", "tools/test_belt_ring_census.py", "tools/mock_server.py"), areas=("belts", "tools")),
    TestEntry("test_belt_motion", "py", "tools/test_belt_motion.py", suite="fast",
              triggers=("tools/belt_view_check.py", "tools/belt_jumps.py", "tools/test_belt_motion.py"), areas=("belts", "tools")),
    TestEntry("test_belt_bs_replay_snap", "py", "tools/test_belt_bs_replay_snap.py", suite="godot",
              triggers=("client/tests/belt_bs_replay.gd", "tools/test_belt_bs_replay_snap.py", "tools/belt_view_check.py"), areas=("belts", "tools")),
    TestEntry("test_belt_truth_metrics", "py", "tools/test_belt_truth_metrics.py", suite="fast",
              triggers=("tools/belt_truth_run.py", "tools/test_telemetry.py", "tools/test_belt_truth_metrics.py"),
              areas=("belts", "tools")),
    TestEntry("test_belt_replay_audit", "py", "tools/test_belt_replay_audit.py", suite="fast",
              triggers=("tools/belt_replay_audit.py", "tools/belt_truth_compare.py", "tools/test_belt_replay_audit.py"),
              areas=("belts", "tools")),
    TestEntry("test_belt_truth_compare", "py", "tools/test_belt_truth_compare.py", suite="fast",
              triggers=("tools/belt_truth_compare.py", "tools/belt_truth_run.py", "tools/belt_truth_track.py", "tools/belt_truth.py",
                        "tools/test_belt_truth_compare.py"), areas=("belts", "tools")),
    TestEntry("test_belt_truth_actions", "py", "tools/test_belt_truth_actions.py", suite="fast",
              triggers=("tools/belt_truth_actions.py", "tools/belt_truth_compare.py", "tools/test_belt_truth_actions.py"), areas=("belts", "tools")),
    TestEntry("test_belt_judge_gate", "py", "tools/test_belt_judge_gate.py", suite="fast",
              triggers=("tools/belt_full_lanes.py", "tools/belt_truth_compare.py", "tools/belt_truth_run.py", "tools/belt_view_check.py",
                        "tools/check.py", "tools/test_belt_judge_gate.py"), areas=("belts", "tools")),
    TestEntry("test_belt_full_lanes", "py", "tools/test_belt_full_lanes.py", suite="fast",
              triggers=("tools/belt_full_lanes.py", "tools/belt_truth_release.py", "tools/belt_truth_compare.py",
                        "tools/test_belt_full_lanes.py"), areas=("belts", "tools")),
    TestEntry("test_belt_versions", "py", "tools/test_belt_versions.py", suite="fast",
              triggers=("tools/bench/belt_versions.py", "tools/belt_truth_release.py", "tools/belt_full_lanes.py", "tools/belt_truth_compare.py",
                        "tools/test_belt_judge_gate.py", "tools/test_belt_versions.py"), areas=("belts", "tools")),
    TestEntry("test_replay_same", "py", "tools/test_replay_same.py", suite="fast",
              triggers=("tools/replay_same.py", "tools/quick_belts_client.py", "tools/test_replay_same.py"),
              areas=("belts", "tools")),
    TestEntry("test_quick_belts_client", "py", "tools/test_quick_belts_client.py", suite="fast",
              triggers=("tools/quick_belts_client.py", "tools/belt_full_lanes.py", "tools/protocol.py", "tools/test_quick_belts_client.py"),
              areas=("belts", "tools")),
    TestEntry("test_belt_truth_cores", "py", "tools/test_belt_truth_cores.py", suite="fast",
              triggers=("tools/belt_truth_run.py", "tools/test_belt_truth_cores.py"), areas=("belts", "tools")),
    TestEntry("test_belt_truth_recorder", "py", "tools/test_belt_truth_recorder.py", suite="fast",
              triggers=("tools/belt_truth_track.py", "tools/belt_truth_run.py", "tools/belt_truth_compare.py",
                        "tools/test_belt_truth_recorder.py"), areas=("belts", "tools")),
    TestEntry("test_owner_game", "py", "tools/test_owner_game.py", suite="fast",
              triggers=("tools/*.py", "tools/*.ps1", "tools/**/*.py", "tools/**/*.ps1", "tools/owner_games.json"), areas=("tools",)),
    TestEntry("test_run_folder", "py", "tools/test_run_folder.py", suite="fast",
              triggers=("tools/run_folder.py", "tools/test_run_folder.py", "tools/safe_delete.py", "tools/belt_truth_run.py",
                        "tools/bench/*.py"), areas=("tools", "perf")),
    TestEntry("test_frame_cap", "py", "tools/test_frame_cap.py", suite="fast",
              triggers=("tools/*.py", "tools/*.ps1", "tools/**/*.py", "tools/**/*.ps1"), areas=("tools", "perf", "belts")),
    TestEntry("test_profile_log", "py", "tools/test_profile_log.py", suite="fast",
              triggers=("tools/profile_log.py", "tools/rcon.py", "tools/bench/soak/soak.py", "tools/test_profile_log.py"),
              areas=("tools", "perf")),
    TestEntry("test_belt_truth_fixture", "py", "tools/test_belt_truth_fixture.py", suite="fast",
              triggers=("tools/belt_truth_fixture.py", "tools/belt_truth_compare.py", "tools/belt_truth_run.py",
                        "tools/belt_truth_track.py", "tools/test_belt_truth_fixture.py"), areas=("belts", "tools")),
    TestEntry("test_belt_truth_session", "py", "tools/test_belt_truth_session.py", suite="fast",
              triggers=("tools/belt_truth_session.py", "tools/belt_truth_run.py", "tools/belt_truth_fixture.py",
                        "client/scripts/world/belt_items.gd", "tools/test_belt_truth_session.py"), areas=("belts", "tools")),
    TestEntry("test_belt_truth_lock", "py", "tools/test_belt_truth_lock.py", suite="fast",
              triggers=("tools/belt_truth_run.py", "tools/test_belt_truth_lock.py"), areas=("belts", "tools")),
    TestEntry("test_belt_sim_suite", "py", "tools/test_belt_sim_suite.py", suite="fast",
              triggers=("tools/belt_sim_suite.py", "tools/belt_sim_spots.json", "tools/test_belt_sim_suite.py"), areas=("belts", "tools")),
    TestEntry("test_belt_walk_check", "py", "tools/test_belt_walk_check.py", suite="fast",
              triggers=("tools/belt_walk_check.py", "tools/test_belt_walk_check.py", "client/scripts/debug/stutter_probe.gd"), areas=("belts", "perf", "tools")),
    TestEntry("test_bs_offline", "py", "tools/test_bs_offline.py", suite="fast",
              triggers=("tools/bs_offline.py", "tools/test_bs_offline.py", "mod/factorio-3d-bridge/scripts/belt_sim*.lua"), areas=("belts", "bridge", "tools")),
    # The tracker's suites.
    TestEntry("test_agents_merge", "py", "tools/tracker/test_agents_merge.py", suite="fast", private="tools/tracker/test_agents_merge.py",
              triggers=("tools/tracker/agents_merge.py", "tools/tracker/test_agents_merge.py"), areas=("tools",)),
    TestEntry("test_releases", "py", "tools/tracker/test_releases.py", suite="fast", private="tools/tracker/test_releases.py",
              triggers=("tools/tracker/releases.py", "tools/tracker/test_releases.py"), areas=("tools",)),
    TestEntry("test_usage", "py", "tools/tracker/test_usage.py", suite="fast", private="tools/tracker/test_usage.py",
              triggers=("tools/tracker/usage.py", "tools/tracker/test_usage.py"), areas=("tools",)),
    TestEntry("test_refresh_dashboard", "py", "tools/tracker/test_refresh_dashboard.py", suite="fast", private="tools/tracker/test_refresh_dashboard.py",
              triggers=("tools/tracker/refresh_dashboard.py", "tools/tracker/test_refresh_dashboard.py"), areas=("tools",)),
    TestEntry("test_plan_link", "py", "tools/tracker/test_plan_link.py", suite="fast", private="tools/tracker/test_plan_link.py",
              triggers=("tools/tracker/plan_link.py", "tools/tracker/test_plan_link.py"), areas=("tools",)),
    TestEntry("test_plan_sync", "py", "tools/tracker/test_plan_sync.py", suite="fast", private="tools/tracker/test_plan_sync.py",
              triggers=("tools/tracker/plan_sync.py", "tools/tracker/test_plan_sync.py"), areas=("tools",)),

    # --- Headless Godot tests (CI's ui job) ---
    TestEntry("ui_test", "godot_scene", "ui_test.tscn", suite="godot", triggers=_UI_TRIGGERS, done_only=True, areas=("ui", "menu", "world", "render")),
    # (space platforms, surface switches, the 2D map's surface state, remote item requests, upgrade marks)
    TestEntry("bugs_regression_test", "godot_scene", "bugs_regression_test.tscn", suite="godot",
              triggers=("client/scripts/ui/factorio/map_*.gd", "client/scripts/ui/factorio/ui_model.gd",
                        "client/scripts/ui/factorio/machine_screen.gd", "client/scripts/ui/factorio/item_picker.gd",
                        "client/scripts/ui/factorio/factorio_ui.gd", "client/scripts/world/ghosts.gd",
                        "client/scripts/world/world.gd", "client/shaders/upgrade_mark*", "client/scripts/menu/bug_report.gd",
                        "client/tests/bugs_regression_test*"), with_area=True, areas=("ui", "world")),
    # (what a bug report's zip must not hold, the server's console password made anew)
    TestEntry("report_privacy_test", "godot_scene", "report_privacy_test.tscn", suite="godot",
              triggers=("client/scripts/menu/bug_report.gd", "client/scripts/menu/report_clean.gd", "client/scripts/menu/server_launcher.gd",
                        "client/tests/report_privacy_test*", "launcher/app/tests/data/report_samples.json"), areas=("menu",)),
    TestEntry("color_picker_style_test", "godot_script", "color_picker_style_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/color_picker_style.gd", "client/tests/color_picker_style_test*"), areas=("ui",)),
    TestEntry("view_history_test", "godot_script", "view_history_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/view_history.gd", "client/tests/view_history_test*"), areas=("ui",)),
    TestEntry("tips_locked_test", "godot_script", "tips_locked_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/tips_window.gd", "client/tests/tips_locked_test*"), areas=("ui",)),
    # (which addresses it connects to, the question before a public one, the relay's password)
    TestEntry("net_address_test", "godot_script", "net_address_test.gd", suite="godot",
              triggers=("client/scripts/net/net_address.gd", "client/scripts/net/relay_door.gd", "client/scripts/net/bridge.gd",
                        "client/scripts/menu/rcon.gd", "client/scripts/menu/front_end.gd", "client/tests/net_address_test*",
                        "launcher/app/scripts/core/net_address.gd"), with_area=True, areas=("net", "menu", "protocol")),
    TestEntry("bridge_fuzz_test", "godot_scene", "bridge_fuzz_test.tscn", suite="godot",
              triggers=("client/scripts/net/bridge.gd", "client/scripts/net/wire_decode.gd",
                        "client/scripts/net/message_decode.gd", "client/tests/bridge_fuzz*"), areas=("protocol", "net")),
    TestEntry("silent_resume_test", "godot_scene", "silent_resume_test.tscn", suite="godot",
              triggers=("client/scripts/net/bridge.gd", "client/scripts/addons/addon_host.gd",
                        "client/scripts/debug/belt_logic_viewer.gd", "client/tests/silent_resume_test*"),
              areas=("protocol", "net", "addons")),
    TestEntry("silent_resume_test off", "godot_scene", "silent_resume_test.tscn",
              args=("--", "--silent-resume=off", "--verify-off"), suite="godot",
              triggers=("client/scripts/net/bridge.gd", "client/tests/silent_resume_test*"),
              areas=("protocol", "net")),
    TestEntry("bridge_queue_stress_test", "godot_scene", "bridge_queue_stress_test.tscn",
              args=("--", "--belt-engine=v1"), suite="godot",
              triggers=("client/scripts/net/bridge.gd", "client/scripts/net/wire_decode.gd",
                        "client/scripts/net/message_decode.gd", "client/scripts/world/world.gd",
                        "client/tests/bridge_queue_stress*"), areas=("net", "protocol", "world")),
    TestEntry("bridge_coalesce_scan_test", "godot_scene", "bridge_coalesce_scan_test.tscn", suite="godot",
              triggers=("client/scripts/net/bridge.gd", "client/tests/bridge_coalesce_scan*"), areas=("net", "perf")),
    TestEntry("message_router_test", "godot_script", "message_router_test.gd", suite="godot",
              triggers=("client/scripts/main.gd", "client/scripts/fx/fx.gd", "client/scripts/ui/factorio/ui_model.gd",
                        "client/scripts/world/world.gd", "client/native/belt_sim/src/world_bridge_hot_native*",
                        "tools/protocol.py", "client/tests/message_router*"), areas=("net", "protocol")),
    TestEntry("bridge_queue_native_test", "godot_script", "bridge_queue_native_test.gd", suite="godot",
              triggers=("client/scripts/net/bridge.gd", "client/native/belt_sim/src/bridge_queue_native*",
                        "client/tests/bridge_queue_native*"), areas=("net", "protocol", "perf")),
    TestEntry("lod_cache_invalidate_test", "godot_scene", "lod_cache_invalidate_test.tscn", suite="godot",
              triggers=("client/scripts/world/lod_cache.gd", "client/tests/lod_cache_invalidate*"), areas=("lod",)),
    TestEntry("megabase_prio_test", "godot_scene", "megabase_prio_test.tscn", suite="godot",
              triggers=("client/scripts/net/bridge.gd", "client/scripts/player/player_input.gd",
                        "client/scripts/world/quality_marks.gd", "client/scripts/world/inserter_arms.gd",
                        "client/scripts/world/movers.gd", "client/scripts/world/fluids_power.gd",
                        "client/scripts/ui/factorio/alt_overlay.gd", "client/scripts/fx/fx.gd",
                        "client/tests/megabase_prio_test*"), areas=("net", "perf", "world", "inserters", "movers")),
    TestEntry("chunk_streaming_test", "godot_scene", "chunk_streaming_test.tscn", suite="godot",
              triggers=("client/scripts/world/world.gd", "client/scripts/world/chunk_view.gd",
                        "client/scripts/world/far_chunks.gd", "client/scripts/world/frame_budget.gd",
                        "client/scripts/world/ups_governor.gd", "client/scripts/world/chunk_disk_cache.gd",
                        "client/tests/chunk_streaming*"), areas=("world", "lod", "perf", "net")),
    TestEntry("world_store_native_test", "godot_script", "world_store_native_test.gd", suite="godot",
              triggers=("client/scripts/world/world.gd", "client/scripts/world/protos.gd",
                        "client/scripts/world/aim_pick.gd", "client/scripts/world/stand_height.gd",
                        "client/native/belt_sim/src/world_store_native*", "client/tests/world_store_native*"), areas=("world", "perf")),
    TestEntry("decor_test", "godot_scene", "decor_test.tscn", suite="godot",
              triggers=("client/scripts/world/decorative*", "client/shaders/decorative*", "client/tests/decor*"), areas=("world", "render")),
    TestEntry("grass_view_cull_test", "godot_script", "grass_view_cull_test.gd", suite="godot",
              triggers=("client/scripts/world/decoratives.gd", "client/scripts/world/view_priority.gd",
                        "client/tests/grass_view_cull*"), areas=("world", "render")),
    TestEntry("mover_pick_sphere_test", "godot_script", "mover_pick_sphere_test.gd", suite="godot",
              triggers=("client/scripts/world/movers.gd", "client/tests/mover_pick_sphere*"), areas=("movers", "perf")),
    TestEntry("silo_shaft_skip_test", "godot_script", "silo_shaft_skip_test.gd", suite="godot",
              triggers=("client/scripts/world/rockets.gd", "client/scripts/world/rocket_vfx.gd",
                        "client/tests/silo_shaft_skip*"), areas=("world", "render")),
    TestEntry("parts_join_test", "godot_script", "parts_join_test.gd", suite="godot",
              triggers=("client/scripts/net/bridge.gd", "client/scripts/net/parts_join.gd", "client/tests/parts_join_test*"), areas=("net", "protocol")),
    TestEntry("clip_inbox_test", "godot_script", "clip_inbox_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/clip_inbox.gd", "client/scripts/net/parts_join.gd", "client/tests/clip_inbox_test*"), areas=("ui", "protocol")),
    TestEntry("save_under_way_test", "godot_script", "save_under_way_test.gd", suite="godot",
              triggers=("client/scripts/menu/server_launcher.gd", "client/tests/save_under_way_test*"), areas=("menu",)),
    TestEntry("server_mod_link_test", "godot_script", "server_mod_link_test.gd", suite="godot",
              triggers=("client/scripts/menu/bridge_link.gd", "client/scripts/menu/server_launcher.gd",
                        "client/native/belt_sim/src/menu_core_native*", "client/tests/server_mod_link_test*"), areas=("menu", "bridge")),
    TestEntry("test_ending_programs", "py", "tools/test_ending_programs.py", suite="fast",
              triggers=("client/scripts/menu/programs.gd", "client/scripts/menu/server_launcher.gd", "tools/belt_view_check.py", "tools/owner_game.py",
                        "tools/own_server.py", "tools/saves_in_place_check.py", "tools/bench/soak/soak.py", "launcher/tools/real_saves.py",
                        "tools/test_ending_programs.py"), areas=("menu", "tools")),
    TestEntry("test_programs_start", "py", "tools/test_programs_start.py", suite="godot",
              triggers=("client/native/belt_sim/src/programs_native*", "client/scripts/menu/programs.gd",
                        "client/tests/programs_start_probe*", "tools/test_programs_start.py"), areas=("menu",)),
    TestEntry("unix_mods_test", "godot_script", "unix_mods_test.gd", suite="godot",
              triggers=("client/scripts/menu/programs.gd", "client/scripts/menu/server_launcher.gd",
                        "client/tests/unix_mods_test*"), areas=("menu",)),
    TestEntry("mods_dir_test", "godot_script", "mods_dir_test.gd", suite="godot",
              triggers=("client/scripts/menu/paths.gd", "client/tests/mods_dir_test*"), areas=("menu",)),
    TestEntry("programs_test", "godot_script", "programs_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/programs_native*", "client/scripts/menu/programs.gd",
                        "client/tests/programs_test*"), areas=("menu",)),
    TestEntry("rcon_safe_test", "godot_script", "rcon_safe_test.gd", suite="godot",
              triggers=("client/scripts/menu/rcon.gd", "client/scripts/menu/server_launcher.gd",
                        "client/tests/rcon_safe_test*"), with_area=True, areas=("menu",)),
    TestEntry("autosave_direct_load_test", "godot_scene", "autosave_direct_load_test.tscn", suite="godot",
              triggers=("client/scripts/menu/front_end.gd", "client/scripts/menu/server_launcher.gd",
                        "client/scripts/menu/saves.gd", "client/scripts/ui/factorio/autosave_indicator.gd",
                        "client/tests/autosave_direct_load_test*"), with_area=True, areas=("menu", "ui")),
    TestEntry("menu_pause_test", "godot_scene", "menu_pause_test.tscn", suite="godot",
              triggers=("client/scripts/menu/front_end.gd", "client/scripts/menu/menu_pause.gd",
                        "client/scripts/net/game_pause.gd", "client/scripts/net/bridge.gd",
                        "client/tests/menu_pause_test*"), with_area=True, areas=("menu",)),
    # (ZENITH_PACK: the Zenith pack's arguments where it is found, else its model checks print NOT RUN.)
    # (--geometry-detail= empty: not pinned to Full, the test holds the setting itself and switches it.)
    TestEntry("menu_backdrop_items_test", "godot_scene", "menu_backdrop_items_test.tscn", suite="godot",
              args=("--", ZENITH_PACK, "--geometry-detail="),
              triggers=("client/scripts/menu/menu_background.gd", "client/scripts/world/item_cards.gd",
                        "client/tests/menu_backdrop_items_test*"), with_area=True, areas=("menu",)),
    TestEntry("menu_backdrop_items_test --detail=light", "godot_scene", "menu_backdrop_items_test.tscn", suite="godot",
              args=("--", ZENITH_PACK, "--geometry-detail=", "--detail=light"),
              triggers=("client/scripts/menu/menu_background.gd", "client/scripts/world/item_cards.gd",
                        "client/tests/menu_backdrop_items_test*"), with_area=True, areas=("menu",)),
    TestEntry("intro_message_test", "godot_scene", "intro_message_test.tscn", suite="godot",
              triggers=("client/scripts/menu/front_end.gd", "client/scripts/menu/intro_message.gd",
                        "client/tests/intro_message_test*"), with_area=True, areas=("menu",)),
    TestEntry("world_save_test", "godot_scene", "world_save_test.tscn", suite="godot",
              triggers=("client/scripts/menu/front_end.gd", "client/scripts/menu/world_save.gd",
                        "client/scripts/menu/save_files.gd", "client/scripts/menu/saves.gd",
                        "client/scripts/menu/server_launcher.gd", "client/scripts/menu/world_facts.gd", "client/scripts/menu/combine_window.gd",
                        "client/tests/world_save_test*"), with_area=True, areas=("menu", "ui")),
    TestEntry("combine_saves_test", "godot_script", "combine_saves_test.gd", suite="godot",
              triggers=("client/scripts/menu/combine_saves.gd", "client/scripts/menu/save_files.gd", "client/scripts/menu/saves.gd",
                        "client/scripts/menu/paths.gd", "client/native/belt_sim/src/menu_core_native*",
                        "client/tests/combine_saves_test*"), with_area=True, areas=("menu",)),
    TestEntry("full_disk_test", "godot_scene", "full_disk_test.tscn", suite="godot",
              triggers=("client/scripts/util/safe_file.gd", "client/scripts/menu/settings.gd", "client/scripts/menu/saves.gd",
                        "client/scripts/menu/mod_choices.gd", "client/scripts/menu/backdrop_list.gd", "client/scripts/menu/backdrop_recorder.gd",
                        "client/scripts/menu/server_launcher.gd", "client/scripts/menu/bridge_link.gd", "client/scripts/addons/addon_storage.gd",
                        "client/scripts/addons/addon_loader.gd", "client/scripts/ui/factorio/bp_library.gd", "client/scripts/ui/factorio/pins.gd",
                        "client/scripts/world/building_models.gd", "client/scripts/world/visual_turns.gd", "client/tests/full_disk_test*"),
              with_area=True, areas=("menu", "ui")),
    TestEntry("client_id_test", "godot_script", "client_id_test.gd", suite="godot",
              triggers=("client/scripts/net/client_id.gd", "client/scripts/net/bridge.gd", "client/tests/client_id_test*"),
              areas=("menu",)),
    TestEntry("world_facts_test", "godot_script", "world_facts_test.gd", suite="godot",
              triggers=("client/scripts/menu/world_facts.gd", "client/scripts/menu/save_files.gd", "client/scripts/menu/saves.gd",
                        "client/tests/world_facts_test*"), with_area=True, areas=("menu",)),
    TestEntry("world_mods_test", "godot_script", "world_mods_test.gd", suite="godot",
              triggers=("client/scripts/menu/world_mods.gd", "client/scripts/menu/save_files.gd", "client/scripts/menu/server_launcher.gd",
                        "client/tests/world_mods_test*"), with_area=True, areas=("menu",)),
    TestEntry("save_files_test", "godot_script", "save_files_test.gd", suite="godot",
              triggers=("client/scripts/menu/save_files.gd", "client/scripts/menu/saves.gd", "client/data/first_player.lua",
                        "client/native/belt_sim/src/menu_core_native*", "client/tests/save_files_test*"), with_area=True, areas=("menu",)),
    TestEntry("map_vehicles_edge_test", "godot_script", "map_vehicles_edge_test.gd", suite="godot",
              triggers=("client/scripts/player/cursor_overlay.gd", "client/scripts/world/roboport_links.gd",
                        "client/scripts/ui/factorio/map_layers.gd", "client/scripts/ui/factorio/ui_model.gd",
                        "client/tests/map_vehicles_edge_test*"), areas=("ui", "movers", "world")),
    TestEntry("mover_skip_still_test", "godot_script", "mover_skip_still_test.gd", suite="godot",
              triggers=("client/scripts/world/movers.gd", "client/tests/mover_skip_still_test*"), areas=("movers", "perf")),
    TestEntry("corpses_test", "godot_script", "corpses_test.gd", suite="godot",
              triggers=("client/scripts/world/creatures.gd", "client/scripts/world/corpse_stumps.gd", "client/scripts/world/told_remains.gd",
                        "client/scripts/world/corpse_pictures.gd", "client/scripts/addons/addon_creatures.gd", "client/shaders/corpse_picture.gdshader",
                        "client/scripts/world/frame_budget.gd", "client/native/belt_sim/src/frame_budget_native.*",
                        "client/shaders/blood_puddle.gdshader", "client/tests/corpses_test*"), areas=("movers", "world")),
    TestEntry("mover_burst_perf_test", "godot_script", "mover_burst_perf_test.gd", suite="godot",
              triggers=("client/scripts/world/movers.gd", "client/tests/mover_burst_perf_test*"), areas=("movers", "perf")),
    TestEntry("mover_pick_deferred_test", "godot_script", "mover_pick_deferred_test.gd", suite="godot",
              triggers=("client/scripts/world/movers.gd", "client/tests/mover_pick_deferred_test*"), areas=("movers", "perf")),
    TestEntry("rail_height_native_test", "godot_script", "rail_height_native_test.gd", suite="godot",
              triggers=("client/scripts/world/movers.gd", "client/native/belt_sim/src/movers_native*",
                        "client/tests/rail_height_native_test*"), areas=("movers", "perf")),
    TestEntry("movers_ingest_native_test", "godot_script", "movers_ingest_native_test.gd", suite="godot",
              triggers=("client/scripts/world/movers.gd", "client/scripts/net/message_decode.gd",
                        "client/scripts/net/bridge.gd", "client/native/belt_sim/src/movers_native*",
                        "client/native/belt_sim/src/wire_decode_native*", "client/tests/movers_ingest_native*"), areas=("movers", "protocol", "perf")),
    TestEntry("robot_sweep_native_test", "godot_script", "robot_sweep_native_test.gd", suite="godot",
              triggers=("client/scripts/world/movers.gd", "client/native/belt_sim/src/robot_sweep_native*",
                        "client/tests/robot_sweep_native*"), areas=("movers", "perf")),
    TestEntry("movers_native_test", "godot_script", "movers_native_test.gd", suite="godot",
              triggers=("client/scripts/world/movers.gd", "client/scripts/world/robot_swarm.gd",
                        "client/scripts/world/mover_records.gd", "client/scripts/world/robot_items.gd",
                        "client/scripts/world/creatures.gd", "client/scripts/world/demolishers.gd",
                        "client/scripts/world/combat.gd", "client/native/belt_sim/src/movers_native*",
                        "client/tests/movers_native_test*"), with_area=True, areas=("movers", "perf")),
    TestEntry("fluids_burner_scan_test", "godot_script", "fluids_burner_scan_test.gd", suite="godot",
              triggers=("client/scripts/world/fluids_power.gd", "client/scripts/fx/burner_fx.gd",
                        "client/scripts/fx/fx.gd", "client/tests/fluids_burner_scan_test*"), areas=("world", "perf")),
    TestEntry("decor_native_test", "godot_script", "decor_native_test.gd", suite="godot",
              triggers=("client/scripts/world/decorative*", "client/shaders/decorative*",
                        "client/native/belt_sim/src/decor_native*", "client/tests/decor*"), areas=("world", "perf")),
    TestEntry("decor_warm_test", "godot_script", "decor_warm_test.gd", suite="godot",
              triggers=("client/scripts/world/decoratives.gd", "client/tests/decor_warm_test*"), areas=("world", "perf")),
    TestEntry("decor_cull_test", "godot_script", "decor_cull_test.gd", suite="godot",
              triggers=("client/scripts/world/decoratives.gd", "client/tests/decor_cull_test*"), areas=("world", "perf")),
    TestEntry("alt_icons_native_test", "godot_scene", "alt_icons_native_test.tscn", suite="godot",
              triggers=("client/scripts/ui/factorio/alt_overlay.gd",
                        "client/native/belt_sim/src/alt_icons_native*", "client/tests/alt_icons_native*"), areas=("ui", "perf")),
    TestEntry("upscalers_test", "godot_script", "upscalers_test.gd", suite="godot",
              triggers=("client/scripts/menu/upscalers.gd", "client/scripts/menu/fsr_host.gd",
                        "client/scripts/menu/dlss_host.gd", "client/scripts/menu/settings.gd",
                        "client/scripts/menu/settings_window.gd", "client/shaders/look_pass.gdshaderinc",
                        "client/native/upscalers*", "client/tests/upscalers_test*"), areas=("render", "menu")),
    TestEntry("upscaler_look_test", "godot_script", "upscaler_look_test.gd", suite="godot",
              triggers=("client/scripts/menu/settings.gd", "client/scripts/menu/dlss_host.gd",
                        "client/scripts/world/looks.gd", "client/tests/upscaler_look_test*"), areas=("render", "menu")),
    TestEntry("terrain_decor_opt_test", "godot_script", "terrain_decor_opt_test.gd", suite="godot",
              triggers=("client/scripts/world/terrain_mesher.gd", "client/scripts/world/chunk_view.gd",
                        "client/scripts/world/visuals.gd", "client/scripts/world/decoratives.gd",
                        "client/shaders/terrain*", "client/shaders/decorative*", "client/tests/terrain_decor_opt*"), areas=("world", "render", "perf")),
    TestEntry("paving_relief_test", "godot_script", "paving_relief_test.gd", suite="godot",
              triggers=("client/scripts/world/terrain*", "client/shaders/terrain*", "client/tests/paving_relief_test.gd",
                        "client/scripts/world/model_packs.gd", "client/assets/models/packs/placeholders/pack.json"),
              with_area=True, areas=("world", "render")),
    TestEntry("water_look_test", "godot_script", "water_look_test.gd", suite="godot",
              triggers=("client/scripts/world/terrain_textures.gd", "client/shaders/water*", "client/shaders/lod_*",
                        "client/shaders/terrain_shore.gdshader", "client/native/belt_sim/src/terrain_tex_gen_native*",
                        "client/tests/water_look*"), with_area=True, areas=("world", "render")),
    TestEntry("terrain_concrete_pom_test", "godot_script", "terrain_concrete_pom_test.gd", suite="godot",
              triggers=("client/scripts/world/terrain_textures.gd", "client/shaders/terrain_common.gdshaderinc",
                        "client/scripts/switches.gd", "client/tests/terrain_concrete_pom*"), with_area=True, areas=("world", "render")),
    TestEntry("mod_files_test", "godot_script", "mod_files_test.gd", suite="godot",
              triggers=("client/scripts/world/mod_files.gd", "client/scripts/world/mod_graphics.gd",
                        "client/scripts/world/sprite_standins.gd", "client/tests/mod_files*"), areas=("addons", "models")),
    TestEntry("addons_modfiles_native_test", "godot_scene", "addons_modfiles_native_test.tscn", suite="godot",
              triggers=("client/native/belt_sim/src/biter_anim_native*", "client/native/belt_sim/src/weather_native*",
                        "client/native/belt_sim/src/mod_files_native*", "client/scripts/addons/addon_api.gd",
                        "client/scripts/addons/addon_loader.gd", "client/scripts/addons/addon_host.gd",
                        "client/scripts/world/mod_files.gd", "client/scripts/world/mod_graphics.gd",
                        "client/scripts/world/sprite_standins.gd", "client/tests/addons_modfiles_native*"), areas=("addons", "perf")),
    TestEntry("pack_motion_test", "godot_script", "pack_motion_test.gd", suite="godot",
              triggers=("client/scripts/world/model_motion.gd", "client/scripts/world/model_packs.gd",
                        "client/scripts/world/model_library.gd", "client/tests/pack_motion_test.gd",
                        "client/scripts/world/model_skin.gd", "client/scripts/world/robot_swarm.gd", "client/scripts/world/world.gd",
                        "client/native/belt_sim/src/anim_native*"), areas=("models",)),
    TestEntry("machine_motion_test", "godot_script", "machine_motion_test.gd", suite="godot",
              triggers=("client/scripts/world/factorio_motion.gd", "client/scripts/world/anim.gd",
                        "client/scripts/world/model_library.gd", "client/scripts/world/model_skin.gd",
                        "client/tests/machine_motion_test.gd"), areas=("models",)),
    TestEntry("pack_parts_test", "godot_script", "pack_parts_test.gd", suite="godot",
              triggers=("client/scripts/world/model_motion.gd", "client/scripts/world/model_packs.gd",
                        "client/scripts/world/model_library.gd", "client/tests/pack_parts_test.gd",
                        "client/scripts/world/anim.gd", "client/scripts/ui/factorio/preview_anim.gd",
                        "client/native/belt_sim/src/anim_native*"), areas=("models",)),
    # What docs/MODEL-PACK-STANDARD.md says the client reads, ignores and refuses; the starter pack loads.
    TestEntry("pack_standard_test", "godot_script", "pack_standard_test.gd", suite="godot",
              triggers=("client/scripts/world/model_packs.gd", "client/scripts/world/model_library.gd",
                        "client/scripts/world/model_motion.gd", "client/scripts/world/item_models.gd",
                        "client/scripts/world/vehicle_clips.gd", "client/scripts/world/vehicle_kinds.gd",
                        "client/scripts/world/creature_models.gd", "client/scripts/world/anim.gd",
                        "client/tests/pack_standard_test.gd", "docs/MODEL-PACK-STANDARD.md", "model-packs/starter/*",
                        "client/native/belt_sim/src/model_assets_native*"), areas=("models",)),
    TestEntry("pack_launch_test", "godot_script", "pack_launch_test.gd", suite="godot",
              triggers=("client/scripts/world/model_motion.gd", "client/scripts/world/model_packs.gd",
                        "client/scripts/world/model_library.gd", "client/tests/pack_launch_test.gd",
                        "client/scripts/world/rockets.gd", "client/scripts/world/ride.gd", "client/scripts/world/rocket_vfx.gd", "client/scripts/world/visuals.gd",
                        "client/native/belt_sim/src/environment_native*"), areas=("models",)),
    TestEntry("pack_character_test", "godot_script", "pack_character_test.gd", suite="godot",
              triggers=("client/scripts/world/model_motion.gd", "client/scripts/world/model_packs.gd",
                        "client/scripts/world/model_library.gd", "client/tests/pack_character_test.gd",
                        "client/scripts/player/character_gltf.gd", "client/scripts/player/avatar.gd",
                        "client/native/belt_sim/src/anim_native*"), areas=("models",)),
    TestEntry("pack_vehicle_test", "godot_script", "pack_vehicle_test.gd", suite="godot",
              triggers=("client/scripts/world/model_motion.gd", "client/scripts/world/model_packs.gd",
                        "client/scripts/world/model_library.gd", "client/tests/pack_vehicle_test.gd",
                        "client/scripts/world/movers.gd", "client/scripts/world/vehicle_anim.gd",
                        "client/scripts/world/vehicle_clips.gd", "client/scripts/world/vehicle_kinds.gd",
                        "client/native/belt_sim/src/anim_native*"), areas=("models",)),
    TestEntry("pack_change_vehicles_test", "godot_script", "pack_change_vehicles_test.gd", suite="godot",
              triggers=("client/scripts/world/model_packs.gd", "client/scripts/world/model_library.gd",
                        "client/tests/pack_change_vehicles_test.gd", "client/scripts/world/movers.gd",
                        "client/scripts/world/vehicle_anim.gd", "client/scripts/world/vehicle_clips.gd",
                        "client/native/belt_sim/src/anim_native*"), areas=("models",)),
    TestEntry("pack_gait_test", "godot_script", "pack_gait_test.gd", suite="godot",
              triggers=("client/scripts/world/model_motion.gd", "client/scripts/world/model_packs.gd",
                        "client/scripts/world/model_library.gd", "client/tests/pack_gait_test.gd",
                        "client/scripts/world/creature_models.gd", "client/scripts/world/creatures.gd", "client/scripts/world/movers.gd",
                        "client/native/belt_sim/src/anim_native*"), areas=("models",)),
    TestEntry("model_packs_test", "godot_script", "model_packs_test.gd", suite="godot",
              triggers=("client/scripts/world/model_packs.gd", "client/scripts/world/model_library.gd",
                        "client/scripts/world/mod_files.gd", "client/scripts/world/pack_check.gd",
                        "client/tests/model_packs*"), areas=("models", "addons")),
    TestEntry("sound_files_test", "godot_script", "sound_files_test.gd", suite="godot",
              triggers=("client/scripts/fx/sound_bank.gd", "client/scripts/world/model_packs.gd",
                        "client/scripts/world/mod_files.gd", "client/tests/sound_f*"), areas=("audio", "models")),
    TestEntry("world_sounds_test", "godot_script", "world_sounds_test.gd", suite="godot",
              triggers=("client/scripts/fx/world_sounds.gd", "client/scripts/fx/fx.gd", "client/scripts/fx/sfx.gd",
                        "client/scripts/fx/utility_sounds.gd", "client/tests/world_sounds*"), areas=("audio",)),
    TestEntry("speaker_sounds_test", "godot_scene", "speaker_sounds_test.tscn", suite="godot",
              triggers=("client/scripts/fx/speaker_sounds.gd", "client/scripts/fx/sfx.gd", "client/scripts/fx/sound_bank.gd",
                        "client/tests/speaker_sounds*"), areas=("audio",)),
    TestEntry("build_smoke_test", "godot_script", "build_smoke_test.gd", suite="godot",
              triggers=("client/scripts/fx/build_smoke.gd", "client/scripts/fx/fx.gd", "client/scripts/fx/sprite_fx.gd",
                        "client/tests/build_smoke*"), areas=("render",)),
    TestEntry("event_sounds_test", "godot_script", "event_sounds_test.gd", suite="godot",
              triggers=("client/scripts/fx/event_sounds.gd", "client/scripts/fx/sound_notes.gd", "client/scripts/fx/step_sounds.gd",
                        "client/tests/event_sounds*"), areas=("audio",)),
    TestEntry("backdrop_sound_test", "godot_script", "backdrop_sound_test.gd", suite="godot",
              triggers=("client/scripts/menu/backdrop_*.gd", "client/scripts/menu/menu_background.gd", "client/scripts/menu/front_end.gd",
                        "client/scripts/fx/sfx.gd", "client/scripts/fx/fx.gd", "client/scripts/fx/ambience.gd",
                        "client/data/menu_world*", "client/tests/backdrop_sound*"), with_area=True, areas=("audio", "menu")),
    TestEntry("backdrop_private_test", "godot_scene", "backdrop_private_test.tscn", suite="godot",
              triggers=("client/scripts/menu/backdrop_private.gd", "client/scripts/menu/backdrop_list.gd",
                        "client/tests/backdrop_private*"), areas=("menu",)),
    TestEntry("layered_music_test", "godot_script", "layered_music_test.gd", suite="godot",
              triggers=("client/scripts/fx/layered_music.gd", "client/scripts/fx/ambience.gd", "client/scripts/fx/sound_bank.gd",
                        "client/tests/layered_music*"), areas=("audio",)),
    TestEntry("open_sounds_test", "godot_script", "open_sounds_test.gd", suite="godot",
              triggers=("client/scripts/fx/open_sounds.gd", "client/scripts/fx/sfx.gd", "client/scripts/fx/sound_bank.gd",
                        "client/scripts/ui/factorio/machine_screen.gd", "client/tests/open_sounds*"), areas=("audio", "ui")),
    TestEntry("item_sounds_test", "godot_script", "item_sounds_test.gd", suite="godot",
              triggers=("client/scripts/fx/item_sounds.gd", "client/tests/item_sounds*"), areas=("audio",)),
    TestEntry("utility_sounds_test", "godot_script", "utility_sounds_test.gd", suite="godot",
              triggers=("client/scripts/fx/utility_sounds.gd", "client/scripts/fx/sfx.gd", "client/scripts/fx/sound_bank.gd",
                        "client/tests/utility_sounds*"), areas=("audio",)),
    TestEntry("model_preview_test", "godot_script", "model_preview_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/model_preview.gd", "client/scripts/world/model_library.gd",
                        "client/scripts/world/ground_height.gd", "client/tests/model_preview*"), areas=("models", "ui", "render")),
    TestEntry("belt_caps_test", "godot_script", "belt_caps_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_caps.gd", "client/scripts/world/model_library.gd",
                        "client/tests/belt_caps*"), areas=("models", "belts")),
    TestEntry("geometry_detail_test", "godot_script", "geometry_detail_test.gd", suite="godot",
              triggers=("client/scripts/menu/settings.gd", "client/scripts/menu/settings_window.gd", "client/tests/geometry_detail*"), areas=("inserters", "render", "models")),
    TestEntry("geometry_detail_test --geometry-detail=light", "godot_script", "geometry_detail_test.gd",
              args=("--", "--geometry-detail=light"), suite="godot",
              triggers=("client/scripts/menu/settings.gd", "client/tests/geometry_detail*"), areas=("inserters", "render", "models")),
    TestEntry("autosave_indicator_test", "godot_script", "autosave_indicator_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/autosave_indicator.gd", "client/tests/autosave_indicator*"), areas=("ui",)),
    TestEntry("depth_prepass_test", "godot_script", "depth_prepass_test.gd", suite="godot",
              triggers=("client/scripts/menu/settings.gd", "client/scripts/world/ao_zoom.gd", "client/tests/depth_prepass*"), areas=("render", "lod")),
    TestEntry("depth_prepass_test --ssao=on", "godot_script", "depth_prepass_test.gd",
              args=("--", "--ssao=on"), suite="godot",
              triggers=("client/scripts/menu/settings.gd", "client/scripts/world/ao_zoom.gd", "client/tests/depth_prepass*"), areas=("render", "lod")),
    TestEntry("depth_prepass_test --depth-prepass=on", "godot_script", "depth_prepass_test.gd",
              args=("--", "--depth-prepass=on"), suite="godot",
              triggers=("client/scripts/menu/settings.gd", "client/scripts/world/ao_zoom.gd", "client/tests/depth_prepass*"), areas=("render", "lod")),
    TestEntry("contact_cull_test", "godot_script", "contact_cull_test.gd", suite="godot",
              triggers=("client/scripts/world/contact_shade.gd", "client/shaders/contact_shade.gdshader",
                        "client/tests/contact_cull*"), areas=("render", "lod")),
    TestEntry("megabase_shaders_test", "godot_script", "megabase_shaders_test.gd", suite="godot",
              triggers=("client/shaders/god_rays.gdshader", "client/scripts/world/god_rays.gd",
                        "client/shaders/smog.gdshader", "client/scripts/world/pollution.gd",
                        "client/shaders/remote_fog.gdshader", "client/scripts/world/remote_fog.gd",
                        "client/scripts/world/ao_zoom.gd",
                        "client/scripts/world/contact_shade.gd", "client/shaders/contact_shade.gdshader",
                        "client/shaders/lod_common.gdshaderinc",
                        "client/tests/megabase_shaders_test.gd"), with_area=True, areas=("render", "perf")),
    TestEntry("mist_treetops_test", "godot_script", "mist_treetops_test.gd", suite="godot",
              triggers=("client/scripts/world/remote_fog.gd", "client/shaders/mist_treetops.gdshader",
                        "client/tests/mist_treetops*"), areas=("render", "perf", "world")),
    TestEntry("turret_ranges_test", "godot_script", "turret_ranges_test.gd", suite="godot",
              triggers=("client/scripts/player/turret_ranges.gd", "client/tests/turret_ranges*"), areas=("movers", "ui")),
    TestEntry("train_vis_test", "godot_script", "train_vis_test.gd", suite="godot",
              triggers=("client/scripts/player/train_vis.gd", "client/scripts/player/rail_blocks.gd",
                        "client/scripts/menu/factorio_settings.gd", "client/tests/train_vis*"), areas=("movers", "ui")),
    TestEntry("rail_avoid_test", "godot_script", "rail_avoid_test.gd", suite="godot",
              triggers=("client/scripts/player/rail_planner.gd", "client/scripts/player/rail_obstacles.gd",
                        "client/tests/rail_avoid*"), areas=("movers",)),
    TestEntry("highlight_rail_native_test", "godot_script", "highlight_rail_native_test.gd", suite="godot",
              triggers=("client/scripts/player/cursor_overlay.gd", "client/scripts/player/turret_ranges.gd",
                        "client/scripts/player/rail_planner.gd", "client/scripts/player/rail_obstacles.gd",
                        "client/native/belt_sim/src/highlight_native*",
                        "client/native/belt_sim/src/rail_planner_native*",
                        "client/tests/highlight_rail_native*"), areas=("movers", "render", "perf")),
    TestEntry("belt_cover_test", "godot_script", "belt_cover_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_return.gd", "client/shaders/factorio_material.gdshaderinc",
                        "client/tests/belt_cover*"), areas=("belts", "render")),
    TestEntry("night_vision_test", "godot_script", "night_vision_test.gd", suite="godot",
              triggers=("client/scripts/ui/night_vision_overlay.gd", "client/scripts/ui/factorio/night_vision_icon.gd",
                        "client/scripts/fx/step_sounds.gd", "client/tests/night_vision*"), areas=("ui", "render")),
    TestEntry("qol_tooltips_test", "godot_scene", "qol_tooltips_test.tscn", suite="godot",
              triggers=("client/scripts/ui/tooltip_keys.gd", "client/tests/qol_tooltips*"), areas=("ui",)),
    TestEntry("belt_lane_inset_test", "godot_script", "belt_lane_inset_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_lane_inset.gd", "client/scripts/world/belt_items.gd",
                        "client/tests/belt_lane_inset*", "client/scripts/world/model_packs.gd"), areas=("belts", "models")),
    TestEntry("contact_belt_under_test", "godot_script", "contact_belt_under_test.gd", suite="godot",
              triggers=("client/scripts/world/contact_shade.gd", "client/scripts/world/belt_return.gd",
                        "client/tests/contact_belt_under*"), areas=("render", "belts")),
    TestEntry("belt_sim_replay split_wait hints on", "godot_script", "belt_sim_replay.gd",
              args=(*_SPLIT_WAIT, "--split-hints=6", "--max-off=0"), suite="godot",
              triggers=("client/scripts/world/belt_sim.gd", "client/native/belt_sim/**",
                        "client/tests/belt_sim_replay*", "client/tests/data/belt_sim_split_wait*"), areas=("belts",)),
    TestEntry("belt_sim_replay split_wait hints off", "godot_script", "belt_sim_replay.gd",
              args=(*_SPLIT_WAIT, "--min-off=1"), suite="godot",
              triggers=("client/scripts/world/belt_sim.gd", "client/native/belt_sim/**",
                        "client/tests/belt_sim_replay*", "client/tests/data/belt_sim_split_wait*"), areas=("belts",)),
    # The walk (BeltSim.gap_walk, --belt-sim-walk) and the side-load's rule and limit on two cuts of real recordings
    # (tools/belt_live, Factorio 2.1.24; 700 ticks each): a main belt that backs up from its end with a side belt
    # joining (the walk alone has every item right), and a side belt each side of a main belt with random gaps (the
    # walk with the side-load's rule and limit has every item right). Without them the old rules are far off.
    TestEntry("belt_sim_replay walk block on", "godot_script", "belt_sim_replay.gd",
              args=(*_WALK_BLOCK, "--belt-sim-walk=on", "--max-off=0"), suite="godot", triggers=_WALK_TRIGGERS, areas=("belts",)),
    TestEntry("belt_sim_replay walk block off", "godot_script", "belt_sim_replay.gd",
              args=(*_WALK_BLOCK, "--min-off=10000"), suite="godot", triggers=_WALK_TRIGGERS, areas=("belts",)),
    TestEntry("belt_sim_replay walk side on", "godot_script", "belt_sim_replay.gd",
              args=(*_WALK_SIDE, "--belt-sim-walk=on", "--belt-sim-side-rule=on", "--belt-sim-side-limit=on", "--max-off=0"),
              suite="godot", triggers=_WALK_TRIGGERS, areas=("belts",)),
    TestEntry("belt_sim_replay walk side off", "godot_script", "belt_sim_replay.gd",
              args=(*_WALK_SIDE, "--min-off=10000"), suite="godot", triggers=_WALK_TRIGGERS, areas=("belts",)),
    # (Reads of the side-load's lanes given 6 ticks late: aged by the walk, 15 item-ticks off; today's way, 19,322.)
    TestEntry("belt_sim_replay walk late reads on", "godot_script", "belt_sim_replay.gd",
              args=(*_WALK_SIDE, *_WALK_ALL, "--late-reads=6", "--max-off=40"), suite="godot", triggers=_WALK_TRIGGERS, areas=("belts",)),
    TestEntry("belt_sim_replay walk late reads off", "godot_script", "belt_sim_replay.gd",
              args=(*_WALK_SIDE, "--late-reads=6", "--min-off=10000"), suite="godot", triggers=_WALK_TRIGGERS, areas=("belts",)),
    # (Six splitters recorded from the tick they are built: from the reset state 3,266 item-ticks off; today, the
    # first turns taken from the game, 20,658.)
    TestEntry("belt_sim_replay split state on", "godot_script", "belt_sim_replay.gd",
              args=(*_SPLIT_RESET, *_WALK_ALL, "--belt-sim-split-state=on", "--split-reset", "--max-off=4000"),
              suite="godot", triggers=_WALK_TRIGGERS + ("client/tests/data/belt_split_reset*",), areas=("belts",)),
    TestEntry("belt_sim_replay split state off", "godot_script", "belt_sim_replay.gd",
              args=(*_SPLIT_RESET, "--min-off=15000"),
              suite="godot", triggers=_WALK_TRIGGERS + ("client/tests/data/belt_split_reset*",), areas=("belts",)),
    TestEntry("belt_sim_native_test", "godot_script", "belt_sim_native_test.gd",
              args=("--", "--belt-engine=v1"), suite="godot",
              triggers=("client/scripts/world/belt_sim.gd", "client/native/belt_sim/**",
                        "client/scripts/native_library.gd",
                        "client/tests/belt_sim_native*", "client/tests/data/belt_sim_*"), areas=("belts", "perf")),
    # The Lines engine (v2, client/native/belt_sim/src/lines_v2*): its own test, and the committed walk recordings
    # replayed through it beside model.py (0 item-ticks off, a late copy of every event through the rewind window).
    TestEntry("belt_lines_v2_test", "godot_script", "belt_lines_v2_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/lines_v2*", "client/native/belt_sim/src/belt_lines_native*",
                        "client/native/bin/*", "client/tests/belt_lines_v2*"), areas=("belts", "perf")),
    TestEntry("belt_v2_invariants_test", "godot_script", "belt_v2_invariants_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/lines_v2*", "client/native/belt_sim/src/belt_lines_native*",
                        "client/native/bin/*", "client/tests/belt_v2_invariants_test.gd"), areas=("belts",)),
    TestEntry("belt_v2_scoped_undo_test", "godot_script", "belt_v2_scoped_undo_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/lines_v2*", "client/native/belt_sim/src/belt_lines_native*",
                        "client/native/bin/*", "client/tests/belt_v2_scoped_undo_test.gd"), areas=("belts",)),
    TestEntry("belt_v2_conservation_test", "godot_script", "belt_v2_conservation_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/lines_v2*", "client/native/belt_sim/src/belt_lines_native*",
                        "client/scripts/world/belt_v2_adapter.gd", "client/native/bin/*",
                        "client/tests/belt_v2_conservation_test.gd"), areas=("belts",)),
    TestEntry("belt_v2_independence_test", "godot_script", "belt_v2_independence_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/lines_v2*", "client/native/belt_sim/src/belt_lines_native*",
                        "client/native/bin/*", "client/tests/belt_v2_independence_test.gd"), areas=("belts",)),
    TestEntry("belt_lines_patch_test", "godot_script", "belt_lines_patch_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/lines_v2*", "client/native/belt_sim/src/belt_lines_native*",
                        "client/native/bin/*", "client/tests/belt_lines_patch*"), areas=("belts",)),
    TestEntry("lines_replay v2 recordings", "py", "tools/belt_live/lines_replay.py",
              args=("--late", "4", "--assert-zero",
                    "belt_walk_block,belt_walk_side,belt_sim_small,belt_split_reset,belt_sim_split_wait"),
              suite="godot",
              triggers=("client/native/belt_sim/src/lines_v2*", "client/native/belt_sim/src/belt_lines_native*",
                        "client/native/bin/*", "client/tests/belt_lines_v2*", "tools/belt_live/lines_replay.py",
                        "tools/belt_live/model.py", "tools/belt_live/predict.py", "tools/belt_live/topo.py"), areas=("belts", "protocol")),
    # (M2) the same recordings with v2 predicting the splitters and side-loads itself (--predict): v2 = model.py on
    # every item-tick, 0 off where model.py is.
    TestEntry("lines_replay v2 predicted", "py", "tools/belt_live/lines_replay.py",
              args=("--predict", "--late", "4", "--assert-zero", "belt_walk_side,belt_sim_split_wait",
                    "--assert-model", "belt_walk_side,belt_sim_split_wait,belt_split_reset", "--",
                    "client/tests/data/belt_walk_side.json", "client/tests/data/belt_sim_split_wait.json",
                    "client/tests/data/belt_split_reset.json"),
              suite="godot",
              triggers=("client/native/belt_sim/src/lines_v2*", "client/native/belt_sim/src/belt_lines_native*",
                        "client/native/bin/*", "client/tests/belt_lines_v2*", "tools/belt_live/lines_replay.py",
                        "tools/belt_live/model.py", "tools/belt_live/predict.py", "tools/belt_live/topo.py"), areas=("belts", "protocol")),
    # (lt-v2-prio) splitter input priority changed mid-run, cut from Factorio 2.1 recordings (inprio_measure.py --cut):
    # outputs freed a slot at a time, and a backed-up side-load T-junction; v2 0 off and = model.py (fails with
    # --set in_prio_game=off, the old rule)
    TestEntry("lines_replay v2 input priority", "py", "tools/belt_live/lines_replay.py",
              args=("--predict", "--late", "4", "--assert-zero", "belt_inprio_clear,belt_inprio_tj",
                    "--assert-model", "belt_inprio_clear,belt_inprio_tj", "--",
                    "client/tests/data/belt_inprio_clear.json", "client/tests/data/belt_inprio_tj.json"),
              suite="godot",
              triggers=("client/native/belt_sim/src/lines_v2*", "client/native/belt_sim/src/belt_lines_native*",
                        "client/native/bin/*", "client/tests/belt_lines_v2*", "tools/belt_live/lines_replay.py",
                        "tools/belt_live/model.py", "tools/belt_live/predict.py", "tools/belt_live/topo.py",
                        "client/tests/data/belt_inprio_*"), areas=("belts", "protocol")),
    # (--belt-v2-ug-join) side belts onto undergrounds, cut from Factorio 2.1 recordings (v2/ug_join.py cut): v2 0 off and
    # = model.py (9,517 and 29,878 item-ticks off with --ug-join off)
    TestEntry("lines_replay v2 underground joins", "py", "tools/belt_live/lines_replay.py",
              args=("--predict", "--late", "4", "--assert-zero", "belt_ug_join_entrance,belt_ug_join_exit",
                    "--assert-model", "belt_ug_join_entrance,belt_ug_join_exit", "--",
                    "client/tests/data/belt_ug_join_entrance.json", "client/tests/data/belt_ug_join_exit.json"),
              suite="godot",
              triggers=("client/native/belt_sim/src/lines_v2*", "client/native/belt_sim/src/belt_lines_native*",
                        "client/native/bin/*", "client/tests/belt_lines_v2*", "tools/belt_live/lines_replay.py",
                        "tools/belt_live/model.py", "tools/belt_live/predict.py", "tools/belt_live/topo.py",
                        "client/tests/data/belt_ug_join_*"), areas=("belts", "protocol")),
    # (--belt-v2-side-step) side belts onto belts of another speed, the same way: 0 off and = model.py (11,184 off without it)
    TestEntry("lines_replay v2 side step", "py", "tools/belt_live/lines_replay.py",
              args=("--predict", "--late", "4", "--set", "side_step=on", "--assert-zero", "belt_side_step",
                    "--assert-model", "belt_side_step", "--", "client/tests/data/belt_side_step.json"),
              suite="godot",
              triggers=("client/native/belt_sim/src/lines_v2*", "client/native/belt_sim/src/belt_lines_native*",
                        "client/native/bin/*", "client/tests/belt_lines_v2*", "tools/belt_live/lines_replay.py",
                        "tools/belt_live/model.py", "tools/belt_live/predict.py", "tools/belt_live/topo.py",
                        "client/tests/data/belt_side_step*"), areas=("belts", "protocol")),
    # Belt v2's v1-wire adapter and router (--belt-engine=v2): made-up updates, and the track fixture's recorded stream
    # scored against the game's items (skips without the fixture; no ledger break).
    TestEntry("belt_v2_adapter_test", "godot_script", "belt_v2_adapter_test.gd", suite="godot", triggers=_V2_TRIGGERS, areas=("belts",)),
    TestEntry("inserter_pick_test", "godot_script", "inserter_pick_test.gd", suite="godot",
              triggers=("client/scripts/world/ie_picks.gd", "client/scripts/world/inserter_arms.gd", "client/scripts/main.gd",
                        "client/scripts/world/belt_v2_adapter.gd", "client/tests/inserter_pick_test.gd"), areas=("inserters", "belts")),
    TestEntry("belt_v2_own_actions_test", "godot_script", "belt_v2_own_actions_test.gd", suite="godot",
              triggers=_V2_TRIGGERS + ("client/scripts/world/belt_items.gd",), areas=("belts",)),
    TestEntry("belt_v2_edge_flow_test", "godot_script", "belt_v2_edge_flow_test.gd", suite="godot", triggers=_V2_TRIGGERS, areas=("belts",)),
    TestEntry("belt_v2_full_hold_test", "godot_script", "belt_v2_full_hold_test.gd", suite="godot", triggers=_V2_TRIGGERS, areas=("belts",)),
    TestEntry("belt_v2_edge_hist_test", "godot_script", "belt_v2_edge_hist_test.gd", suite="godot", triggers=_V2_TRIGGERS, areas=("belts",)),
    TestEntry("belt_v2_wire_m2_test", "godot_script", "belt_v2_wire_m2_test.gd", suite="godot", triggers=_V2_TRIGGERS, areas=("belts", "protocol")),
    TestEntry("belt_v2_cross_date_test", "godot_script", "belt_v2_cross_date_test.gd", suite="godot", triggers=_V2_TRIGGERS, areas=("belts",)),
    TestEntry("belt_v2_stress_test", "godot_script", "belt_v2_stress_test.gd", suite="godot",
              triggers=_V2_TRIGGERS + ("client/tests/belt_v2_stress_test.gd",), areas=("belts", "inserters", "protocol")),
    TestEntry("belt_v2_router_m2_test", "godot_script", "belt_v2_router_m2_test.gd", suite="godot", triggers=_V2_TRIGGERS, areas=("belts",)),
    TestEntry("belt_v2_ug_join_test", "godot_script", "belt_v2_ug_join_test.gd", suite="godot", triggers=_V2_TRIGGERS, areas=("belts",)),
    TestEntry("belt_v2_side_join_test", "godot_script", "belt_v2_side_join_test.gd", suite="godot", triggers=_V2_TRIGGERS, areas=("belts",)),
    TestEntry("belt_v2_hsw_and_hrun_test", "godot_script", "belt_v2_hsw_and_hrun_test.gd", suite="godot",
              triggers=_V2_TRIGGERS + ("client/scripts/net/wire_decode.gd", "client/scripts/net/bridge.gd",
                                      "client/scripts/world/belt_items.gd", "client/native/belt_sim/src/wire_decode_native.cpp"),
              areas=("belts", "protocol")),
    TestEntry("belt_v2_det_split_test", "godot_script", "belt_v2_det_split_test.gd", suite="godot",
              triggers=_V2_TRIGGERS, areas=("belts",)),
    TestEntry("belt_v2_fixture_stop_test", "godot_script", "belt_v2_fixture_stop_test.gd", suite="godot",
              triggers=("client/tests/belt_v2_fixture*",), areas=("belts",)),
    # (--min-same: just under the score the fixture had when it was set: 93.46 %, two runs alike, headless on the desktop with the
    # fixture track-uncapped and the Windows release library; raise it as belts get better)
    TestEntry("belt_v2_fixture_test track", "godot_script", "belt_v2_fixture_test.gd", args=("--", _v2_fixture(), "--min-same=93.4"),
              suite="godot", triggers=_V2_TRIGGERS, areas=("belts",)),
    # --belt-v2-playback: a made-up recording, and a fixture's readings every 6 ticks and every tick against its truth
    TestEntry("belt_v2_playback_test", "godot_script", "belt_v2_playback_test.gd", args=_playback_args(), suite="godot",
              triggers=("client/native/belt_sim/src/belt_playback*", "client/native/belt_sim/src/belt_lines_draw_*",
                        "client/scripts/world/belt_lines_draw.gd", "client/native/bin/*",
                        "client/tests/belt_v2_playback_test.gd", "tools/belt_playback_make.py"), areas=("belts",)),
    # --belt-playback=live: made-up `pb` messages beside a real engine, each item drawn once and without a jump
    TestEntry("belt_playback_live_test", "godot_script", "belt_playback_live_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/belt_playback_live*", "client/native/belt_sim/src/belt_lines_draw_*",
                        "client/scripts/world/belt_lines_draw.gd", "client/scripts/net/belt_playback.gd",
                        "client/native/bin/*", "client/tests/belt_playback_live_test.gd"), areas=("belts",)),
    # the same switch in a client as it starts: Bridge is made before the native library is loaded
    TestEntry("belt_playback_reader_test", "godot_script", "belt_playback_reader_test.gd", args=("--", "--belt-playback=live"), suite="godot",
              triggers=("client/scripts/net/belt_playback.gd", "client/scripts/net/bridge.gd", "client/scripts/native_library.gd",
                        "client/tests/belt_playback_reader_test.gd"), areas=("belts",)),
    TestEntry("test_belt_playback", "py", "tools/test_belt_playback.py", suite="fast",
              triggers=("tools/belt_playback_*.py", "tools/test_belt_playback.py", "tools/belt_truth_fixture.py"),
              areas=("belts", "tools")),
    # The Lines engine's drawing (v2, belt_lines_draw_native*, belt_lines_draw.gd, the shader twin's steps).
    # (v2-worker-cost) belt v2's worker optimisations (group id list, the capture's undo index and pooled sweep) give the
    # same observe results, engine and drawing tables as before, update by update (seeded workload)
    TestEntry("belt_v2_worker_cost_test", "godot_script", "belt_v2_worker_cost_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/lines_v2*", "client/native/belt_sim/src/belt_lines_*",
                        "client/native/bin/*", "client/tests/belt_v2_worker_cost*"), areas=("belts", "perf")),
    TestEntry("belt_lines_draw_test", "godot_script", "belt_lines_draw_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/lines_v2*", "client/native/belt_sim/src/belt_lines_*",
                        "client/native/bin/*", "client/tests/belt_lines_draw*", "client/scripts/world/belt_lines_draw*",
                        "client/shaders/belt_lines_v2*", "client/scripts/world/belt_truth_log.gd"), areas=("belts", "render")),
    TestEntry("belt_blend_limit_test", "godot_script", "belt_blend_limit_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/belt_lines_draw*", "client/native/bin/*", "client/tests/belt_blend_limit*",
                        "client/tests/belt_v2_gpu_decode.gd", "client/shaders/belt_lines_v2*"), areas=("belts", "render")),
    TestEntry("belt_lines_v2_gpu_test", "godot_script", "belt_lines_v2_gpu_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/lines_v2*", "client/native/belt_sim/src/belt_lines_*",
                        "client/native/belt_sim/src/belt_records_native.cpp", "client/native/belt_sim/src/belt_native_common.h",
                        "client/native/bin/*", "client/tests/belt_lines_v2_gpu*", "client/scripts/world/belt_lines_*",
                        "client/scripts/world/item_cards.gd", "client/shaders/belt_lines_v2*",
                        "client/shaders/belt_path.gdshaderinc", "client/shaders/item_contact.gdshader"), areas=("belts", "render")),
    TestEntry("belt_v2_gpu_decode_test", "godot_script", "belt_v2_gpu_decode_test.gd", suite="godot",
              triggers=("client/tests/belt_v2_gpu_decode*", "client/native/belt_sim/src/belt_lines_draw_gpu*",
                        "client/scripts/world/belt_lines_draw.gd", "client/scripts/world/belt_lines_v2_gpu.gd"),
              areas=("belts", "render")),
    TestEntry("belt_fixes_test", "godot_script", "belt_fixes_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_sim.gd", "client/native/belt_sim/src/belt_sim_native*",
                        "client/tests/belt_fixes*"), areas=("belts",)),
    TestEntry("belt_sim_walls_test", "godot_script", "belt_sim_walls_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_sim.gd", "client/native/belt_sim/src/belt_sim_native*",
                        "client/tests/belt_sim_walls*"), areas=("belts",)),
    TestEntry("belt_items_native_test", "godot_script", "belt_items_native_test.gd", suite="godot",
              triggers=("client/scripts/world/item_cards.gd", "client/scripts/world/belt_items.gd",
                        "client/native/belt_sim/**", "client/tests/belt_items_native*"), areas=("belts", "perf")),
    TestEntry("belt_relook_test", "godot_script", "belt_relook_test.gd",
              args=("--", "--belt-engine=v1"), suite="godot",
              triggers=("client/scripts/world/belt_items.gd", "client/native/belt_sim/src/belt_draw_native*",
                        "client/tests/belt_relook*"), areas=("belts",)),
    TestEntry("belt_splitter_fix_test", "godot_script", "belt_splitter_fix_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_sim.gd", "client/scripts/world/belt_lattice.gd",
                        "client/scripts/world/belt_items.gd", "client/native/belt_sim/**",
                        "client/tests/belt_splitter_fix*"), areas=("belts",)),
    TestEntry("belt_split_stall_test", "godot_script", "belt_split_stall_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_sim.gd", "client/scripts/world/belt_items.gd",
                        "client/native/belt_sim/**", "client/tests/belt_split_stall*"), areas=("belts",)),
    TestEntry("belt_split_packed_test", "godot_script", "belt_split_packed_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_sim.gd", "client/scripts/world/belt_items.gd",
                        "client/native/belt_sim/**", "client/tests/belt_split_packed*"), areas=("belts",)),
    TestEntry("belt_bends_test", "godot_script", "belt_bends_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_items.gd", "client/scripts/world/belt_lattice.gd",
                        "client/scripts/world/belt_lane_inset.gd", "client/native/belt_sim/**", "client/tests/belt_bends*"), areas=("belts",)),
    TestEntry("inserter_events_test", "godot_script", "inserter_events_test.gd", suite="godot",
              triggers=("client/scripts/world/inserter_swing.gd", "client/scripts/world/inserter_arms.gd", "client/tests/inserter_events*"),
              areas=("inserters",)),
    TestEntry("belt_curve_speed_test", "godot_script", "belt_curve_speed_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_items.gd", "client/scripts/world/belt_lattice.gd",
                        "client/scripts/world/belt_lane_inset.gd", "client/native/belt_sim/**",
                        "client/tests/belt_curve_speed*", "client/tests/belt_bends_test.gd"), areas=("belts",)),
    TestEntry("belt_load_hold_test", "godot_script", "belt_load_hold_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_sim.gd", "client/scripts/world/belt_items.gd",
                        "client/native/belt_sim/**", "client/tests/belt_load_hold*"), areas=("belts",)),
    TestEntry("belt_tjunction_test", "godot_script", "belt_tjunction_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_sim.gd", "client/scripts/world/belt_items.gd",
                        "client/native/belt_sim/**", "client/tests/belt_tjunction*"), areas=("belts",)),
    TestEntry("belt_side_join_test", "godot_script", "belt_side_join_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_sim.gd", "client/scripts/world/belt_items.gd",
                        "client/native/belt_sim/**", "client/tests/belt_side_join*"), areas=("belts",)),
    TestEntry("belt_verify_ease_test", "godot_script", "belt_verify_ease_test.gd",
              args=("--", "--belt-engine=v1"), suite="godot",
              triggers=("client/scripts/world/belt_items.gd", "client/scripts/world/belt_sim.gd",
                        "client/native/belt_sim/**", "client/tests/belt_verify_ease*"), areas=("belts",)),
    TestEntry("belt_side_glide_test", "godot_script", "belt_side_glide_test.gd",
              args=("--", "--belt-engine=v1"), suite="godot",
              triggers=("client/scripts/world/belt_items.gd", "client/native/belt_sim/**",
                        "client/tests/belt_side_glide*"), areas=("belts",)),
    TestEntry("belt_lattice_unison_test", "godot_script", "belt_lattice_unison_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_lattice.gd", "client/scripts/world/belt_items.gd",
                        "client/native/belt_sim/**", "client/tests/belt_lattice_unison*"), areas=("belts",)),
    TestEntry("belt_lattice_stack_test", "godot_script", "belt_lattice_stack_test.gd",
              args=("--", "--belt-engine=v1"), suite="godot",
              triggers=("client/scripts/world/belt_lattice.gd", "client/scripts/world/belt_sim.gd",
                        "client/scripts/world/belt_items.gd", "client/scripts/world/belt_mv.gd",
                        "client/native/belt_sim/**", "client/tests/belt_lattice_stack*"), areas=("belts",)),
    TestEntry("belt_band_sweep_test", "godot_script", "belt_band_sweep_test.gd",
              args=("--", "--belt-engine=v1"), suite="godot",
              triggers=("client/scripts/world/belt_items.gd", "client/scripts/world/belt_lattice.gd",
                        "client/scripts/world/item_cards.gd", "client/native/belt_sim/**",
                        "client/tests/belt_band_sweep*"), areas=("belts", "lod")),
    TestEntry("belt_replay_lockstep_test", "godot_script", "belt_replay_lockstep_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_items.gd", "client/scripts/net/bridge.gd",
                        "client/tests/belt_replay_lockstep*"), areas=("belts",)),
    TestEntry("belt_clock_margin_test", "godot_script", "belt_clock_margin_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_clock_margin.gd", "client/scripts/world/belt_items.gd",
                        "client/tests/belt_clock_margin*"), areas=("belts",)),
    TestEntry("belt_clock_sync_test", "godot_script", "belt_clock_sync_test.gd", suite="godot",
              triggers=("client/scripts/world/game_clock.gd", "client/scripts/world/belt_blur.gd",
                        "client/scripts/world/belt_items.gd", "client/shaders/factorio_material.gdshaderinc",
                        "client/project.godot", "client/tests/belt_clock_sync*"), areas=("belts", "render")),
    TestEntry("clock_resync_test", "godot_script", "clock_resync_test.gd", suite="godot",
              triggers=("client/scripts/world/game_clock.gd", "client/tests/clock_resync*"), areas=("belts", "net")),
    TestEntry("clock_budget_native_test", "godot_script", "clock_budget_native_test.gd", suite="godot",
              triggers=("client/scripts/world/game_clock.gd", "client/scripts/world/frame_budget.gd",
                        "client/native/belt_sim/src/game_clock_native*",
                        "client/native/belt_sim/src/frame_budget_native*",
                        "client/tests/clock_budget_native*"), areas=("belts", "perf")),
    TestEntry("chunk_build_native_test", "godot_script", "chunk_build_native_test.gd", suite="godot",
              triggers=("client/scripts/world/chunk_view.gd", "client/native/belt_sim/src/chunk_build_native*",
                        "client/native/belt_sim/src/belt_native_common*", "client/tests/chunk_build_native*"), areas=("world", "perf")),
    TestEntry("belt_sched_test", "godot_script", "belt_sched_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_sched.gd", "client/tests/belt_sched*"), areas=("belts",)),
    TestEntry("belt_group_sum_test", "godot_script", "belt_group_sum_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_groups.gd", "client/scripts/world/belt_sim.gd",
                        "client/native/belt_sim/src/belt_sim_native*", "client/tests/belt_group_sum*"), areas=("belts",)),
    TestEntry("belt_group_verify_test", "godot_script", "belt_group_verify_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_groups.gd", "client/scripts/world/belt_sim.gd",
                        "client/native/belt_sim/src/belt_sim_native*", "client/tests/belt_group_verify*"), areas=("belts",)),
    TestEntry("belt_truth_shot_test", "godot_script", "belt_truth_shot_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_truth_log.gd", "client/tests/belt_truth_shot*"), areas=("belts", "render")),
    TestEntry("belt_verify_stats_test", "godot_script", "belt_verify_stats_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_verify_stats.gd", "client/scripts/debug/belt_verify_hud.gd",
                        "client/scripts/world/belt_items.gd", "client/scripts/net/bridge.gd",
                        "client/scripts/world/belt_groups.gd", "client/tests/belt_verify_stats*"), areas=("belts", "ui")),
    TestEntry("belt_all_switches_test", "godot_script", "belt_all_switches_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_sim.gd", "client/scripts/world/belt_items.gd",
                        "client/native/belt_sim/src/belt_sim_native*", "client/tests/belt_all_switches*"), areas=("belts",)),
    TestEntry("belt_g1a_test", "godot_script", "belt_g1a_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_items.gd", "client/scripts/switches.gd",
                        "client/native/belt_sim/src/belt_sim_native*", "client/native/belt_sim/src/belt_draw_native*",
                        "client/tests/belt_g1a*"), areas=("belts",)),
    TestEntry("belt_g1_root_fixes_test", "godot_script", "belt_g1_root_fixes_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_sim.gd", "client/scripts/world/belt_lattice.gd",
                        "client/scripts/world/belt_items.gd", "client/scripts/switches.gd",
                        "client/native/belt_sim/src/belt_sim_native*", "client/native/belt_sim/src/belt_lattice_native*",
                        "client/tests/belt_g1_root_fixes*"), areas=("belts",)),
    TestEntry("belt_g3_sim_draw_test", "godot_script", "belt_g3_sim_draw_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_items.gd", "client/scripts/world/belt_mv.gd",
                        "client/scripts/switches.gd", "client/native/belt_sim/src/belt_sim_native*",
                        "client/native/belt_sim/src/belt_draw_native*", "client/native/belt_sim/src/belt_mv_native*",
                        "client/tests/belt_g3_sim_draw*"), areas=("belts",)),
    TestEntry("belt_g4_client_test", "godot_script", "belt_g4_client_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_items.gd", "client/scripts/world/belt_predict.gd",
                        "client/scripts/world/belt_sim.gd", "client/scripts/world/belt_verify_stats.gd",
                        "client/scripts/switches.gd", "client/native/belt_sim/src/belt_sim_native*",
                        "client/tests/belt_g4_client*"), areas=("belts",)),
    TestEntry("belt_hsw_test", "godot_script", "belt_hsw_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_items.gd", "client/scripts/world/belt_predict.gd",
                        "client/scripts/world/belt_sim.gd", "client/scripts/net/bridge.gd",
                        "client/scripts/main.gd", "client/scripts/switches.gd",
                        "client/native/belt_sim/src/belt_sim_native*", "client/tests/belt_hsw*"), areas=("belts", "inserters")),
    TestEntry("belt_g4d_split_quiet_test", "godot_script", "belt_g4d_split_quiet_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_items.gd", "client/scripts/world/belt_sim.gd",
                        "client/scripts/world/belt_verify_stats.gd", "client/scripts/net/bridge.gd",
                        "client/scripts/switches.gd", "client/scripts/ui/factorio/debug_menu.gd",
                        "client/native/belt_sim/src/belt_sim_native*", "client/tests/belt_g4d_split_quiet*"), areas=("belts",)),
    TestEntry("belt_walk_handover_test", "godot_script", "belt_walk_handover_test.gd",
              args=("--", "--belt-engine=v1"), suite="godot",
              triggers=("client/scripts/world/belt_items.gd", "client/native/belt_sim/src/belt_sim_native*",
                        "client/native/belt_sim/src/belt_draw_native*", "client/tests/belt_walk_handover*"), areas=("belts",)),
    TestEntry("belt_predict_test", "godot_script", "belt_predict_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_predict.gd", "client/scripts/world/belt_sched.gd",
                        "client/scripts/world/belt_sim.gd", "client/native/belt_sim/src/belt_sim_native*",
                        "client/tests/belt_predict*"), areas=("belts",)),
    TestEntry("belt_mach_predict_test", "godot_script", "belt_mach_predict_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_predict.gd", "client/scripts/world/belt_sched.gd",
                        "client/scripts/world/belt_sim.gd", "client/native/belt_sim/src/belt_sim_native*",
                        "client/tests/belt_mach_predict*"), areas=("belts",)),
    TestEntry("belt_loader_predict_test", "godot_script", "belt_loader_predict_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_predict.gd", "client/scripts/world/belt_sched.gd",
                        "client/scripts/world/belt_sim.gd", "client/native/belt_sim/src/belt_sim_native*",
                        "client/tests/belt_loader_predict*"), areas=("belts",)),
    TestEntry("wire_decode_native_test", "godot_script", "wire_decode_native_test.gd", suite="godot",
              triggers=("client/scripts/net/wire_decode.gd", "client/scripts/net/belt_playback.gd", "client/scripts/net/machine_state.gd",
                        "client/native/belt_sim/src/wire_decode_native*",
                        "client/tests/wire_decode_native*"), areas=("protocol", "net", "perf")),
    TestEntry("lod_decode_native_test", "godot_script", "lod_decode_native_test.gd", suite="godot",
              triggers=("client/scripts/world/lod_data.gd", "client/scripts/net/message_decode.gd",
                        "client/native/belt_sim/src/wire_decode_native*", "client/tests/lod_decode_native*"), areas=("lod", "protocol", "perf")),
    TestEntry("passing_asteroids_test", "godot_script", "passing_asteroids_test.gd", suite="godot",
              triggers=("client/tests/passing_asteroids_test.gd", "client/scripts/world/passing_asteroids.gd",
                        "client/shaders/rock_depth.gdshader", "client/native/belt_sim/src/environment_native.*"),
              areas=("models", "world")),
    TestEntry("look_takeover_test", "godot_script", "look_takeover_test.gd", suite="godot",
              triggers=("client/scripts/addons/addon_shaders.gd", "client/scripts/world/looks.gd",
                        "client/tests/look_takeover*"), areas=("world", "render")),
    TestEntry("orbital_platform_test", "godot_script", "orbital_platform_test.gd", suite="godot",
              triggers=("client/tests/orbital_platform_test.gd", "client/assets/models/packs/placeholders/pack.json", "client/assets/models/packs/placeholders/tiles/space-platform*",
                        "tools/model_art/*orbital*.py", "model-packs/foundry/thruster.glb",
                        "client/scripts/world/model_library.gd", "client/scripts/world/model_lods.gd",
                        "client/shaders/thruster_plume.gdshader", "client/shaders/terrain_common.gdshaderinc"),
              areas=("models", "world")),
    TestEntry("nauvis_ground_test", "godot_script", "nauvis_ground_test.gd", suite="godot",
              triggers=("client/tests/nauvis_ground_test.gd", "client/assets/models/packs/placeholders/pack.json", "client/assets/models/packs/placeholders/tiles/*", "client/assets/models/packs/placeholders/decoratives/*", "tools/models/nature/wilds_*.py",
                        "client/scripts/world/terrain_textures.gd", "client/scripts/world/decoratives.gd",
                        "client/scripts/world/model_packs.gd"), areas=("models", "world")),
    TestEntry("planet_ground_test", "godot_script", "planet_ground_test.gd", suite="godot",
              triggers=("client/tests/planet_ground_test.gd", "client/assets/models/packs/placeholders/pack.json", "client/assets/models/packs/placeholders/tiles/*", "tools/models/nature/wilds_planets.py",
                        "client/scripts/world/terrain_textures.gd", "client/scripts/world/model_packs.gd"), areas=("models", "world")),
    TestEntry("space_geology_test", "godot_script", "space_geology_test.gd", suite="godot",
              triggers=("client/tests/space_geology_test.gd", "tools/model_art/asteroid_family.py",
                        "client/assets/models/packs/placeholders/*asteroid*.glb",
                        "client/shaders/space_sky.gdshader", "client/assets/models/packs/placeholders/items/*asteroid*.glb",
                        "client/scripts/world/collectors.gd", "client/scripts/world/rockets.gd"), areas=("models",)),
    TestEntry("nauvis_pack_test", "godot_script", "nauvis_pack_test.gd", suite="godot",
              triggers=("client/tests/nauvis_pack_test.gd", "client/assets/models/packs/placeholders/pack.json", "client/assets/models/packs/placeholders/tree-*.glb", "client/assets/models/packs/placeholders/*rock*.glb", "client/assets/models/packs/placeholders/cliff-*.glb", "client/assets/models/packs/placeholders/decoratives/*", "tools/models/nature/*nauvis*.py",
                        "tools/models/nature/surface_rocks.py", "client/scripts/world/nature_looks.gd", "client/scripts/world/cliff_wall.gd",
                        "client/scripts/world/model_lods.gd", "client/scripts/world/far_chunks.gd"), areas=("models",)),
    TestEntry("model_tones_test", "godot_script", "model_tones_test.gd", suite="godot",
              triggers=("client/tests/model_tones_test.gd", "client/scripts/world/model_tones.gd", "client/scripts/world/model_packs.gd",
                        "client/scripts/world/model_library.gd", "client/assets/models/packs/*/pack.json",
                        "client/assets/models/packs/placeholders/cliff-*-thin*.glb", "tools/model_art/nauvis_cliffs_thin.py"), areas=("models",)),
    TestEntry("nature_looks_test", "godot_script", "nature_looks_test.gd", suite="godot",
              triggers=("client/scripts/world/nature_looks.gd", "client/data/nature_looks.json",
                        "client/tests/nature_looks*", "client/shaders/factorio_material*",
                        "client/scripts/world/material_rows.gd"), areas=("world", "render", "models")),
    TestEntry("tree_state_test", "godot_script", "tree_state_test.gd", suite="godot",
              triggers=("client/tests/tree_state_test.gd", "client/scripts/world/nature_looks.gd", "client/shaders/tree_state.gdshaderinc",
                        "client/scripts/fx/tree_fire.gd", "client/scripts/world/tree_burns.gd", "client/native/belt_sim/src/tree_smoke_native.*", "client/scripts/world/chunk_disk_cache.gd",
                        "client/native/belt_sim/src/world_store_native.*",
                        "client/native/belt_sim/src/lod_mesher_native.*"), areas=("world", "render")),
    TestEntry("long_lists_test", "godot_script", "long_lists_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/list_join.gd", "client/tests/long_lists_test.gd",
                        "client/scripts/ui/factorio/ui_model.gd", "client/scripts/ui/factorio/machine_screen.gd",
                        "client/scripts/ui/factorio/planner_model.gd",
                        "client/tests/data/long_lists.json"), areas=("ui",)),
    TestEntry("factorio_keys_test", "godot_script", "factorio_keys_test.gd", suite="godot",
              triggers=("client/scripts/player/factorio_keys.gd", "client/scripts/menu/settings.gd",
                        "client/tests/factorio_keys*", "client/scripts/player/controls.gd",
                        "client/scripts/player/player_input.gd", "client/scripts/menu/settings_window.gd",
                        "client/scripts/menu/paths.gd", "client/scripts/main.gd"), areas=("ui", "menu")),
    TestEntry("factorio_keys_test --keys-defaults=old", "godot_script", "factorio_keys_test.gd",
              args=("--", "--keys-defaults=old"), suite="godot",
              triggers=("client/scripts/player/factorio_keys.gd", "client/scripts/menu/settings.gd",
                        "client/tests/factorio_keys*", "client/scripts/player/controls.gd",
                        "client/scripts/player/player_input.gd", "client/scripts/menu/settings_window.gd",
                        "client/scripts/menu/paths.gd", "client/scripts/main.gd"), areas=("ui", "menu")),
    TestEntry("icons_later_test", "godot_script", "icons_later_test.gd", suite="godot",
              triggers=("client/scripts/world/item_icons.gd", "client/scripts/ui/factorio/kit.gd",
                        "client/scripts/ui/factorio/entity_info.gd", "client/tests/icons_later*"), areas=("ui", "perf")),
    TestEntry("icons_ahead_test", "godot_script", "icons_ahead_test.gd", suite="godot",
              triggers=("client/scripts/world/item_icons.gd", "client/scripts/ui/factorio/kit.gd",
                        "client/scripts/ui/factorio/gui_assets.gd", "client/scripts/ui/factorio/icons_ahead.gd",
                        "client/scripts/ui/factorio/factorio_ui.gd", "client/tests/icons_ahead*"), areas=("ui", "perf")),
    TestEntry("settings_shared_test", "godot_script", "settings_shared_test.gd", suite="godot",
              triggers=("client/scripts/menu/settings.gd", "client/scripts/util/safe_file.gd", "client/tests/settings_shared*"),
              areas=("menu",)),
    TestEntry("settings_types_test", "godot_script", "settings_types_test.gd", suite="godot",
              triggers=("client/scripts/menu/settings.gd", "client/scripts/menu/setting_types.gd", "client/scripts/ui/ui_settings.gd",
                        "client/tests/settings_types*"), areas=("menu",)),
    TestEntry("settings_wind_test", "godot_script", "settings_wind_test.gd", suite="godot",
              triggers=("client/scripts/menu/settings.gd", "client/tests/settings_wind*"), areas=("menu", "audio")),
    # Its other files (camera_rig.gd, crafting_panel.gd, map_view.gd, chat_window.gd...) keep their ui_test areas: a
    # dedicated test's trigger takes a file out of them. `--all godot` runs it whatever changed.
    TestEntry("map_territory_test", "godot_scene", "map_territory_test.tscn", suite="godot",
              triggers=("client/scripts/ui/factorio/map_layers.gd", "client/shaders/map_territory*",
                        "client/tests/map_territory*"), areas=("ui", "render")),
    TestEntry("music_return_test", "godot_script", "music_return_test.gd", suite="godot",
              triggers=("client/scripts/fx/ambience.gd", "client/tests/music_return_test*"), areas=("audio",)),
    TestEntry("avatar_death_vehicle_test", "godot_script", "avatar_death_vehicle_test.gd", suite="godot",
              triggers=("client/scripts/player/avatar.gd", "client/tests/avatar_death_vehicle_test*"),
              areas=("movers", "ui")),
    TestEntry("belt_ask_lookups_test", "godot_script", "belt_ask_lookups_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_v2_adapter.gd", "client/native/belt_sim/src/belt_asks_native*",
                        "client/tests/belt_ask_lookups_test*"),
              areas=("belts",)),
    TestEntry("chunk_listing_test", "godot_scene", "chunk_listing_test.tscn", suite="godot",
              triggers=("client/scripts/world/chunk_view.gd", "client/scripts/world/record_scan.gd", "client/scripts/world/signal_lights.gd", "client/scripts/world/display_panels.gd", "client/scripts/world/mine_arming.gd", "client/scripts/world/combinator_displays.gd", "client/scripts/world/beacon_lights.gd", "client/scripts/world/wires.gd", "client/scripts/fx/event_sounds.gd", "client/tests/chunk_listing_test*"),
              areas=("world", "perf")),
    TestEntry("cost_034_test", "godot_script", "cost_034_test.gd", suite="godot",
              triggers=("client/scripts/world/space_sky.gd", "client/scripts/world/looks.gd", "client/scripts/world/sky.gd", "client/scripts/fx/scene_light.gd", "client/scripts/fx/machine_plumes.gd", "client/scripts/ui/damage_overlay.gd", "client/scripts/ui/night_vision_overlay.gd", "client/tests/cost_034_test*"),
              areas=("render", "perf")),
    TestEntry("door_memory_test", "godot_scene", "door_memory_test.tscn", suite="godot",
              triggers=("client/scripts/fx/event_sounds.gd", "client/tests/door_memory_test*"),
              areas=("audio",)),
    TestEntry("disco_storm_test", "godot_scene", "disco_storm_test.tscn", suite="godot",
              triggers=("client/scripts/world/disco_storm.gd", "client/shaders/disco_storm.gdshader",
                        "client/scripts/world/working_glow.gd", "client/tests/disco_storm_test*"), areas=("render", "world")),
    TestEntry("glow_listing_test", "godot_scene", "glow_listing_test.tscn", suite="godot",
              triggers=("client/scripts/world/working_glow.gd", "client/scripts/world/chunk_view.gd", "client/tests/glow_listing_test*"),
              areas=("world", "perf")),
    TestEntry("looks_globals_test", "godot_script", "looks_globals_test.gd", suite="godot",
              triggers=("client/scripts/world/looks.gd", "client/tests/looks_globals_test*"),
              areas=("render",)),
    TestEntry("status_pass_test", "godot_scene", "status_pass_test.tscn", suite="godot",
              triggers=("client/scripts/ui/factorio/alert_icons.gd", "client/tests/status_pass_test*"),
              areas=("ui",)),
    TestEntry("unhidden_label_test", "godot_scene", "unhidden_label_test.tscn", suite="godot",
              triggers=("client/scripts/world/display_panels.gd", "client/scripts/world/chunk_view.gd", "client/tests/unhidden_label_test*"),
              areas=("world", "ui")),
    TestEntry("map_world_test", "godot_scene", "map_world_test.tscn", suite="godot",
              triggers=("client/tests/map_world*",), areas=("ui",)),
    # (the client says when the bridge mod is older or newer than it)
    TestEntry("bridge_version_test", "godot_scene", "bridge_version_test.tscn", suite="godot",
              triggers=("client/scripts/main.gd", "client/scripts/net/bridge.gd", "client/tests/bridge_version*"), areas=("ui",)),
    TestEntry("hud_layout_test", "godot_scene", "hud_layout_test.tscn", suite="godot",
              triggers=("client/scripts/ui/factorio/factorio_ui.gd", "client/tests/hud_layout*"), areas=("ui",)),
    TestEntry("sfx_native_test", "godot_script", "sfx_native_test.gd", suite="godot",
              triggers=("client/scripts/fx/sfx.gd", "client/native/belt_sim/src/sfx_native*",
                        "client/tests/sfx_native*"), areas=("audio", "perf")),
    TestEntry("hud_qol_test", "godot_scene", "hud_qol_test.tscn", suite="godot",
              triggers=("client/scripts/fx/ambience.gd", "client/scripts/ui/factorio/console_commands.gd",
                        "client/tests/hud_qol*"), areas=("ui", "audio")),
    TestEntry("s6b_workers_test", "godot_script", "s6b_workers_test.gd", suite="godot",
              triggers=("client/scripts/world/item_models.gd", "client/scripts/fx/sound_bank.gd", "client/scripts/fx/sfx.gd",
                        "client/scripts/fx/fx.gd", "client/tests/s6b_workers*"), areas=("audio", "world")),
    TestEntry("sound_decode_test", "godot_script", "sound_decode_test.gd", suite="godot",
              triggers=("client/scripts/fx/sound_bank.gd", "client/tests/sound_decode*"), areas=("audio",)),
    TestEntry("sound_cache_test", "godot_script", "sound_cache_test.gd", suite="godot",
              triggers=("client/scripts/fx/sound_bank.gd", "client/tests/sound_cache*"), areas=("audio",)),
    TestEntry("sound_pool_test", "godot_script", "sound_pool_test.gd", suite="godot",
              triggers=("client/scripts/fx/sfx.gd", "client/scripts/fx/sound_bank.gd", "client/tests/sound_pool*"), areas=("audio",)),
    TestEntry("spatial_audio_test", "godot_script", "spatial_audio_test.gd", suite="godot",
              triggers=("client/scripts/fx/sfx.gd", "client/scripts/fx/fx_settings.gd", "client/tests/spatial_audio*"), areas=("audio",)),
    TestEntry("combat_sound_test", "godot_script", "combat_sound_test.gd", suite="godot",
              triggers=("client/scripts/fx/sfx.gd", "client/scripts/fx/sound_bank.gd", "client/tests/combat_sound*"), areas=("audio",)),
    TestEntry("combat_shadows_test", "godot_script", "combat_shadows_test.gd", suite="godot",
              triggers=("client/scripts/fx/combat_lights.gd", "client/scripts/fx/weapon_fx.gd",
                        "client/scripts/world/turrets.gd", "client/tests/combat_shadows*"), areas=("render", "movers")),
    TestEntry("safe_delete_test", "godot_script", "safe_delete_test.gd", suite="godot",
              triggers=("client/scripts/safe_delete.gd", "client/scripts/addons/addon_loader.gd",
                        "client/scripts/world/model_packs.gd", "client/tests/safe_delete*"), areas=("tools", "addons", "models")),
    TestEntry("shader_refresh_test", "godot_script", "shader_refresh_test.gd", suite="godot",
              triggers=("client/scripts/menu/shader_refresh.gd", "client/scripts/safe_delete.gd",
                        "client/addons/zenith_export/shader_hash_export.gd", "client/tests/shader_refresh*"), areas=("menu", "render")),
    TestEntry("render_warm_match_test", "godot_script", "render_warm_match_test.gd", suite="godot",
              triggers=("client/scripts/world/render_warm.gd", "client/scripts/switches.gd",
                        "client/tests/render_warm_match*"), areas=("render", "menu")),
    TestEntry("shader_warmup_staged_test", "godot_script", "shader_warmup_staged_test.gd", suite="godot",
              triggers=("client/scripts/world/shader_warmup.gd", "client/scripts/world/render_warm.gd",
                        "client/tests/shader_warmup_staged*"), areas=("menu", "render")),
    TestEntry("boot_close_test", "godot_script", "boot_close_test.gd", suite="godot",
              triggers=("client/scripts/menu/boot.gd", "client/scripts/menu/exit_guard.gd", "client/scripts/world/workers.gd",
                        "client/tests/boot_close_test.gd"), with_area=True, areas=("menu",)),
    TestEntry("boot_screen_test", "godot_script", "boot_screen_test.gd", suite="godot",
              triggers=("client/scenes/boot.tscn", "client/scripts/menu/boot.gd",
                        "client/scripts/main.gd", "client/tests/boot_screen*"), areas=("menu",)),
    TestEntry("boot_skip_real_test", "godot_script", "boot_skip_real_test.gd", suite="godot",
              triggers=("client/scenes/boot.tscn", "client/scripts/menu/boot.gd",
                        "client/scripts/world/shader_warmup.gd", "client/tests/boot_skip_real*"), areas=("menu",)),
    TestEntry("join_settle_test", "godot_script", "join_settle_test.gd", suite="godot",
              triggers=("client/scripts/menu/front_end.gd", "client/scripts/menu/boot.gd", "client/tests/join_settle_test.gd"),
              with_area=True, areas=("menu", "render")),
    TestEntry("menu_warmup_test", "godot_scene", "menu_warmup_test.tscn", suite="godot",
              triggers=("client/scripts/menu/menu_warmup.gd", "client/scripts/menu/boot.gd", "client/scripts/world/shader_warmup.gd",
                        "client/scripts/world/render_warm.gd", "client/tests/menu_warmup*"), areas=("menu", "render")),
    TestEntry("menu_warmup_edge_test", "godot_scene", "menu_warmup_edge_test.tscn", suite="godot",
              triggers=("client/scripts/menu/menu_warmup.gd", "client/scripts/world/shader_warmup.gd",
                        "client/scripts/world/render_warm.gd", "client/tests/menu_warmup_edge*"), areas=("menu", "render")),
    TestEntry("test_quit_trace", "py", "tools/test_quit_trace.py", suite="godot",
              triggers=("client/scripts/menu/quit_trace.gd", "client/scripts/menu/front_end.gd", "client/scripts/menu/boot.gd",
                        "client/scripts/menu/shader_refresh.gd", "client/scripts/net/bridge.gd", "client/tests/quit_trace*",
                        "tools/test_quit_trace.py"), with_area=True, areas=("menu", "net")),
    TestEntry("test_quit_waiting", "py", "tools/test_quit_waiting.py", suite="godot",
              triggers=("client/scripts/world/workers.gd", "client/scripts/menu/exit_guard.gd", "client/scripts/net/bridge.gd",
                        "client/scripts/world/job_pool.gd", "client/scripts/world/model_textures.gd", "client/tests/quit_waiting*", "tools/test_quit_waiting.py"),
              with_area=True, areas=("menu", "perf")),
    TestEntry("boot_skip_menu_e2e_test", "godot_scene", "boot_skip_menu_e2e_test.tscn", suite="godot",
              triggers=("client/scripts/menu/menu_warmup.gd", "client/scripts/menu/boot.gd", "client/scripts/world/shader_warmup.gd",
                        "client/tests/boot_skip_menu_e2e*"), areas=("menu",)),
    TestEntry("item_materials_test", "godot_script", "item_materials_test.gd", suite="godot",
              triggers=("client/scripts/world/item_models.gd", "client/scripts/world/model_textures.gd",
                        "client/scripts/world/model_file.gd",
                        "client/shaders/item*", "client/tests/item_materials*"), areas=("render", "models")),
    TestEntry("item_3d_perf_test", "godot_scene", "item_3d_perf_test.tscn",
              args=("--", "--belt-engine=v1"), suite="godot",
              triggers=("client/scripts/world/item_models.gd", "client/scripts/world/item_cards.gd",
                        "client/scripts/world/belt_lanes.gd", "client/scripts/world/belt_items.gd",
                        "client/shaders/item*", "client/shaders/belt_lane_model*", "client/tests/item_3d_perf*"), areas=("belts", "perf", "render")),
    TestEntry("research_list_test", "godot_scene", "research_list_test.tscn", suite="godot",
              triggers=("client/scripts/ui/factorio/research_window.gd", "client/scripts/ui/factorio/tech_slot.gd",
                        "client/scripts/ui/factorio/ui_model.gd", "client/tests/research_list*"), areas=("ui",)),
    TestEntry("debug_menu_tools_test", "godot_scene", "debug_menu_tools_test.tscn", suite="godot",
              triggers=("client/scripts/ui/factorio/debug_menu.gd", "client/scripts/debug/debug_overlay.gd",
                        "client/scripts/world/belt_items.gd", "client/scripts/world/belt_lanes.gd",
                        "client/scripts/world/item_cards.gd", "client/tests/debug_menu_tools*"), areas=("ui", "perf")),
    TestEntry("mod_shortcuts_test", "godot_scene", "mod_shortcuts_test.tscn", suite="godot",
              triggers=("client/scripts/ui/factorio/mod_shortcuts.gd", "client/scripts/ui/factorio/mod_view.gd",
                        "client/tests/mod_shortcuts*"), areas=("ui",)),
    # QOL E2 (toggle entity) and E5 (mod owners in tooltips, Factoriopedia's "Show unresearched").
    TestEntry("qol_entity_e_test", "godot_scene", "qol_entity_e_test.tscn", suite="godot",
              # Only its own files: the windows it also touches keep their UI test areas (a file a test's
              # triggers match isn't given to the areas).
              triggers=("client/scripts/ui/factorio/mod_owners.gd", "client/tests/qol_entity_e*"), areas=("ui",)),
    TestEntry("item_contact_test", "godot_script", "item_contact_test.gd", suite="godot",
              triggers=("client/scripts/world/item_cards.gd", "client/shaders/item_contact*", "client/tests/item_contact*"), areas=("render", "belts")),
    TestEntry("temporal_mv_test", "godot_script", "temporal_mv_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_mv.gd", "client/scripts/world/belt_items.gd",
                        "client/scripts/world/item_cards.gd", "client/scripts/world/mover_records.gd",
                        "client/scripts/world/robot_swarm.gd", "client/scripts/world/creatures.gd",
                        "client/scripts/world/belt_blur.gd", "client/scripts/menu/settings.gd",
                        "client/scripts/world/model_library.gd", "client/scripts/world/model_lods.gd",
                        "client/shaders/belt_reactive*", "client/shaders/robot_shadow*",
                        "client/shaders/machine_reactive*", "client/scripts/world/machine_reactive.gd",
                        "client/shaders/item*", "client/shaders/factorio_material*",
                        "client/tests/temporal_mv*"), areas=("render", "belts", "movers")),
    TestEntry("alt_perf_test", "godot_scene", "alt_perf_test.tscn", suite="godot",
              triggers=("client/scripts/ui/factorio/alt_overlay.gd", "client/scripts/world/alt_arrows.gd",
                        "client/scripts/world/quality_marks.gd", "client/tests/alt_perf*"), areas=("ui", "perf")),
    TestEntry("display_panels_test", "godot_scene", "display_panels_test.tscn", suite="godot",
              triggers=("client/scripts/world/display_panels.gd", "client/tests/display_panels*"), areas=("ui",)),
    TestEntry("mod_drawings_test", "godot_script", "mod_drawings_test.gd", suite="godot",
              triggers=("client/scripts/world/mod_drawings.gd", "client/native/belt_sim/src/script_draw_native*", "client/tests/mod_drawings*"),
              areas=("ui",)),
    TestEntry("world_reset_test", "godot_scene", "world_reset_test.tscn", suite="godot",
              triggers=("client/scripts/world/world.gd", "client/scripts/world/display_panels.gd",
                        "client/scripts/world/stop_labels.gd", "client/scripts/world/roboport_links.gd",
                        "client/scripts/world/alt_arrows.gd", "client/scripts/world/lamp_lights.gd",
                        "client/scripts/addons/addon_terrain.gd", "client/scripts/player/blueprint_preview.gd",
                        "client/tests/world_reset*"), areas=("ui", "world")),
    TestEntry("combinators_mines_test", "godot_scene", "combinators_mines_test.tscn", suite="godot",
              triggers=("client/scripts/world/combinator_displays.gd", "client/scripts/world/mine_arming.gd",
                        "client/scripts/world/record_scan.gd", "client/scripts/world/anim.gd",
                        "client/native/belt_sim/src/chunk_build_native*", "client/native/belt_sim/src/anim_native*",
                        "client/tests/combinators_mines*"), areas=("world", "render")),
    TestEntry("ghost_coexist_test", "godot_scene", "ghost_coexist_test.tscn", suite="godot",
              triggers=("client/scripts/world/world.gd", "client/tests/ghost_coexist*"), areas=("world",)),
    TestEntry("avatar_restart_clock_test", "godot_script", "avatar_restart_clock_test.gd", suite="godot",
              triggers=("client/scripts/player/avatar.gd", "client/tests/avatar_restart_clock*"), areas=("movers",)),
    TestEntry("inserter_rotate_test", "godot_script", "inserter_rotate_test.gd", suite="godot",
              triggers=("client/scripts/world/inserter_arms.gd", "client/tests/inserter_rotate*"), areas=("inserters",)),
    TestEntry("ground_job_stale_test", "godot_scene", "ground_job_stale_test.tscn", suite="godot",
              triggers=("client/scripts/world/world.gd", "client/scripts/world/chunk_view.gd", "client/tests/ground_job_stale*"), areas=("world",)),
    TestEntry("filter_quality_test", "godot_scene", "filter_quality_test.tscn", suite="godot",
              triggers=("client/scripts/ui/factorio/logic_windows.gd", "client/scripts/ui/factorio/entity_panels.gd", "client/scripts/ui/factorio/item_picker.gd", "client/tests/filter_quality*"), areas=("ui",)),
    TestEntry("beacon_lights_test", "godot_scene", "beacon_lights_test.tscn", suite="godot",
              triggers=("client/scripts/world/beacon_lights.gd", "client/scripts/world/record_scan.gd", "client/shaders/beacon_light.gdshader", "client/shaders/beacon_glow.gdshader", "client/shaders/beacon_pulse.gdshaderinc",
                        "client/native/belt_sim/src/chunk_build_native*", "client/tests/beacon_lights*"), areas=("world", "render")),
    TestEntry("platform_edge_test", "godot_scene", "platform_edge_test.tscn", suite="godot",
              triggers=("client/scripts/world/platform_edge.gd", "client/shaders/platform_cracks*",
                        "client/native/belt_sim/src/overboard_native*", "client/scripts/ui/factorio/platform_*",
                        "client/scripts/ui/factorio/space_panels.gd", "client/scripts/ui/factorio/map_view.gd",
                        "client/tests/platform_edge*"), with_area=True, areas=("world", "ui")),
    TestEntry("alt_toggle_leak_test", "godot_scene", "alt_toggle_leak_test.tscn", suite="godot",
              triggers=("client/scripts/main.gd", "client/scripts/menu/settings.gd",
                        "client/scripts/world/sun_shadows.gd", "client/scripts/ui/factorio/alt_overlay.gd",
                        "client/scripts/net/bridge.gd", "client/scripts/ui/factorio/ui_model.gd",
                        "client/tests/alt_toggle_leak*"), areas=("ui", "render")),
    TestEntry("ui_leak_test", "godot_scene", "ui_leak_test.tscn", suite="godot",
              triggers=("client/scripts/ui/hud.gd", "client/scripts/ui/factorio/factorio_ui.gd",
                        "client/scripts/ui/factorio/character_window.gd", "client/scripts/ui/factorio/global_window.gd",
                        "client/scripts/ui/factorio/map_view.gd", "client/scripts/ui/factorio/map_layers.gd",
                        "client/scripts/ui/factorio/map_tag_dialog.gd", "client/scripts/ui/factorio/alerts.gd",
                        "client/scripts/ui/factorio/alt_overlay.gd", "client/tests/ui_leak*"), with_area=True, areas=("ui",)),
    TestEntry("addon_test", "godot_scene", "addon_test.tscn", suite="godot",
              triggers=("client/scripts/addons/*", "client/tests/addon*", "addons-src/*",
                        "client/scripts/world/looks.gd"), areas=("addons",)),
    TestEntry("addon_settings_file_test", "godot_scene", "addon_settings_file_test.tscn", suite="godot",
              triggers=("client/scripts/addons/addon_settings*", "client/scripts/addons/addon_host.gd",
                        "client/tests/addon_settings_file*"), areas=("addons",)),
    TestEntry("addon_model_pack_test", "godot_scene", "addon_model_pack_test.tscn", suite="godot",
              triggers=("client/scripts/addons/*", "client/scripts/world/model_packs.gd",
                        "client/scripts/world/model_library.gd", "client/data/mod_placeholder_packs.json",
                        "client/tests/addon_model_pack_test*"), areas=("addons", "models")),
    TestEntry("megabase_addons_test", "godot_scene", "megabase_addons_test.tscn", suite="godot",
              triggers=("client/scripts/addons/*", "client/shaders/look_pass.gdshaderinc",
                        "client/scripts/world/looks.gd", "client/tests/megabase_addons_test*"), areas=("addons", "render", "perf")),
    TestEntry("machine_plumes_test", "godot_script", "machine_plumes_test.gd", suite="godot",
              triggers=("client/scripts/fx/machine_plumes.gd", "client/scripts/fx/plume_style.gd",
                        "client/shaders/machine_plumes.gdshader", "client/tests/machine_plumes*",
                        "client/scripts/fx/fx.gd", "client/scripts/menu/settings.gd"), areas=("render", "world")),
    TestEntry("plume_sort_test", "godot_script", "plume_sort_test.gd", suite="godot",
              triggers=("client/scripts/fx/machine_plumes.gd", "client/native/belt_sim/src/plume_sort_native.*",
                        "client/tests/plume_sort*"), areas=("render", "world")),
    TestEntry("smoke_source_test", "godot_script", "smoke_source_test.gd", suite="godot",
              triggers=("client/scripts/fx/machine_plumes.gd", "client/scripts/fx/standing_fx.gd", "client/scripts/fx/scene_light.gd",
                        "client/scripts/fx/fx_pictures.gd", "client/scripts/fx/weapon_fx.gd",
                        "client/scripts/world/smoke_store.gd", "client/native/belt_sim/src/plume_sort_native.*",
                        "client/native/belt_sim/src/standing_fx_native.*", "client/shaders/machine_plumes.gdshader",
                        "client/shaders/standing_fx.gdshader", "client/tests/smoke_source*"), areas=("render", "world")),
    TestEntry("sprite_fx_native_test", "godot_script", "sprite_fx_native_test.gd", suite="godot",
              triggers=("client/scripts/fx/sprite_fx.gd", "client/native/belt_sim/src/sprite_fx_native*",
                        "client/tests/sprite_fx_native*"), areas=("render", "world", "perf")),
    TestEntry("pollution_native_test", "godot_script", "pollution_native_test.gd", suite="godot",
              triggers=("client/scripts/world/pollution.gd", "client/native/belt_sim/src/pollution_native.*",
                        "client/tests/pollution_native*"), areas=("world", "render", "perf")),
    TestEntry("robot_cargo_native_test", "godot_script", "robot_cargo_native_test.gd", suite="godot",
              triggers=("client/scripts/world/robot_items.gd", "client/native/belt_sim/src/movers_native.*",
                        "client/tests/robot_cargo_native*"), areas=("movers", "perf")),
    TestEntry("plumes_scan_test", "godot_script", "plumes_scan_test.gd", suite="godot",
              triggers=("client/scripts/fx/machine_plumes.gd", "client/tests/plumes_scan*",
                        "client/scripts/switches.gd"), areas=("render", "world", "perf")),
    TestEntry("character_gltf_test", "godot_script", "character_gltf_test.gd", suite="godot",
              triggers=("client/scripts/player/character_gltf.gd", "client/scripts/player/avatar.gd",
                        "client/scripts/world/model_file.gd",
                        "client/shaders/character_rig.gdshader", "client/tests/character_gltf*",
                        "client/scripts/world/model_packs.gd", "client/scripts/menu/settings.gd"), areas=("models", "render")),
    TestEntry("char_model_async_test", "godot_script", "char_model_async_test.gd", suite="godot",
              triggers=("client/scripts/player/avatar.gd", "client/scripts/player/character_gltf.gd",
                        "client/scripts/world/world.gd", "client/scripts/world/pipeline_warm.gd",
                        "client/scripts/main.gd", "client/tests/char_model_async*"), areas=("models", "world", "perf")),
    TestEntry("vr_test", "godot_scene", "vr_test.tscn", suite="godot",
              triggers=("client/scripts/vr/*", "client/tests/vr*"), areas=("render", "ui")),
    TestEntry("lod_data_test", "godot_script", "lod_data_test.gd", suite="godot",
              triggers=("client/scripts/world/lod_*.gd", "client/scripts/world/distant_horizon.gd",
                        "client/shaders/lod_*", "client/tests/lod_*"), areas=("lod",)),
    TestEntry("lod_mesher_test", "godot_script", "lod_mesher_test.gd", suite="godot",
              triggers=("client/scripts/world/lod_*.gd", "client/scripts/world/distant_horizon.gd",
                        "client/shaders/lod_*", "client/tests/lod_*"), areas=("lod", "render")),
    TestEntry("dh_sample_worker_test", "godot_script", "dh_sample_worker_test.gd", suite="godot",
              triggers=("client/scripts/world/lod_mesher.gd", "client/scripts/world/distant_horizon.gd",
                        "client/tests/dh_sample_worker_test.gd"), areas=("lod", "perf")),
    TestEntry("dh_join_frame_test", "godot_script", "dh_join_frame_test.gd", suite="godot",
              triggers=("client/scripts/world/lod_cache.gd", "client/scripts/world/distant_horizon.gd",
                        "client/tests/dh_join_frame_test.gd"), areas=("lod", "perf")),
    TestEntry("dh_sections_test", "godot_script", "dh_sections_test.gd", suite="godot",
              triggers=("client/scripts/world/distant_horizon.gd", "client/tests/dh_sections_test.gd"), areas=("lod",)),
    TestEntry("distant_horizon_native_test", "godot_script", "distant_horizon_native_test.gd", suite="godot",
              triggers=("client/scripts/world/distant_horizon.gd", "client/scripts/world/lod_data.gd",
                        "client/scripts/world/behind_cull.gd", "client/scripts/world/view_priority.gd",
                        "client/native/belt_sim/src/distant_horizon_native*",
                        "client/tests/distant_horizon_native*"), with_area=True, areas=("lod", "perf")),
    TestEntry("weapon_sfx_native_test", "godot_script", "weapon_sfx_native_test.gd", suite="godot",
              triggers=("client/scripts/fx/weapon_fx.gd", "client/scripts/fx/vehicle_tracks.gd",
                        "client/scripts/fx/machine_plumes.gd", "client/scripts/fx/sfx.gd",
                        "client/scripts/fx/fx.gd", "client/native/belt_sim/src/weapon_fx_native*",
                        "client/native/belt_sim/src/plume_sort_native*",
                        "client/native/belt_sim/src/sfx_native*",
                        "client/tests/weapon_sfx_native*"), with_area=True, areas=("audio", "movers", "perf")),
    TestEntry("map_uimodel_native_test", "godot_script", "map_uimodel_native_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/alt_overlay.gd", "client/scripts/world/alt_arrows.gd",
                        "client/scripts/world/quality_marks.gd", "client/scripts/ui/factorio/map_layers.gd",
                        "client/scripts/ui/factorio/map_cache.gd", "client/scripts/ui/factorio/ui_model.gd",
                        "client/scripts/ui/factorio/entity_info.gd",
                        "client/native/belt_sim/src/alt_icons_native*",
                        "client/native/belt_sim/src/map_layers_native*",
                        "client/tests/map_uimodel_native*"), with_area=True, areas=("ui", "perf")),
    TestEntry("chunk_replay_copies_test", "godot_script", "chunk_replay_copies_test.gd", suite="godot",
              triggers=("client/scripts/world/chunk_disk_cache.gd", "client/scripts/world/world.gd", "client/tests/chunk_replay_copies_test.gd"), areas=("belts", "tools")),
    TestEntry("farbake_diskcache_native_test", "godot_script", "farbake_diskcache_native_test.gd", suite="godot",
              triggers=("client/scripts/world/far_chunks.gd", "client/scripts/world/decoratives.gd",
                        "client/scripts/world/chunk_disk_cache.gd", "client/scripts/world/lod_cache.gd",
                        "client/native/belt_sim/src/far_bake_native*",
                        "client/native/belt_sim/src/decor_native*",
                        "client/native/belt_sim/src/disk_cache_native*",
                        "client/tests/farbake_diskcache_native*"), with_area=True, areas=("lod", "perf")),
    TestEntry("contact_cliff_wires_native_test", "godot_script", "contact_cliff_wires_native_test.gd", suite="godot",
              triggers=("client/scripts/world/contact_shade.gd", "client/scripts/world/cliff_wall.gd",
                        "client/scripts/world/wires.gd", "client/scripts/world/belt_lanes.gd",
                        "client/native/belt_sim/src/contact_shade_native*",
                        "client/native/belt_sim/src/cliff_wall_native*",
                        "client/native/belt_sim/src/wires_native*",
                        "client/tests/contact_cliff_wires_native*"), with_area=True, areas=("world", "render", "perf")),
    TestEntry("bp_pipeline_native_test", "godot_script", "bp_pipeline_native_test.gd", suite="godot",
              triggers=("client/scripts/player/blueprint_preview.gd", "client/scripts/player/drag_build.gd",
                        "client/scripts/player/pipeline_marks.gd", "client/scripts/player/rail_blocks.gd",
                        "client/native/belt_sim/src/blueprint_preview_native*",
                        "client/native/belt_sim/src/highlight_native*",
                        "client/tests/bp_pipeline_native*"), with_area=True, areas=("ui", "perf")),
    TestEntry("model_tex_native_test", "godot_script", "model_tex_native_test.gd", suite="godot",
              triggers=("client/scripts/world/terrain_textures.gd", "client/scripts/world/nature_looks.gd",
                        "client/scripts/world/model_skin.gd", "client/scripts/world/model_textures.gd",
                        "client/scripts/world/belt_lods.gd", "client/scripts/world/belt_caps.gd",
                        "client/scripts/world/belt_return.gd",
                        "client/native/belt_sim/src/terrain_tex_gen_native*",
                        "client/native/belt_sim/src/model_assets_native*",
                        "client/tests/model_tex_native*"), with_area=True, areas=("models", "render", "perf")),
    TestEntry("lights_env_native_test", "godot_script", "lights_env_native_test.gd", suite="godot",
              triggers=("client/scripts/world/lamp_lights.gd", "client/scripts/world/signal_lights.gd",
                        "client/scripts/world/working_glow.gd", "client/scripts/world/sun_shadows.gd",
                        "client/scripts/world/fluids_power.gd", "client/scripts/world/pollution.gd",
                        "client/scripts/world/rockets.gd", "client/scripts/world/rocket_vfx.gd",
                        "client/scripts/world/ghosts.gd", "client/scripts/world/remote_fog.gd",
                        "client/native/belt_sim/src/light_cull_native*",
                        "client/native/belt_sim/src/environment_native*",
                        "client/tests/lights_env_native*"), with_area=True, areas=("render", "world", "perf")),
    TestEntry("test_ground_seams", "py", "tools/test_ground_seams.py", suite="fast",
              triggers=("client/shaders/terrain_common.gdshaderinc", "tools/test_ground_seams.py"),
              with_area=True, areas=("render", "world")),
    TestEntry("test_own_worlds", "py", "tools/test_own_worlds.py", suite="fast",
              triggers=("client/**/*.gd", "client/**/*.tscn", "client/native/belt_sim/src/*", "tools/test_own_worlds.py"),
              with_area=True, areas=("render", "world", "ui")),
    TestEntry("test_lamp_light", "py", "tools/test_lamp_light.py", suite="fast",
              triggers=("client/shaders/*.gdshader", "client/shaders/*.gdshaderinc", "client/scripts/**/*.gd", "tools/test_lamp_light.py"),
              with_area=True, areas=("render", "world")),
    TestEntry("planet_light_test", "godot_script", "planet_light_test.gd", suite="godot",
              triggers=("client/scripts/world/look_luts.gd", "client/scripts/world/looks.gd",
                        "client/scripts/world/sky.gd", "client/scripts/world/lamp_lights.gd",
                        "client/native/belt_sim/src/light_look_lut*",
                        "client/tests/planet_light*"), with_area=True, areas=("render", "world")),
    TestEntry("wires_box_test", "godot_script", "wires_box_test.gd", suite="godot",
              triggers=("client/scripts/world/wires.gd", "client/tests/wires_box*"), areas=("render", "world")),
    TestEntry("signal_lamp_serial_test", "godot_script", "signal_lamp_serial_test.gd", suite="godot",
              triggers=("client/scripts/world/signal_lights.gd", "client/tests/signal_lamp_serial*"), areas=("render", "world")),
    TestEntry("glow_layers_test", "godot_script", "glow_layers_test.gd", suite="godot",
              triggers=("client/scripts/world/glow_layers.gd", "client/scripts/world/working_glow.gd",
                        "client/scripts/fx/fx_pictures.gd", "client/scripts/world/frame_budget.gd",
                        "client/scripts/world/anim.gd", "client/scripts/world/fluids_power.gd",
                        "client/shaders/glow_layer.gdshader", "client/shaders/glow_ore.gdshader",
                        "client/native/belt_sim/src/anim_native*", "client/native/belt_sim/src/light_cull_native*",
                        "client/tests/glow_layers_test*"), areas=("render", "world")),
    TestEntry("player_rig_tools_native_test", "godot_script", "player_rig_tools_native_test.gd", suite="godot",
              triggers=("client/scripts/player/character_pose.gd", "client/scripts/player/character_anim.gd",
                        "client/scripts/player/avatar.gd", "client/scripts/player/camera_rig.gd",
                        "client/scripts/player/player_input.gd", "client/scripts/player/train_vis.gd",
                        "client/scripts/player/wire_tool.gd", "client/scripts/player/resource_hints.gd",
                        "client/scripts/player/spider_remote.gd", "client/scripts/player/tile_brush.gd",
                        "client/scripts/player/capsule_aim.gd", "client/scripts/player/drop_lane.gd",
                        "client/scripts/player/pole_coverage.gd", "client/scripts/player/cursor_overlay.gd",
                        "client/scripts/player/character_gltf.gd",
                        "client/native/belt_sim/src/character_rig_native*",
                        "client/native/belt_sim/src/player_tools_native*",
                        "client/tests/player_rig_tools_native*"), with_area=True, areas=("movers", "world", "perf")),
    TestEntry("area_marks_test", "godot_script", "area_marks_test.gd", suite="godot",
              triggers=("client/scripts/player/player_input.gd", "client/scripts/player/pole_coverage.gd",
                        "client/scripts/player/fluid_mix.gd", "client/scripts/player/stock_couple.gd",
                        "client/scripts/world/roboport_links.gd", "client/scripts/player/cursor_overlay.gd",
                        "client/native/belt_sim/src/player_tools_native*",
                        "client/tests/area_marks_test*"), with_area=True, areas=("world",)),
    TestEntry("ui_core_native_test", "godot_script", "ui_core_native_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/ui_model.gd", "client/scripts/ui/factorio/ui_core_native.gd",
                        "client/scripts/ui/factorio/planner_model.gd", "client/scripts/ui/factorio/pins.gd",
                        "client/scripts/ui/factorio/pins_hud.gd", "client/scripts/ui/factorio/mod_owners.gd",
                        "client/scripts/ui/factorio/smooth_bar.gd", "client/scripts/ui/factorio/pedia_cache.gd",
                        "client/scripts/ui/factorio/recipe_ahead.gd", "client/scripts/ui/factorio/rich_text.gd",
                        "client/scripts/ui/factorio/bp_string.gd", "client/scripts/ui/factorio/info_text.gd",
                        "client/scripts/ui/factorio/map_search.gd", "client/scripts/ui/factorio/ui_skins.gd",
                        "client/scripts/ui/factorio/ui_sounds.gd", "client/scripts/ui/factorio/research_window.gd",
                        "client/native/belt_sim/src/ui_core_native*",
                        "client/tests/ui_core_native*"), with_area=True, areas=("ui", "perf")),
    TestEntry("factorio_ui_native_test", "godot_script", "factorio_ui_native_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/factorio_ui.gd", "client/scripts/ui/factorio/hud.gd",
                        "client/scripts/ui/factorio/slot.gd", "client/scripts/ui/factorio/model_preview.gd",
                        "client/scripts/ui/factorio/preview_anim.gd", "client/scripts/ui/factorio/preview_turret.gd",
                        "client/scripts/ui/factorio/production_panels.gd",
                        "client/scripts/ui/factorio/stats_window.gd",
                        "client/scripts/ui/factorio/trains_window.gd", "client/scripts/ui/factorio/space_map.gd",
                        "client/native/belt_sim/src/factorio_ui_native*",
                        "client/tests/factorio_ui_native*"), with_area=True, areas=("ui", "perf")),
    TestEntry("world_assets_native_test", "godot_script", "world_assets_native_test.gd", suite="godot",
              triggers=("client/scripts/world/model_packs.gd", "client/scripts/world/item_models.gd",
                        "client/scripts/world/looks.gd", "client/scripts/world/pipe_covers.gd",
                        "client/scripts/world/pipe_insides.gd", "client/scripts/world/decor_sheet_baker.gd",
                        "client/scripts/world/ups_governor.gd", "client/scripts/world/predicted.gd",
                        "client/scripts/world/underground_pairs.gd", "client/scripts/world/visual_turns.gd",
                        "client/native/belt_sim/src/world_assets_native*",
                        "client/tests/world_assets_native*"), with_area=True, areas=("world", "models", "perf")),
    TestEntry("menu_core_native_test", "godot_script", "menu_core_native_test.gd", suite="godot",
              triggers=("client/scripts/menu/settings.gd", "client/scripts/menu/paths.gd",
                        "client/scripts/menu/saves.gd", "client/scripts/menu/map_gen.gd",
                        "client/scripts/menu/mod_choices.gd", "client/scripts/menu/factorio_settings.gd",
                        "client/scripts/menu/rcon.gd", "client/scripts/menu/core_split.gd",
                        "client/scripts/menu/front_end.gd", "client/scripts/menu/settings_window.gd",
                        "client/scripts/menu/model_packs_window.gd",
                        "client/native/belt_sim/src/menu_core_native*",
                        "client/tests/menu_core_native*"), with_area=True, areas=("menu", "perf")),
    TestEntry("world_bridge_hot_native_test", "godot_script", "world_bridge_hot_native_test.gd", suite="godot",
              triggers=("client/scripts/world/world.gd", "client/scripts/net/bridge.gd",
                        "client/scripts/main.gd", "client/native/belt_sim/src/world_bridge_hot_native*",
                        "client/tests/world_bridge_hot_native*"), with_area=True, areas=("world", "bridge", "perf")),
    TestEntry("main_trim_native_test", "godot_script", "main_trim_native_test.gd", suite="godot",
              triggers=("client/scripts/world/item_cards.gd", "client/scripts/world/inserter_arms.gd",
                        "client/scripts/world/world.gd", "client/scripts/world/chunk_view.gd",
                        "client/scripts/world/anim.gd", "client/scripts/world/turrets.gd",
                        "client/native/belt_sim/src/belt_items_native*",
                        "client/native/belt_sim/src/inserter_pose_native*",
                        "client/native/belt_sim/src/world_bridge_hot_native*",
                        "client/native/belt_sim/src/anim_native*",
                        "client/tests/main_trim_native*"), with_area=True, areas=("world", "perf", "lod")),
    TestEntry("debug_probes_native_test", "godot_script", "debug_probes_native_test.gd", suite="godot",
              triggers=("client/scripts/debug/stutter_probe.gd", "client/scripts/debug/debug_overlay.gd",
                        "client/scripts/debug/update_overlay.gd", "client/scripts/debug/lod_dump.gd",
                        "client/scripts/debug/soak_probe.gd", "client/scripts/debug/render_stats.gd",
                        "client/scripts/ui/factorio/debug_menu.gd",
                        "client/native/belt_sim/src/debug_probes_native*",
                        "client/tests/debug_probes_native*"), with_area=True, areas=("tools", "perf")),
    TestEntry("cinematic_camera_native_test", "godot_script", "cinematic_camera_native_test.gd", suite="godot",
              triggers=("client/scripts/addons/addon_api.gd",
                        "client/native/belt_sim/src/cinematic_camera_native*",
                        "client/tests/cinematic_camera_native*"), with_area=True, areas=("addons", "render")),
    TestEntry("lod_mesher_native_test", "godot_script", "lod_mesher_native_test.gd", suite="godot",
              triggers=("client/scripts/world/lod_mesher.gd", "client/scripts/world/far_chunks.gd",
                        "client/native/belt_sim/src/lod_mesher_native*", "client/tests/lod_mesher_native*"), areas=("lod", "perf")),
    TestEntry("acid_goo_native_test", "godot_script", "acid_goo_native_test.gd", suite="godot",
              triggers=("client/tests/addon_sources.gd", "client/native/belt_sim/src/acid_goo_native*",
                        "client/scripts/native_library.gd", "client/tests/acid_goo_native*"), areas=("addons", "perf")),
    TestEntry("biter_gore_native_test", "godot_script", "biter_gore_native_test.gd", suite="godot",
              triggers=("client/tests/addon_sources.gd", "client/native/belt_sim/src/biter_gore_native*",
                        "client/scripts/native_library.gd", "client/tests/biter_gore_native*"), areas=("addons", "perf")),
    TestEntry("biter_ragdoll_native_test", "godot_script", "biter_ragdoll_native_test.gd", suite="godot",
              triggers=("client/tests/addon_sources.gd", "client/native/belt_sim/src/biter_ragdoll_native*",
                        "client/scripts/native_library.gd", "client/tests/biter_ragdoll_native*"), areas=("addons", "perf")),
    TestEntry("server_first_test", "godot_script", "server_first_test.gd", suite="godot",
              triggers=("client/scripts/net/server_first.gd", "client/scripts/main.gd", "client/tests/server_first*"), areas=("menu",)),
    TestEntry("update_check_test", "godot_script", "update_check_test.gd", suite="godot",
              triggers=("client/scripts/menu/update_check.gd", "client/tests/update_check*"), areas=("menu",)),
    TestEntry("core_split_test", "godot_script", "core_split_test.gd", suite="godot",
              triggers=("client/scripts/menu/core_split.gd", "client/scripts/ui/factorio/core_split_notice.gd",
                        "client/scripts/menu/server_launcher.gd", "client/tests/core_split*"), areas=("perf", "menu")),
    TestEntry("main_cores_test", "godot_script", "main_cores_test.gd", suite="godot",
              triggers=("client/scripts/main_cores.gd", "client/native/belt_sim/src/main_cores_native.h",
                        "client/native/belt_sim/src/main_cores_native.cpp",
                        "client/native/belt_sim/src/register_types.cpp", "client/tests/main_cores*"), areas=("perf", "menu")),
    TestEntry("core_split_test off", "godot_script", "core_split_test.gd", args=("--", "--core-split=off"), suite="godot",
              triggers=("client/scripts/menu/core_split.gd", "client/tests/core_split*"), areas=("perf", "menu")),
    TestEntry("test_core_split_ps", "py", "tools/test_core_split_ps.py", suite="fast",
              triggers=("server/core_split.ps1", "server/run-server.ps1", "server/factorio-with-zenith.ps1",
                        "server/run-headless.sh", "tools/test_core_split_ps.py"), areas=("tools", "perf")),
    TestEntry("test_server_ps_encoding", "py", "tools/test_server_ps_encoding.py", suite="fast",
              triggers=("server/run-server.ps1", "server/factorio-with-zenith.ps1", "tools/test_server_ps_encoding.py"), areas=("tools", "menu")),
    TestEntry("far_gather_job_test", "godot_script", "far_gather_job_test.gd", suite="godot",
              triggers=("client/scripts/world/far_chunks.gd", "client/scripts/world/job_pool.gd",
                        "client/native/belt_sim/src/far_gather_native*", "client/tests/far_gather_job*",
                        "client/tests/fixtures/far_gather_busy*"), areas=("lod", "perf", "world")),
    TestEntry("far_merge_cache_test", "godot_script", "far_merge_cache_test.gd", suite="godot",
              triggers=("client/scripts/world/far_chunks.gd", "client/scripts/world/far_merge_cache.gd",
                        "client/scripts/world/lod_cache.gd", "client/tests/far_merge_cache*",
                        "client/tests/fixtures/far_gather_busy*"), areas=("lod", "world")),
    TestEntry("plant_growth_test", "godot_script", "plant_growth_test.gd", suite="godot",
              triggers=("client/scripts/world/planet_looks.gd", "client/scripts/world/chunk_view.gd",
                        "client/tests/plant_growth*", "client/tests/planet_looks_fixture*"), areas=("world",)),
    TestEntry("frozen_look_test", "godot_script", "frozen_look_test.gd", suite="godot",
              triggers=("client/scripts/world/planet_looks.gd", "client/scripts/world/chunk_view.gd",
                        "client/scripts/world/far_chunks.gd", "client/scripts/world/working_glow.gd",
                        "client/scripts/ui/factorio/ui_model.gd",
                        "client/tests/frozen_look*", "client/tests/planet_looks_fixture*"), areas=("world",)),
    TestEntry("frozen_cells_test", "godot_script", "frozen_cells_test.gd", suite="godot",
              triggers=("client/scripts/world/planet_looks.gd", "client/tests/frozen_cells*",
                        "client/tests/planet_looks_fixture*"), areas=("world",)),
    TestEntry("wire_counts_test", "godot_script", "wire_counts_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/belt_*", "client/native/belt_sim/src/lines_v2_wire*",
                        "client/native/belt_sim/src/wire_count.h", "client/native/bin/*",
                        "client/scripts/world/belt_groups.gd", "client/tests/wire_counts*"), areas=("belts", "protocol")),
    TestEntry("splitter_quality_book_test", "godot_script", "splitter_quality_book_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/belt_lines_native.*", "client/tests/splitter_quality_book*"),
              areas=("belts",)),
    TestEntry("heat_range_test", "godot_script", "heat_range_test.gd", suite="godot",
              triggers=("client/scripts/player/heat_range.gd", "client/tests/heat_range*"), areas=("ui",)),
    TestEntry("impostor_bake_test", "godot_script", "impostor_bake_test.gd", suite="godot",
              triggers=("client/scripts/world/tree_impostor.gd", "client/native/belt_sim/src/far_bake_native.*",
                        "client/tests/impostor_bake*"), areas=("lod", "world")),
    TestEntry("far_nature_merge_test", "godot_script", "far_nature_merge_test.gd", suite="godot",
              triggers=("client/scripts/world/far_chunks.gd", "client/shaders/far_tree_impostor.gdshader",
                        "client/tests/far_nature_merge*"), areas=("lod", "world")),
    TestEntry("model_triangles_test", "godot_script", "model_triangles_test.gd", suite="godot",
              triggers=("client/scripts/world/far_chunks.gd", "client/scripts/world/model_lods.gd",
                        "client/assets/models/packs/placeholders/*.glb", "client/tests/model_triangles*"),
              areas=("lod", "models", "perf", "world")),
    TestEntry("machine_part_levels_test", "godot_script", "machine_part_levels_test.gd", suite="godot",
              triggers=("client/scripts/world/model_lods.gd", "client/assets/models/packs/placeholders/*.glb",
                        "client/tests/machine_part_levels*"),
              areas=("lod", "models", "perf", "world")),
    TestEntry("model_lods_leave_test", "godot_scene", "model_lods_leave_test.tscn", suite="godot",
              triggers=("client/scripts/world/model_lods.gd", "client/scripts/world/world.gd",
                        "client/scripts/main.gd", "client/tests/model_lods_leave*"),
              areas=("lod", "world")),
    TestEntry("cliff_low_shadow_test", "godot_script", "cliff_low_shadow_test.gd", suite="godot",
              triggers=("client/scripts/world/model_lods.gd", "client/scripts/world/far_chunks.gd",
                        "client/shaders/shadow_stand_in*", "client/shaders/far_merged*",
                        "client/tests/cliff_low_shadow*", "client/shaders/ground_height*",
                        "client/shaders/lod_common*", "client/shaders/terrain_common*"), areas=("lod", "render", "world")),
    TestEntry("shore_corners_test", "godot_script", "shore_corners_test.gd", suite="godot",
              triggers=("client/shaders/terrain_common*", "client/shaders/terrain_shore*",
                        "client/tests/shore_corners*"), areas=("world", "render")),
    TestEntry("shore_line_test", "godot_script", "shore_line_test.gd", suite="godot",
              triggers=("client/shaders/terrain_common*", "client/shaders/terrain_shore*", "client/shaders/shore_bank*",
                        "client/native/belt_sim/src/terrain_mesher_native*",
                        "client/native/belt_sim/src/paving_border_native*", "client/native/belt_sim/src/far_shore*",
                        "client/native/belt_sim/src/distant_horizon_native*", "client/scripts/world/lod_data*",
                        "client/scripts/world/terrain_mesher*.gd", "client/tests/shore_line*"), areas=("world", "render")),
    TestEntry("far_shore_jobs_test", "godot_script", "far_shore_jobs_test.gd", suite="godot",
              triggers=("client/scripts/world/world.gd", "client/scripts/world/distant_horizon.gd",
                        "client/scripts/world/lod_data*", "client/scripts/world/terrain_mesher*.gd",
                        "client/native/belt_sim/src/terrain_mesher_native*", "client/native/belt_sim/src/far_shore*",
                        "client/tests/far_shore_jobs*"), areas=("world", "lod", "perf")),
    TestEntry("shore_bank_test", "godot_script", "shore_bank_test.gd", suite="godot",
              triggers=("client/shaders/terrain_common*", "client/shaders/terrain_shore*",
                        "client/native/belt_sim/src/terrain_mesher_native*",
                        "client/scripts/world/terrain_mesher*.gd", "client/tests/shore_bank*"), areas=("world", "render")),
    TestEntry("cliff_wall_test", "godot_script", "cliff_wall_test.gd", suite="godot",
              triggers=("client/scripts/world/cliff_wall.gd", "client/scripts/world/chunk_view.gd",
                        "client/tests/cliff_wall*"), areas=("world", "render")),
    TestEntry("inserter_arms_native_test", "godot_script", "inserter_arms_native_test.gd", suite="godot",
              triggers=("client/scripts/world/inserter_arms.gd", "client/scripts/world/model_rig.gd",
                        "client/native/belt_sim/src/inserter_arms_native*", "client/tests/inserter_arms_native*"), areas=("inserters", "perf")),
    TestEntry("mm_buffer_writes_test", "godot_script", "mm_buffer_writes_test.gd", suite="godot",
              triggers=("client/scripts/world/chunk_view.gd", "client/scripts/world/robot_swarm.gd",
                        "client/tests/mm_buffer_writes*"), areas=("render", "world", "movers")),
    TestEntry("mm_lod_buf_test", "godot_script", "mm_lod_buf_test.gd", suite="godot",
              triggers=("client/scripts/world/chunk_view.gd", "client/tests/mm_lod_buf*"), areas=("lod", "render")),
    TestEntry("inserter_buffer_test", "godot_script", "inserter_buffer_test.gd", suite="godot",
              triggers=("client/scripts/world/inserter_arms.gd", "client/scripts/world/model_library.gd",
                        "client/tests/inserter_buffer*"), areas=("inserters", "render")),
    TestEntry("inserter_rest_index_test", "godot_script", "inserter_rest_index_test.gd", suite="godot",
              triggers=("client/scripts/world/inserter_arms.gd", "client/native/belt_sim/src/inserter_arms_native*",
                        "client/tests/inserter_rest_index*"), areas=("inserters", "perf")),
    TestEntry("inserter_rest_look_test", "godot_script", "inserter_rest_look_test.gd", suite="godot",
              triggers=("client/scripts/world/inserter_arms.gd", "client/tests/inserter_rest_look*"), areas=("inserters", "render")),
    TestEntry("rest_arm_lod_test", "godot_script", "rest_arm_lod_test.gd", suite="godot",
              triggers=("client/scripts/world/inserter_arms.gd", "client/scripts/world/model_lods.gd",
                        "client/scripts/menu/settings.gd", "client/tests/rest_arm_lod*"), areas=("inserters", "models", "render")),
    TestEntry("inserter_swing_test", "godot_script", "inserter_swing_test.gd", suite="godot",
              triggers=("client/scripts/world/inserter_swing.gd", "client/tests/inserter_swing*"), areas=("inserters",)),
    TestEntry("inserter_swing_native_test", "godot_script", "inserter_swing_native_test.gd", suite="godot",
              triggers=("client/scripts/world/inserter_swing.gd", "client/native/belt_sim/src/inserter_swing*",
                        "client/tests/inserter_swing_native*"), areas=("inserters", "perf")),
    TestEntry("inserter_pose_native_test", "godot_script", "inserter_pose_native_test.gd", suite="godot",
              triggers=("client/scripts/world/inserter_arms.gd", "client/scripts/world/inserter_swing.gd",
                        "client/native/belt_sim/src/inserter_swing*", "client/native/belt_sim/src/inserter_pose*",
                        "client/tests/inserter_pose_native*"), areas=("inserters", "perf")),
    TestEntry("inserter_loop_native_test", "godot_script", "inserter_loop_native_test.gd", suite="godot",
              triggers=("client/scripts/world/inserter_arms.gd", "client/native/belt_sim/src/inserter_pose*",
                        "client/native/belt_sim/src/inserter_arms_native*", "client/tests/inserter_loop_native*"), areas=("inserters", "perf")),
    TestEntry("inserter_ingest_native_test", "godot_script", "inserter_ingest_native_test.gd", suite="godot",
              triggers=("client/scripts/world/inserter_arms.gd", "client/native/belt_sim/src/inserter_ingest*",
                        "client/native/belt_sim/src/inserter_pose*", "client/tests/inserter_ingest_native*"), areas=("inserters", "perf")),
    TestEntry("inserter_hand_stack_test", "godot_script", "inserter_hand_stack_test.gd", suite="godot",
              triggers=("client/scripts/world/inserter_arms.gd", "client/native/belt_sim/src/inserter_pose*",
                        "client/tests/inserter_hand_stack*"), areas=("inserters",)),
    TestEntry("inserter_bind_stamp_test", "godot_script", "inserter_bind_stamp_test.gd", suite="godot",
              triggers=("client/scripts/world/inserter_arms.gd", "client/scripts/world/model_library.gd",
                        "client/native/belt_sim/src/inserter_ingest*", "client/tests/inserter_bind_stamp*"), areas=("inserters", "models")),
    TestEntry("inserter_model_watch_test", "godot_script", "inserter_model_watch_test.gd", suite="godot",
              triggers=("client/scripts/world/inserter_arms.gd", "client/native/belt_sim/src/inserter_pose*",
                        "client/tests/inserter_model_watch*"), areas=("inserters", "models")),
    TestEntry("wheel_roll_test", "godot_script", "wheel_roll_test.gd", suite="godot",
              triggers=("client/scripts/world/vehicle_anim.gd", "client/scripts/world/vehicle_lights.gd",
                        "client/scripts/world/movers.gd", "client/scripts/world/turrets.gd",
                        "client/scripts/fx/fx.gd", "client/scripts/fx/weapon_fx.gd",
                        "client/scripts/ui/factorio/preview_anim.gd", "client/scripts/world/anim.gd",
                        "client/assets/models/packs/placeholders/car.glb",
                        "client/assets/models/packs/placeholders/tank.glb",
                        "client/tests/wheel_roll*", "client/tests/vehicle_anim*"), areas=("movers", "models")),
    TestEntry("mover_looks_test", "godot_script", "mover_looks_test.gd", suite="godot",
              triggers=("client/scripts/world/movers.gd", "client/scripts/world/vehicle_paint.gd",
                        "client/scripts/world/combat.gd", "client/scripts/world/stickers.gd",
                        "client/data/weapon_fx.json", "client/shaders/health_pips.gdshader",
                        "client/native/belt_sim/src/movers_native*", "client/tests/mover_looks_test*"), areas=("movers",)),
    TestEntry("train_lights_test", "godot_script", "train_lights_test.gd", suite="godot",
              triggers=("client/scripts/world/train_lights.gd", "client/scripts/world/movers.gd",
                        "client/scripts/world/signal_lights.gd", "client/shaders/signal_glow.gdshader",
                        "client/scripts/world/vehicle_lights.gd", "client/scripts/fx/weapon_fx.gd",
                        "client/native/belt_sim/src/light_cull_native*", "client/tests/train_lights_test*"), areas=("movers", "render")),
    TestEntry("wagon_doors_test", "godot_script", "wagon_doors_test.gd", suite="godot",
              triggers=("client/scripts/world/wagon_doors.gd", "client/scripts/world/movers.gd",
                        "client/assets/models/packs/placeholders/*cargo-wagon.glb",
                        "client/tests/wagon_doors*"), areas=("movers", "models")),
    TestEntry("planes_test", "godot_script", "planes_test.gd", suite="godot",
              triggers=("client/scripts/world/planes.gd", "client/scripts/world/movers.gd",
                        "client/scripts/player/avatar.gd", "client/scripts/fx/weapon_fx.gd",
                        "client/tests/planes_test*", "client/tests/fixtures/planes_flight*"), areas=("movers",)),
    TestEntry("helicopters_test", "godot_script", "helicopters_test.gd", suite="godot",
              triggers=("client/scripts/world/helicopters.gd", "client/scripts/world/movers.gd",
                        "client/scripts/player/avatar.gd", "client/tests/helicopters_test*"), areas=("movers",)),
    TestEntry("vehicle_anim_test", "godot_script", "vehicle_anim_test.gd", suite="godot",
              triggers=("client/scripts/world/vehicle_anim.gd", "client/scripts/world/vehicle_lights.gd",
                        "client/scripts/world/movers.gd", "client/scripts/world/turrets.gd",
                        "client/scripts/fx/fx.gd", "client/scripts/fx/weapon_fx.gd",
                        "client/scripts/ui/factorio/preview_anim.gd", "client/scripts/world/anim.gd",
                        "client/assets/models/packs/placeholders/car.glb",
                        "client/assets/models/packs/placeholders/tank.glb",
                        "client/tests/wheel_roll*", "client/tests/vehicle_anim*"), areas=("movers", "models")),
    TestEntry("step_marks_test", "godot_script", "step_marks_test.gd", suite="godot",
              triggers=("client/scripts/fx/step_marks.gd", "client/scripts/fx/fx.gd",
                        "client/scripts/player/avatar.gd", "client/scripts/world/weather_state.gd",
                        "client/shaders/step_*", "client/tests/step_marks*"), areas=("movers", "render")),
    TestEntry("vehicle_sound_test", "godot_script", "vehicle_sound_test.gd", suite="godot",
              triggers=("client/scripts/fx/vehicle_sounds.gd", "client/scripts/fx/sound_bank.gd",
                        "client/scripts/fx/sfx.gd", "client/scripts/fx/fx.gd", "client/tests/vehicle_sound*"), areas=("audio", "movers")),
    TestEntry("vehicle_brake_hold_test", "godot_script", "vehicle_brake_hold_test.gd", suite="godot",
              triggers=("client/scripts/player/player_input.gd", "client/scripts/menu/settings.gd",
                        "client/tests/vehicle_brake_hold*"), areas=("movers", "ui")),
    TestEntry("train_pip_test", "godot_scene", "train_pip_test.tscn", suite="godot",
              triggers=("client/scripts/ui/factorio/train_camera.gd", "client/scripts/ui/factorio/entity_panels.gd",
                        "client/scripts/ui/factorio/machine_screen.gd", "client/tests/train_pip_test*"), areas=("movers", "ui")),
    TestEntry("train_remote_heading_test", "godot_scene", "train_remote_heading_test.tscn", suite="godot",
              triggers=("client/scripts/player/player_input.gd", "client/scripts/menu/settings.gd",
                        "client/scripts/menu/factorio_settings.gd", "client/scripts/menu/settings_window.gd",
                        "client/scripts/ui/factorio/train_window.gd", "client/scripts/ui/factorio/factorio_ui.gd",
                        "client/tests/train_remote_heading_test*"), areas=("movers", "ui")),
    TestEntry("render_safe_leftovers_test", "godot_script", "render_safe_leftovers_test.gd", suite="godot",
              triggers=("client/scripts/world/job_pool.gd", "client/scripts/world/terrain_textures.gd",
                        "client/scripts/fx/sound_bank.gd", "client/scripts/world/chunk_disk_cache.gd",
                        "client/scripts/world/lod_cache.gd", "client/scripts/addons/addon_creatures.gd",
                        "client/tests/render_safe_leftovers_test*"), areas=("render", "perf")),
    TestEntry("job_pool_test", "godot_script", "job_pool_test.gd", suite="godot",
              triggers=("client/scripts/world/job_pool.gd", "client/native/belt_sim/src/job_pool_native*",
                        "client/tests/job_pool_test*"), areas=("perf", "world")),
    TestEntry("model_make_steps_test", "godot_script", "model_make_steps_test.gd", suite="godot",
              triggers=("client/scripts/world/model_library.gd", "client/scripts/world/job_pool.gd",
                        "client/native/belt_sim/src/job_pool_native*", "client/tests/model_make_steps*"), areas=("models", "perf")),
    TestEntry("pa_s2_test", "godot_script", "pa_s2_test.gd", suite="godot",
              triggers=("client/scripts/world/model_library.gd", "client/scripts/world/model_packs.gd",
                        "client/scripts/world/model_lods.gd", "client/scripts/world/job_pool.gd", "client/tests/pa_s2*"), areas=("models", "lod")),
    TestEntry("far_cache_free_test", "godot_script", "far_cache_free_test.gd", suite="godot",
              triggers=("client/scripts/world/far_chunks.gd", "client/scripts/world/far_merge_cache.gd",
                        "client/scripts/world/ground_height.gd", "client/tests/far_cache_free*"), areas=("lod", "world")),
    TestEntry("spikes_b_test", "godot_script", "spikes_b_test.gd", suite="godot",
              triggers=("client/scripts/world/frame_budget.gd", "client/scripts/world/item_models.gd",
                        "client/tests/spikes_b*"), areas=("perf", "models")),
    TestEntry("item_scene_reads_test", "godot_script", "item_scene_reads_test.gd", suite="godot",
              triggers=("client/scripts/world/item_models.gd", "client/addons/zenith_export/models_export.gd",
                        "client/scripts/world/job_pool.gd", "client/tests/item_scene_reads*"), areas=("models", "perf")),
    TestEntry("log_flush_test", "godot_script", "log_flush_test.gd", suite="godot",
              triggers=("client/project.godot", "client/tests/log_flush*"), areas=("tools",)),
    TestEntry("shadow_filter_early_test", "godot_script", "shadow_filter_early_test.gd", suite="godot",
              triggers=("client/scripts/world/sun_shadows.gd", "client/scripts/menu/boot.gd",
                        "client/tests/shadow_filter_early*"), areas=("perf", "render")),
    TestEntry("stall_watchdog_test", "godot_script", "stall_watchdog_test.gd",
              args=("--", "--stall-watchdog=1"), suite="godot",
              triggers=("client/scripts/debug/stall_watchdog.gd", "client/scripts/debug/stall_crumb.gd",
                        "client/tests/stall_watchdog*"), areas=("perf", "tools")),
    TestEntry("switches_test", "godot_script", "switches_test.gd", suite="godot",
              triggers=("client/scripts/switches.gd", "client/scripts/main.gd", "client/tests/switches_test*"), areas=("menu", "tools")),
    TestEntry("ups_governor_v2_test", "godot_script", "ups_governor_v2_test.gd", suite="godot",
              triggers=("client/scripts/world/ups_governor.gd", "client/tests/ups_governor_v2_test*"), areas=("net", "perf")),
    TestEntry("model_pictures_test", "godot_script", "model_pictures_test.gd", suite="godot",
              triggers=("client/scripts/world/model_textures.gd", "client/scripts/world/model_library.gd",
                        "client/scripts/world/model_file.gd",
                        "client/scripts/world/model_skin.gd", "client/tests/model_pictures_test*"), areas=("models", "render")),
    # WebP pictures (EXT_texture_webp, a compressed pack) load in Godot's reader and Zenith's wired one.
    TestEntry("model_webp_test", "godot_script", "model_webp_test.gd", suite="godot",
              triggers=("client/scripts/world/model_textures.gd", "client/scripts/world/model_library.gd",
                        "client/scripts/world/model_file.gd",
                        "client/tests/model_webp_test*"), areas=("models", "render")),
    # A model's own files and the saved backdrops' index are read as data (model_file.gd, backdrop_list.gd).
    TestEntry("files_as_data_test", "godot_script", "files_as_data_test.gd", suite="godot",
              triggers=("client/scripts/world/model_file.gd", "client/scripts/world/model_textures.gd",
                        "client/scripts/world/model_library.gd", "client/scripts/world/model_packs.gd",
                        "client/scripts/world/item_models.gd", "client/scripts/player/character_gltf.gd",
                        "client/scripts/menu/backdrop_list.gd", "client/tests/files_as_data*"), areas=("models", "menu")),
    # Damaged model files are left out before Godot's reader gets them, and the next pack's is drawn.
    TestEntry("damaged_models_test", "godot_script", "damaged_models_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/model_check_native*", "client/scripts/world/model_file.gd",
                        "client/scripts/world/model_textures.gd", "client/scripts/world/model_library.gd",
                        "client/scripts/world/model_packs.gd", "client/scripts/world/item_models.gd",
                        "client/scripts/world/decoratives.gd", "client/scripts/player/character_gltf.gd",
                        "client/scripts/player/avatar.gd", "client/tests/damaged_models*"), areas=("models",)),
    TestEntry("model_load_test", "godot_script", "model_load_test.gd", suite="godot",
              triggers=_MODEL_DONE_TRIGGERS, done_only=True, areas=("models", "perf")),
    TestEntry("model_textures_test", "godot_script", "model_textures_test.gd", suite="godot",
              triggers=_MODEL_DONE_TRIGGERS, done_only=True, areas=("models", "render")),
    TestEntry("model_lod_slice_native_test", "godot_script", "model_lod_slice_native_test.gd", suite="godot",
              triggers=("client/scripts/world/model_lods.gd", "client/scripts/addons/addon_creatures.gd",
                        "client/native/belt_sim/src/model_lod_native*",
                        "client/native/belt_sim/src/creature_mesh_slice_native*",
                        "client/tests/model_lod_slice_native*"), areas=("models", "lod", "perf")),
    TestEntry("char_lod_zoom_test", "godot_script", "char_lod_zoom_test.gd", suite="godot",
              triggers=("client/scripts/world/view_priority.gd", "client/scripts/world/belt_lods.gd",
                        "client/scripts/world/far_chunks.gd", "client/scripts/world/ao_zoom.gd",
                        "client/scripts/world/model_lods.gd", "client/scripts/world/world.gd",
                        "client/tests/char_lod_zoom*"), areas=("lod", "render")),
    TestEntry("zoom_lod_test", "godot_script", "zoom_lod_test.gd", suite="godot",
              triggers=("client/scripts/world/zoom_lod.gd", "client/scripts/world/far_chunks.gd",
                        "client/scripts/world/chunk_view.gd", "client/scripts/world/world.gd",
                        "client/scripts/world/model_lods.gd", "client/shaders/far_merged*",
                        "client/shaders/far_tree_crown*", "client/shaders/factorio_material*",
                        "client/tests/zoom_lod*"), areas=("lod", "render")),
    TestEntry("cut_lods_test", "godot_script", "cut_lods_test.gd", suite="godot",
              triggers=("client/scripts/world/view_ahead.gd", "client/scripts/world/world.gd",
                        "client/scripts/world/far_chunks.gd", "client/scripts/world/cliff_wall.gd",
                        "client/scripts/world/chunk_view.gd", "client/scripts/addons/addon_world.gd",
                        "client/tests/cut_lods*"), areas=("lod", "world", "addons")),
    TestEntry("terrain_mesher_native_test", "godot_script", "terrain_mesher_native_test.gd", suite="godot",
              triggers=("client/scripts/world/terrain_mesher*.gd", "client/scripts/world/terrain_textures.gd",
                        "client/native/belt_sim/src/terrain_mesher_native*", "client/tests/terrain_mesher_native*"), areas=("world", "render", "perf")),
    TestEntry("building_joins_test", "godot_script", "building_joins_test.gd", suite="godot",
              triggers=("client/scripts/world/building_joins.gd", "client/scripts/world/mirrored_models.gd",
                        "client/scripts/world/wagon_arms.gd", "client/scripts/world/ghosts.gd", "client/scripts/world/pipe_covers.gd",
                        "client/scripts/world/movers.gd", "client/data/rail_extensions.json",
                        "client/native/belt_sim/src/building_joins_native*", "client/native/belt_sim/src/model_assets_native*",
                        "client/tests/building_joins*"), areas=("world", "render")),
    TestEntry("undo_history_test", "godot_script", "undo_history_test.gd", suite="godot",
              triggers=("client/scripts/player/player_input.gd", "client/scripts/player/drag_build.gd",
                        "client/scripts/net/bridge.gd", "client/tests/undo_history*"), areas=("world",)),
    TestEntry("start_script_test", "godot_script", "start_script_test.gd", suite="godot",
              triggers=("client/scripts/menu/game_swap.gd", "server/factorio-with-zenith.ps1", "server/core_split.ps1",
                        "client/tests/start_script*"), areas=("menu",)),
    TestEntry("paving_borders_test", "godot_script", "paving_borders_test.gd", suite="godot",
              triggers=("client/scripts/world/terrain_mesher*.gd", "client/native/belt_sim/src/paving_border_native*",
                        "client/native/belt_sim/src/terrain_mesher_native*", "client/shaders/paving_border*",
                        "client/tests/paving_borders*"), areas=("world", "render")),
    TestEntry("ground_blocks_test", "godot_script", "ground_blocks_test.gd", suite="godot",
              triggers=("client/scripts/world/ground_height.gd", "client/native/belt_sim/src/ground_blocks_native*",
                        "client/native/belt_sim/src/terrain_field_native*", "client/tests/ground_blocks*"), areas=("world", "perf")),
    TestEntry("ground_set_test", "godot_script", "ground_set_test.gd", suite="godot",
              triggers=("client/scripts/world/ground_height.gd", "client/native/belt_sim/src/ground_blocks_native*",
                        "client/shaders/ground_height*", "client/tests/ground_set*"), areas=("world", "render")),
    TestEntry("ground_async_test", "godot_script", "ground_async_test.gd", suite="godot",
              triggers=("client/scripts/world/ground_height.gd", "client/native/belt_sim/src/ground_blocks_native*",
                        "client/tests/ground_async*"), areas=("world", "perf")),
    TestEntry("cliff_fit_test", "godot_script", "cliff_fit_test.gd", suite="godot",
              triggers=("client/scripts/world/ground_height.gd", "client/shaders/ground_height*",
                        "client/scripts/addons/addon_terrain.gd", "client/scripts/world/model_library.gd",
                        "client/assets/models/packs/placeholders/cliff-*", "tools/models/nature/nauvis_geology.py",
                        "tools/models/nature/build_nauvis.py", "client/tests/cliff_fit*"), areas=("world", "render", "addons")),
    TestEntry("profiler_overlay_test", "godot_script", "profiler_overlay_test.gd", suite="godot",
              triggers=("client/scripts/debug/debug_overlay.gd", "client/scripts/debug/probing.gd",
                        "client/tests/profiler_overlay*"), areas=("perf", "ui")),
    TestEntry("tree_lod_perf_test", "godot_script", "tree_lod_perf_test.gd", suite="godot",
              triggers=("client/scripts/world/model_lods.gd", "client/shaders/shadow_stand_in_leaf.gdshader",
                        "client/tests/tree_lod_perf_test.gd"), areas=("lod", "perf", "render")),
    TestEntry("blast_fx_test", "godot_script", "blast_fx_test.gd", suite="godot",
              triggers=("client/scripts/fx/weapon_fx.gd", "client/scripts/fx/sprite_fx.gd", "client/scripts/fx/ground_fire.gd",
                        "client/scripts/fx/fx.gd", "client/scripts/player/camera_rig.gd",
                        "client/native/belt_sim/src/sprite_fx_native*", "client/tests/blast_fx_test.gd"), with_area=True, areas=("render", "world")),
    TestEntry("flame_nozzle_test", "godot_script", "flame_nozzle_test.gd", suite="godot",
              triggers=("client/scripts/world/turrets.gd", "client/scripts/fx/weapon_fx.gd",
                        "client/tests/flame_nozzle_test.gd"), areas=("perf", "world")),
    TestEntry("weapon_fx_perf_test", "godot_script", "weapon_fx_perf_test.gd", suite="godot",
              triggers=("client/scripts/fx/sprite_fx.gd", "client/scripts/fx/weapon_fx.gd",
                        "client/tests/weapon_fx_perf_test.gd"), areas=("perf", "render")),
    TestEntry("anim_sweep_perf_test", "godot_script", "anim_sweep_perf_test.gd", suite="godot",
              triggers=("client/scripts/world/anim.gd", "client/scripts/world/signal_lights.gd",
                        "client/tests/anim_sweep_perf_test.gd"), areas=("perf", "world")),
    TestEntry("p6a_steady_test", "godot_script", "p6a_steady_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/factorio_ui.gd", "client/scripts/world/anim.gd",
                        "client/scripts/world/inserter_arms.gd", "client/tests/p6a_steady_test.gd"), areas=("world", "inserters", "perf")),
    TestEntry("anim_native_test", "godot_script", "anim_native_test.gd", suite="godot",
              triggers=("client/scripts/world/anim.gd", "client/scripts/world/turrets.gd",
                        "client/scripts/world/collectors.gd", "client/scripts/world/vehicle_anim.gd",
                        "client/native/belt_sim/src/anim_native*", "client/tests/anim_native*"), areas=("world", "inserters", "perf")),
    TestEntry("collector_arms_native_test", "godot_scene", "collector_arms_native_test.tscn", suite="godot",
              triggers=("client/scripts/world/anim.gd", "client/scripts/world/collectors.gd",
                        "client/native/belt_sim/src/collector_arms_native*", "client/tests/collector_arms*"), areas=("world", "perf")),
    TestEntry("slots_lag_test", "godot_script", "slots_lag_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/ui_model.gd", "client/scripts/ui/factorio/quickbar.gd",
                        "client/scripts/ui/factorio/crafting_panel.gd", "client/tests/slots_lag_test.gd"), with_area=True, areas=("ui", "perf")),
    TestEntry("character_window_width_test", "godot_script", "character_window_width_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/character_window.gd", "client/scripts/ui/factorio/planet_info.gd",
                        "client/tests/character_window_width_test.gd"), with_area=True, areas=("ui",)),
    TestEntry("inventory_first_open_test", "godot_script", "inventory_first_open_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/crafting_panel.gd", "client/scripts/ui/factorio/character_window.gd",
                        "client/tests/inventory_first_open_test.gd"), with_area=True, areas=("ui",)),
    TestEntry("recipe_conditions_test", "godot_scene", "recipe_conditions_test.tscn", suite="godot",
              triggers=("client/scripts/ui/factorio/surface_conditions.gd", "client/scripts/ui/factorio/crafting_panel.gd",
                        "client/scripts/ui/factorio/production_panels.gd", "client/tests/recipe_conditions*"), with_area=True, areas=("ui",)),
    TestEntry("chat_lines_test", "godot_scene", "chat_lines_test.tscn", suite="godot",
              triggers=("client/scripts/ui/factorio/chat_window.gd", "client/scripts/ui/factorio/console_commands.gd",
                        "client/scripts/world/locale_names.gd", "client/tests/chat_lines*"), areas=("ui",)),
    TestEntry("recipe_tooltip_test", "godot_script", "recipe_tooltip_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/recipe_ahead.gd", "client/scripts/ui/factorio/info_text.gd",
                        "client/scripts/ui/factorio/pedia_cache.gd", "client/tests/recipe_tooltip_test.gd"), areas=("ui",)),
    TestEntry("facts_text_test", "godot_script", "facts_text_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/info_text.gd", "client/scripts/ui/factorio/crafting_panel.gd",
                        "client/scripts/ui/factorio/factoriopedia.gd", "client/scripts/ui/factorio/planet_info.gd",
                        "client/scripts/ui/factorio/entity_info.gd", "client/scripts/ui/factorio/production_panels.gd",
                        "client/scripts/ui/factorio/ui_model.gd", "client/scripts/world/locale_names.gd", "client/scripts/world/protos.gd",
                        "client/scripts/ui/factorio/alerts.gd", "client/scripts/ui/factorio/alerts_config.gd",
                        "client/native/belt_sim/src/ui_core_native.cpp", "client/tests/facts_text_test.gd"), with_area=True, areas=("ui",)),
    TestEntry("q3x_ui_test", "godot_script", "q3x_ui_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/info_text.gd", "client/scripts/ui/factorio/ui_model.gd",
                        "client/scripts/ui/factorio/cursor_stack.gd", "client/scripts/ui/factorio/game_cursor.gd",
                        "client/scripts/ui/factorio/factorio_ui.gd", "client/scripts/player/player_input.gd",
                        "client/scripts/menu/boot.gd", "client/scripts/menu/menu_warmup.gd", "client/tests/q3x_ui_test.gd"), areas=("ui",)),
    TestEntry("hover_first_build_test", "godot_script", "hover_first_build_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/entity_info.gd", "client/tests/hover_first_build_test.gd"), areas=("ui", "perf")),
    TestEntry("card_status_test", "godot_script", "card_status_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/entity_info.gd", "client/scripts/ui/factorio/machine_screen.gd",
                        "client/tests/card_status_test.gd"), areas=("ui",)),
    TestEntry("hover_panel_update_test", "godot_script", "hover_panel_update_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/entity_info.gd", "client/scripts/ui/factorio/kit.gd",
                        "client/tests/hover_panel_update_test.gd"), areas=("ui",)),
    TestEntry("window_input_test", "godot_script", "window_input_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/machine_screen.gd", "client/scripts/ui/factorio/circuit_window.gd", "client/scripts/ui/factorio/entity_panels.gd", "client/scripts/ui/factorio/schedule_editor.gd", "client/scripts/ui/factorio/production_panels.gd",
                        "client/tests/window_input_test.gd"), areas=("ui",)),
    TestEntry("pick_free_slot_test", "godot_script", "pick_free_slot_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/factorio_ui.gd",
                        "client/tests/pick_free_slot_test.gd"), areas=("ui",)),
    TestEntry("held_flip_test", "godot_script", "held_flip_test.gd", suite="godot",
              triggers=("client/scripts/player/player_input.gd",
                        "client/tests/held_flip_test.gd"), areas=("ui",)),
    TestEntry("map_unseen_shade_test", "godot_script", "map_unseen_shade_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/ui_model.gd", "client/scripts/ui/factorio/map_cache.gd", "client/scripts/ui/factorio/map_layers.gd",
                        "client/tests/map_unseen_shade_test.gd"), areas=("ui",)),
    TestEntry("render_cleanup_perf_test", "godot_script", "render_cleanup_perf_test.gd", suite="godot",
              triggers=("client/scripts/world/signal_lights.gd", "client/scripts/world/frame_budget.gd",
                        "client/scripts/world/item_cards.gd", "client/scripts/world/robot_swarm.gd",
                        "client/scripts/world/creatures.gd", "client/scripts/menu/settings.gd",
                        "client/scripts/player/player_input.gd", "client/tests/render_cleanup_perf_test.gd"), areas=("render", "perf")),
    TestEntry("unload_burst_perf_test", "godot_script", "unload_burst_perf_test.gd", suite="godot",
              triggers=("client/scripts/world/free_later.gd", "client/tests/unload_burst_perf_test.gd"), areas=("world", "perf")),
    TestEntry("robot_items_test", "godot_script", "robot_items_test.gd", suite="godot",
              triggers=("client/scripts/world/robot_items.gd", "client/scripts/world/item_cards.gd",
                        "client/scripts/world/movers.gd", "client/shaders/item_body.gdshaderinc",
                        "client/shaders/item_card.gdshader", "client/shaders/mover_records.gdshaderinc",
                        "client/shaders/factorio_material.gdshaderinc", "client/tests/robot_items_test.gd"), areas=("movers", "render")),
    TestEntry("robot_items_cull_test", "godot_script", "robot_items_cull_test.gd", suite="godot",
              triggers=("client/scripts/world/robot_items.gd", "client/scripts/world/item_cards.gd",
                        "client/tests/robot_items_cull_test.gd"), areas=("movers", "render")),
    TestEntry("belt_mid_lod_test", "godot_script", "belt_mid_lod_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_lods.gd", "client/scripts/world/chunk_view.gd",
                        "client/tests/belt_mid_lod_test.gd"), areas=("belts", "lod")),
    TestEntry("texture_compress_native_test", "godot_script", "texture_compress_native_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/texture_compress_native.h",
                        "client/native/belt_sim/src/texture_compress_native.cpp",
                        "client/native/belt_sim/src/register_types.cpp",
                        "client/scripts/world/terrain_textures.gd",
                        "client/scripts/world/decoratives.gd",
                        "client/scripts/world/decor_sheet_baker.gd",
                        "client/tests/texture_compress_native_test.gd"), areas=("render", "world", "perf")),
    # Pictures whose sides are not whole blocks of 4 pixels are never block-compressed (Direct3D 12 on older cards refuses them).
    TestEntry("odd_pictures_test", "godot_script", "odd_pictures_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/texture_compress_native.*",
                        "client/scripts/world/model_textures.gd",
                        "client/tests/odd_pictures_test.gd"), with_area=True, areas=("models", "render")),
    TestEntry("vram_compress_height_test", "godot_script", "vram_compress_height_test.gd", suite="godot",
              triggers=("client/native/belt_sim/src/texture_compress_native.*",
                        "client/scripts/world/model_textures.gd",
                        "client/scripts/world/terrain_textures.gd",
                        "client/scripts/world/ground_height.gd",
                        "client/scripts/world/decor_sheet_baker.gd",
                        "client/scripts/switches.gd",
                        "client/shaders/factorio_material.gdshaderinc",
                        "client/shaders/item_pbr.gdshaderinc",
                        "client/tests/vram_compress_height_test.gd"), with_area=True, areas=("render", "world", "perf")),
    TestEntry("mv_shader_perf_test", "godot_script", "mv_shader_perf_test.gd", suite="godot",
              triggers=("client/scripts/world/belt_mv.gd", "client/shaders/ghost_card.gdshader",
                        "client/shaders/sprite_card.gdshaderinc", "client/shaders/factorio_material.gdshaderinc",
                        "client/tests/addon_sources.gd", "client/tests/mv_shader_perf_test.gd"), areas=("render", "perf", "belts")),
    # Perf audit P1 + P5: the opaque (discard-free) shader variants, the fade's whole-shader swap, the noise gate, the
    # ground's hardware filter (headless: no shader is compiled, so source and picker checks).
    TestEntry("opaque_early_z_test", "godot_script", "opaque_early_z_test.gd", suite="godot",
              triggers=("client/scripts/world/opaque_fade.gd", "client/shaders/factorio_material.gdshaderinc",
                        "client/shaders/far_merged.gdshader", "client/shaders/far_tree_crown.gdshader",
                        "client/shaders/ground_height.gdshaderinc", "client/scripts/world/shader_warmup.gd",
                        "client/scripts/world/pipeline_warm.gd", "client/scripts/world/ground_height.gd",
                        "client/tests/opaque_early_z_test.gd"), areas=("render", "lod", "perf")),
    # perf-w3-render (R1): no direct renderer read in the scripts that had them (static, fast), and the client
    # headless on the editor build with the render thread: no per-frame main-thread wait (starts its own Godot).
    TestEntry("render_sync_check --static", "py", "tools/render_sync_check.py", args=("--static", "--strict"), suite="fast",
              triggers=("client/scripts/ui/factorio/model_preview.gd", "client/scripts/world/ghosts.gd",
                        "client/scripts/world/pipe_covers.gd", "client/scripts/world/decoratives.gd",
                        "client/scripts/world/sprite_standins.gd", "client/scripts/world/model_library.gd",
                        "client/scripts/world/terrain_textures.gd", "client/scripts/world/chunk_view.gd",
                        "client/scripts/world/render_reads.gd", "tools/render_sync_check.py"), areas=("render", "perf")),
    TestEntry("render_sync_check --run", "py", "tools/render_sync_check.py", args=("--run",), suite="godot",
              triggers=("tools/render_sync_check.py", "tools/test_profile.py", "client/scripts/debug/run_profile.gd"), areas=("render", "perf")),
    # The soak driver never waits for the renderer and fetches a big world's entities only for its memory lines.
    TestEntry("test_soak_driver", "py", "tools/test_soak_driver.py", suite="godot",
              triggers=("tools/bench/soak/driver/*", "tools/test_soak_driver.py", "client/tests/soak_driver_probe.gd"), areas=("tools", "perf")),
    # walk-t1: the stutter probe makes no renderer read on the main thread with the render thread on its own.
    TestEntry("stutter_probe_reads_test", "godot_scene", "stutter_probe_reads_test.tscn",
              args=("--render-thread", "separate"), suite="godot",
              triggers=("client/scripts/debug/stutter_probe.gd", "client/scripts/debug/render_stats.gd",
                        "client/tests/stutter_probe_reads_test*"), with_area=True, areas=("render", "perf")),
    TestEntry("render_reads_test", "godot_script", "render_reads_test.gd", suite="godot",
              triggers=("client/scripts/world/render_reads.gd", "client/tests/render_reads_test.gd"), areas=("render",)),
    TestEntry("godot48_compat_test", "godot_script", "godot48_compat_test.gd", suite="godot",
              triggers=("client/scripts/world/visuals.gd", "client/scripts/world/looks.gd",
                        "client/scripts/world/aim_pick.gd", "client/scripts/player/camera_rig.gd",
                        "client/scripts/world/texture_stream_48.gd", "client/tests/godot48_compat_test.gd"), with_area=True, areas=("render", "perf")),
    TestEntry("megabase_lights_shadows_test", "godot_script", "megabase_lights_shadows_test.gd", suite="godot",
              triggers=("client/scripts/world/movers.gd", "client/scripts/world/turrets.gd",
                        "client/scripts/world/world.gd", "client/scripts/world/sun_shadows.gd",
                        "client/scripts/world/model_lods.gd", "client/scripts/world/far_chunks.gd",
                        "client/shaders/shadow_stand_in_leaf.gdshader", "client/scripts/switches.gd",
                        "client/tests/megabase_lights_shadows_test*"), with_area=True, areas=("render", "lod", "perf")),
    TestEntry("hud_walk_spikes_test", "godot_script", "hud_walk_spikes_test.gd", suite="godot",
              triggers=("client/scripts/ui/factorio/map_disk_cache.gd", "client/scripts/ui/factorio/map_cache.gd",
                        "client/scripts/ui/factorio/icons_ahead.gd", "client/scripts/ui/factorio/recipe_ahead.gd",
                        "client/scripts/fx/fx.gd", "client/scripts/fx/ambience.gd",
                        "client/scripts/world/chunk_view.gd", "client/scripts/world/robot_items.gd",
                        "client/scripts/world/item_cards.gd", "client/scripts/world/pipeline_warm.gd",
                        "client/scripts/world/model_library.gd", "client/scripts/net/bridge.gd",
                        "client/tests/hud_walk_spikes_test.gd"), areas=("perf", "ui", "world", "audio", "net")),
    # Starts one Godot test itself, as above: the player's own Godot logs left alone.
    TestEntry("test_godot_logs", "py", "tools/test_godot_logs.py", suite="godot",
              triggers=("tools/check.py", "tools/test_godot_logs.py"), areas=("tools",)),
]


def _changed_models(files: list[str]) -> list[str]:
    """The packs' models (tools/models/packs.py) as check.py names them: FUE5's share names with ours.
    Not their items/ (item models, which items.py checks; fnmatch's * crosses folders), nor files deleted
    since the base (the removed placeholder decoratives were each a 'missing' FAIL)."""
    return sorted({
        (f if "/decoratives/" in f else ("fue5/" if f.startswith("client/assets/models/packs/fue5/") else "") + pathlib.Path(f).name[:-4])
        for f in files
        if fnmatch.fnmatch(f, "client/assets/models/packs/*/*.glb") and "/items/" not in f and (REPO / f).exists()
    })


DOWNSTREAM: list[tuple[tuple[str, ...], tuple[str, ...], tuple[str, ...], str | None]] = [
    (("mod/factorio-3d-bridge/scripts/session.lua", "mod/factorio-3d-bridge/scripts/transport.lua",
      "mod/factorio-3d-bridge/control.lua", "mod/factorio-3d-bridge/scripts/registry.lua"),
     ("bridge_fuzz_test", "bridge_queue_stress_test", "bridge_queue_native_test", "wire_decode_native_test"),
     ("protocol",), None),
    (("tools/protocol.py",),
     ("bridge_fuzz_test", "wire_decode_native_test", "lod_decode_native_test", "belt_v2_wire_m2_test"),
     ("protocol",), None),
    (("client/scripts/net/bridge.gd", "client/scripts/net/wire_decode.gd", "client/scripts/net/message_decode.gd"),
     ("bridge_fuzz_test", "silent_resume_test", "silent_resume_test off", "bridge_queue_stress_test", "bridge_queue_native_test", "bridge_coalesce_scan_test",
      "parts_join_test", "wire_decode_native_test", "lod_decode_native_test", "megabase_prio_test"), (), "ui_test world"),
    (("client/scripts/world/world.gd", "client/scripts/world/chunk_view.gd"),
     ("chunk_streaming_test", "chunk_build_native_test", "world_store_native_test", "far_gather_job_test",
      "zoom_lod_test", "char_lod_zoom_test", "movers_native_test", "inserter_rest_index_test",
      "render_sync_check --static"), (), "ui_test world"),
    (("client/scripts/world/model_library.gd", "client/scripts/world/model_packs.gd",
      "client/scripts/world/model_textures.gd", "client/scripts/world/model_file.gd", "client/scripts/world/model_lods.gd"),
     ("model_packs_test", "model_pictures_test", "odd_pictures_test", "files_as_data_test", "damaged_models_test", "model_preview_test", "model_make_steps_test",
      "belt_caps_test", "inserter_bind_stamp_test", "zoom_lod_test", "render_sync_check --static"),
     (), None),
    (("client/scripts/world/ground_height.gd", "client/scripts/world/terrain_mesher.gd"),
     ("ground_blocks_test", "ground_set_test", "cliff_fit_test", "lod_mesher_test",
      "terrain_decor_opt_test", "terrain_mesher_native_test", "model_preview_test"), (), None),
    (("client/scripts/world/belt_sim.gd", "client/scripts/world/belt_items.gd",
      "client/scripts/world/belt_lattice.gd", "client/scripts/world/belt_v2_adapter.gd",
      "client/scripts/world/belt_lines_draw.gd", "client/native/belt_sim/src/*"),
     ("test_native_portability_check", "belt_g1a_test", "belt_g3_sim_draw_test", "belt_g4_client_test",
      "belt_lines_v2_test", "belt_v2_invariants_test", "belt_v2_scoped_undo_test",
      "belt_v2_adapter_test", "belt_v2_hsw_and_hrun_test", "belt_lines_draw_test", "test_belt_lab units",
      "belt_hsw_test", "belt_clock_sync_test", "temporal_mv_test", "belt_lane_inset_test"), (), None),
    (("client/scripts/world/inserter_arms.gd", "client/scripts/world/inserter_swing.gd"),
     ("inserter_arms_native_test", "inserter_pose_native_test", "inserter_loop_native_test",
      "inserter_ingest_native_test", "inserter_rest_index_test", "inserter_pick_test",
      "belt_hsw_test", "megabase_prio_test"), (), None),
    (("client/scripts/menu/settings.gd", "client/scripts/switches.gd"),
     ("switches_test", "upscalers_test", "upscaler_look_test", "factorio_keys_test",
      "settings_shared_test", "settings_types_test", "settings_wind_test", "render_cleanup_perf_test"), (), None),
    (("client/scripts/ui/factorio/ui_model.gd", "client/scripts/ui/factorio/kit.gd",
      "client/scripts/ui/factorio/factorio_ui.gd"),
     ("slots_lag_test", "inventory_first_open_test", "icons_later_test", "icons_ahead_test",
      "research_list_test", "qol_tooltips_test", "ui_core_native_test", "factorio_ui_native_test"), (), "ui_test ui"),
    (("client/shaders/factorio_material*", "client/shaders/ground_height*", "client/shaders/item*"),
     ("temporal_mv_test", "mv_shader_perf_test", "opaque_early_z_test", "cliff_low_shadow_test",
      "nature_looks_test", "item_materials_test", "item_contact_test", "belt_cover_test"), (), "ui_test shaders"),
    (("client/scripts/addons/*",),
     ("addon_test", "addons_modfiles_native_test", "safe_delete_test", "cliff_fit_test", "cut_lods_test"), (), None),
]


def _entry_by_name() -> dict[str, TestEntry]:
    return {e.name: e for e in TESTS}


def _apply_bridge_only(checks: list[Check], bridge_only: str | None) -> None:
    if not bridge_only:
        return
    for c in checks:
        if c.name in ("test_bridge", "test_bridge --binary"):
            c.command = [*c.command, "--only", bridge_only]
            c.slow = False


# test_bridge.py is one process on one core: with --jobs it runs as this many (`--shard i/n`), with and without --binary.
BRIDGE_SHARDS = 8


def bridge_shards(checks: list[Check], jobs: int) -> list[Check]:
    """The checks with the whole bridge suites in their shards, when several checks may run at once. Not a run of chosen
    slices (--bridge-only)."""
    out: list[Check] = []
    for c in checks:
        if jobs > 1 and c.name in ("test_bridge", "test_bridge --binary") and "--only" not in c.command:
            out += [Check(f"{c.name} {i}/{BRIDGE_SHARDS}", [*c.command, "--shard", f"{i}/{BRIDGE_SHARDS}"], serial=c.serial, slow=c.slow,
                          rerun=c.rerun) for i in range(1, BRIDGE_SHARDS + 1)]
        else:
            out.append(c)
    return out


# Chosen bridge slices up to this many seconds (plain) aren't slow, so --fast runs them too; a run takes about CHOSEN_RUN_S.
CHOSEN_FAST_S, CHOSEN_RUN_S = 60.0, 15.0


def choose_bridge_parts(checks: list[Check], files: list[str], base: str, jobs: int) -> tuple[list[Check], str]:
    """The checks with the bridge suites cut down to the slices the changed files can reach (tools/mod_tests/bridge_cover.py),
    and a note. The whole suites stay when that can't be told."""
    names = ("test_bridge", "test_bridge --binary")
    if not any(c.name in names for c in checks):
        return checks, ""
    if str(REPO / "tools" / "mod_tests") not in sys.path:
        sys.path.insert(0, str(REPO / "tools" / "mod_tests"))
    import bridge_cover
    import test_bridge
    parts, why = bridge_cover.parts_for(files, base)
    if parts is None:
        return checks, f"test_bridge runs every slice: {why}"
    all_slices = test_bridge.slice_files()
    seconds = sum(test_bridge.PART_SECONDS.get(s, 1.0) for s in [*parts, *test_bridge.needed_before(all_slices, parts)])
    runs = test_bridge.deal(all_slices, parts, max(1, min(BRIDGE_SHARDS, round(seconds / CHOSEN_RUN_S)) if jobs > 1 else 1))
    out: list[Check] = []
    for c in checks:
        if c.name not in names:
            out.append(c)
            continue
        out += [Check(f"{c.name} chosen {i}/{len(runs)}", [*c.command, "--parts", ",".join(run)], serial=c.serial, slow=seconds > CHOSEN_FAST_S,
                      rerun=c.rerun) for i, run in enumerate(runs, 1)]
    return out, f"test_bridge: {why} (bridge_cover.json), about {seconds:.0f} s; --done runs every slice"


def _apply_fast(checks: list[Check], notes: list[str]) -> list[Check]:
    deferred = [c.name for c in checks if c.slow]
    if deferred:
        notes.append(f"deferred {len(deferred)} slow check(s): {', '.join(deferred)} (drop --fast or use --done when ready)")
    return [c for c in checks if not c.slow]


def downstream_checks(files: list[str], base_checks: list[Check], py: str) -> tuple[list[Check], dict[str, str]]:
    """Expand changed core files to downstream consumer checks not already in `base_checks`."""
    existing = {c.name for c in base_checks}
    by_name = _entry_by_name()
    areas_by_label = {label: sections for label, _pats, sections, _always in AREAS}
    extra: list[Check] = []
    reasons: dict[str, str] = {}

    def add_check(chk: Check, src_file: str) -> None:
        if chk.name in existing or any(c.name == chk.name for c in extra):
            return
        extra.append(chk)
        reasons[chk.name] = f"downstream of {src_file}"

    for patterns, target_names, target_areas, ui_area_name in DOWNSTREAM:
        matched_files = [f for f in files if any_match([f], *patterns)]
        if not matched_files:
            continue
        src = matched_files[0]
        for entry in TESTS:
            if not_here(entry):
                continue
            if entry.done_only:
                continue
            if entry.name in target_names or any(a in target_areas for a in entry.areas):
                add_check(entry.to_check(py), src)
        for name in target_names:
            entry = by_name.get(name)
            if entry is not None and not not_here(entry):
                add_check(entry.to_check(py), src)
        if ui_area_name and ui_area_name in areas_by_label:
            add_check(godot_scene(ui_area_name, "ui_test.tscn", "--", "--only=" + areas_by_label[ui_area_name]), src)
    return extra, reasons


def plan(
    files: list[str],
    ui: str | None,
    done: bool,
    *,
    downstream: bool = False,
    fast: bool = False,
    bridge_only: str | None = None,
    base: str | None = None,
    jobs: int = 1,
) -> tuple[list[Check], list[str]]:
    """The checks for these files, and notes on what isn't checked here. With `base`, what they are compared with, the
    bridge suite runs only the slices they can reach."""
    py = python_path()
    checks: list[Check] = []
    notes: list[str] = []

    def add(check: Check) -> None:
        if not any(c.name == check.name for c in checks):
            checks.append(check)

    scripts = [f for f in files if f.endswith(".gd") and (REPO / f).exists()]
    models = _changed_models(files)
    client_code = any_match(files, *_UI_TRIGGERS)
    covered_by_tests: set[str] = set()
    ui_area_added = False

    for entry in TESTS:
        if entry.kind == "gdparse":
            if scripts:
                add(entry.to_check(py, tuple(scripts)))
            continue
        if entry.kind == "models_check":
            if models:
                add(entry.to_check(py, tuple(models)))
            elif any_match(files, *entry.triggers):
                covered_by_tests.update(f for f in files if any_match([f], *entry.triggers))
                add(entry.to_check(py))
            continue
        if entry.target == "ui_test.tscn":
            if ui:
                add(godot_scene("ui_test " + ui, "ui_test.tscn", "--", "--only=" + ui))
            elif done and client_code:
                add(entry.to_check(py))
            continue
        if entry.done_only:
            if done and (any_match(files, *entry.triggers) or (models and entry.triggers == _MODEL_DONE_TRIGGERS)):
                add(entry.to_check(py))
            continue
        if entry.triggers and any_match(files, *entry.triggers):
            if not entry.with_area:
                covered_by_tests.update(f for f in files if any_match([f], *entry.triggers))
            if not_here(entry):
                notes.append(not_here(entry))
            else:
                add(entry.to_check(py))

    if not ui and not done:
        unmatched = [f for f in files if f not in covered_by_tests]
        covered_by_area: set[str] = set()
        for area_name, patterns, sections, always_run in AREAS:
            pool = files if always_run else [f for f in unmatched if f not in covered_by_area]
            hits = [f for f in pool if any_match([f], *patterns)]
            if hits:
                add(godot_scene(area_name, "ui_test.tscn", "--", "--only=" + sections))
                ui_area_added = True
                if not always_run:
                    covered_by_area.update(hits)
        if client_code and not ui_area_added:
            notes.append("the UI test isn't run: --ui <sections> for the sections you touched, --done for all of it once the change is finished")

    if downstream:
        extra, reasons = downstream_checks(files, checks, py)
        if extra:
            checks.extend(extra)
            notes.append(f"downstream ({len(extra)}): " + ", ".join(f"{c.name} [{reasons[c.name]}]" for c in extra))

    _apply_bridge_only(checks, bridge_only)
    if base and not done and not bridge_only:
        checks, note = choose_bridge_parts(checks, files, base, jobs)
        if note:
            notes.append(note)
        for c in checks:
            if c.name == "launcher":
                c.command = [*c.command, "--changed", ",".join(f for f in files if f.startswith("launcher/"))]
    if fast:
        checks = _apply_fast(checks, notes)

    if models and not done:
        notes.append("model loading isn't run: --done once the change is finished")
    if any_match(files, "client/shaders/*") and not ui_area_added and not ui and not done:
        notes.append("shaders have no automatic check here")
    return checks, notes


def select_by_area(
    areas_arg: str,
    *,
    fast: bool = False,
    bridge_only: str | None = None,
) -> tuple[list[Check], list[str]]:
    """Select checks tagged with any comma-separated area name from SYSTEM_AREAS."""
    wanted = [a.strip() for a in areas_arg.split(",") if a.strip()]
    if not wanted:
        raise SystemExit(f"empty --area list (valid: {', '.join(sorted(SYSTEM_AREAS))})")
    unknown = [a for a in wanted if a not in SYSTEM_AREAS]
    if unknown:
        raise SystemExit(f"unknown area(s): {', '.join(unknown)} (valid: {', '.join(sorted(SYSTEM_AREAS))})")
    py = python_path()
    checks: list[Check] = []
    notes: list[str] = []
    wanted_set = set(wanted)
    for entry in TESTS:
        if not wanted_set & set(entry.areas):
            continue
        if not_here(entry):
            notes.append(not_here(entry))
        else:
            checks.append(entry.to_check(py))
    _apply_bridge_only(checks, bridge_only)
    if fast:
        checks = _apply_fast(checks, notes)
    return checks, notes


def select_by_name(
    names_arg: str,
    *,
    fast: bool = False,
    bridge_only: str | None = None,
) -> tuple[list[Check], list[str]]:
    """Select checks matching any comma-separated name or fnmatch glob."""
    patterns = [p.strip() for p in names_arg.split(",") if p.strip()]
    if not patterns:
        raise SystemExit("empty --name filter")
    py = python_path()
    checks: list[Check] = []
    notes: list[str] = []
    for entry in TESTS:
        if not any(entry.name == pat or fnmatch.fnmatch(entry.name, pat) for pat in patterns):
            continue
        if not_here(entry):
            notes.append(not_here(entry))
        else:
            checks.append(entry.to_check(py))
    if not checks and not notes:
        raise SystemExit(f"no checks matched --name {names_arg!r}")
    _apply_bridge_only(checks, bridge_only)
    if fast:
        checks = _apply_fast(checks, notes)
    return checks, notes


def print_areas() -> None:
    """Print every area in SYSTEM_AREAS with counts of total, fast, parallel, and serial checks."""
    width = max(len(a) for a in SYSTEM_AREAS)
    print(f"check.py areas ({len(SYSTEM_AREAS)}):\n")
    for area, desc in SYSTEM_AREAS.items():
        entries = [e for e in TESTS if area in e.areas and not not_here(e)]
        fast_n = sum(1 for e in entries if not e.slow)
        par_n = sum(1 for e in entries if not e.serial)
        ser_n = sum(1 for e in entries if e.serial)
        print(f"  {area:<{width}}  {len(entries):2d} checks ({fast_n:2d} fast, {par_n:2d} parallel, {ser_n:2d} serial)  {desc}")


def all_scripts() -> list[str]:
    """Every GDScript file of the client, as paths from the repo's root (not Godot's .godot cache)."""
    return sorted(p.relative_to(REPO).as_posix() for p in (REPO / "client").rglob("*.gd") if ".godot" not in p.parts)


def all_checks(which: str) -> list[Check]:
    """--all: the fast suites (CI's tests job) or the headless Godot tests (CI's ui job), in registry order."""
    py = python_path()
    wanted: set[str] = set()
    if which in ("fast", "both"):
        wanted.add("fast")
    if which in ("godot", "both"):
        wanted.add("godot")
    checks: list[Check] = []
    for entry in TESTS:
        if entry.suite not in wanted:
            continue
        if not not_here(entry):
            checks.append(entry.to_check(py))
    return checks


def public_source() -> bool:
    """Whether this is the published source: the working repository always has AGENTS.md, which is never published."""
    return not (REPO / "AGENTS.md").exists()


def not_here(entry: TestEntry) -> str:
    """Why this check can't run in the public source, "" when it can. In the working repository nothing is skipped: there a
    file that is gone is a failure. One that needs a window is never run here, and says so."""
    if entry.window:
        return f"skipped {entry.name}: NOT RUN, it needs a window: python {entry.target}"
    if not entry.private or (REPO / entry.private).exists() or not public_source():
        return ""
    return f"skipped {entry.name}: it needs {entry.private}, which isn't in the public source"


def skipped_checks(which: str) -> list[str]:
    """--all's checks that can't be in this source, each as a line that says why."""
    return [why for e in TESTS if (which == "both" or e.suite == which) and (why := not_here(e))]


def parse_jobs(raw: str) -> int:
    val = raw.strip().lower()
    if val == "auto":
        # Half the threads, about the cores there are, when the owner's board says the PC is free (while they use it one
        # check runs at a time, whatever this says); without a board nobody knows, so at most four.
        half = max(1, (os.cpu_count() or 2) // 2)
        return half if test_telemetry.pace() is not None else min(4, half)
    try:
        n = int(val)
    except ValueError as e:
        raise SystemExit(f"invalid --jobs value {raw!r} (expected integer >= 1 or 'auto')") from e
    if n < 1:
        raise SystemExit("--jobs must be >= 1")
    return n


def no_factorio_env(logs: pathlib.Path) -> None:
    """--no-factorio: the children's environment as on a CI runner (paths.gd no_factorio). A fresh home and
    APPDATA (so Godot's user:// starts empty, as on a runner, and no %APPDATA%/Factorio or ~/.factorio is found)."""
    # A home of this run's own (two runs at once never share or delete each other's), removed at exit
    # through safe_delete (the junction rule: links inside go as links, never their targets).
    import atexit
    import tempfile
    sys.path.insert(0, str(REPO / "tools"))
    import safe_delete
    logs.mkdir(parents=True, exist_ok=True)
    home = pathlib.Path(tempfile.mkdtemp(prefix="no-factorio-home-", dir=logs)).resolve()
    atexit.register(safe_delete.remove_tree, home)
    (home / "AppData" / "Roaming").mkdir(parents=True)
    # Godot found before the home moves (the ~/Tools/Godot lookup would miss it after), handed to the children
    # that look for it themselves (render_sync_check --run), as $GODOT is on CI.
    godot = godot_path()
    if godot and not CHILD_ENV.get("GODOT"):
        CHILD_ENV["GODOT"] = godot
    CHILD_ENV["ZENITH_NO_FACTORIO"] = "1"
    CHILD_ENV["HOME"] = str(home)
    CHILD_ENV["USERPROFILE"] = str(home)
    CHILD_ENV["APPDATA"] = str(home / "AppData" / "Roaming")
    CHILD_ENV["XDG_DATA_HOME"] = str(home / ".local" / "share")
    CHILD_ENV["XDG_CONFIG_HOME"] = str(home / ".config")
    print(f"--no-factorio: ZENITH_NO_FACTORIO=1, home {home}", flush=True)


def profile_note() -> str:
    """The run's profile line, printed once: the registry's Godot tests are bare piece tests (no Main, so no
    pack or add-on reaches them); render_sync_check --run starts the client as shipped (tools/test_profile.py)."""
    try:
        sys.path.insert(0, str(REPO / "tools"))
        import test_profile
        line = test_profile.resolve(repo=REPO, env=CHILD_ENV)["line"]
    except Exception as e:  # never stops a check run
        line = f"profile: unknown ({e})"
    return f"Godot tests: bare piece tests; client runs (render_sync_check --run): {line}"


## Every Godot test runs at Geometry detail Full (Settings > Graphics, read by the resting inserter arms, contact rims
## and belt items) unless its entry sets its own, so a result never depends on the PC's settings file.
PINNED_GODOT_ARGS = ("--geometry-detail=full",)


def godot_time_limit(serial: bool) -> tuple[str, ...]:
    """The scene's own watchdog (test_watchdog.gd, 300 s) moved out of the way of a check that is, or may yet be, slowed:
    run_child's limit ends it then. A timing check beside no window test is never slowed."""
    if BESIDE["on"]:
        return (f"--time-limit={GODOT_LIMIT * 2}",)
    if not serial and PACER.pace() is not None:
        return (f"--time-limit={GODOT_LIMIT * check_pace.GENTLE_LIMITS}",)
    return ()


def pin_godot_args(args: list[str], more: tuple[str, ...] = ()) -> list[str]:
    """A Godot test's arguments with PINNED_GODOT_ARGS and `more` among its user arguments (after `--`), each unless set."""
    out = list(args)
    for pinned in (*PINNED_GODOT_ARGS, *more):
        key = pinned.split("=", 1)[0] + "="
        if any(a.startswith(key) for a in out):
            continue
        if "--" not in out:
            out.append("--")
        out.append(pinned)
    return out


# A shader that doesn't compile or a resource that doesn't load leaves Godot's exit code 0: the line fails the test.
ENGINE_ERRORS = ("SHADER ERROR", "ERROR: Failed loading", "ERROR: Failed to load")
# The tests that break a shader on purpose: the test's file in its command -> (the line it prints, how often at most).
BROKEN_ON_PURPOSE = "SHADER ERROR: Invalid arguments to operator '+': 'float, void'."
EXPECTED_ERRORS = {
    "ui_test.tscn": (BROKEN_ON_PURPOSE, 1),  # ui_area_combat_debug.gd: a broken copy of update_flash.gdshader
    "inserter_events_test.gd": (BROKEN_ON_PURPOSE, 1),  # a broken copy of the model shader with the burner's heat
}


def engine_errors(command: list, output: str) -> list[str]:
    """The shader and loading errors in a test's output that it isn't named to print (EXPECTED_ERRORS)."""
    allowed = {line: n for name, (line, n) in EXPECTED_ERRORS.items() if any(str(a).endswith(name) for a in command)}
    bad = []
    for line in (l.strip() for l in output.splitlines()):
        if line.startswith(ENGINE_ERRORS):
            if allowed.get(line, 0) > 0:
                allowed[line] -= 1
            else:
                bad.append(line)
    return bad


# What names a failing case: "FAIL ..." and "SCRIPT ERROR", also indented (the launcher's own list of its tests), unittest's
# "ERROR: test_x (...)" and the exception that ended one. (Not every "ERROR:": Godot says that by the thousand.)
WHY_FAILED = re.compile(r"\s*(FAIL|SCRIPT ERROR)|ERROR: \w+ \(|[\w.]*(Error|Exception): ")


def why_failed(output: str) -> list[str]:
    lines = output.splitlines()
    return [l for l in lines if WHY_FAILED.match(l)][:40] or lines[-15:]


def run_once(check: Check, godot: str | None, logs: pathlib.Path | None = None, marks: dict | None = None) -> tuple[bool, str, str]:
    """(passed, why not, the whole output). `marks` as run_child has it."""
    command = check.command
    if check.godot:
        if godot is None:
            return False, GODOT_MISSING, ""
        command = [godot, "--headless", "--audio-driver", "Dummy", "--path", str(REPO / "client"),
                   *godot_log(check.name, logs), *pin_godot_args(command, godot_time_limit(check.serial))]
    limit = GODOT_LIMIT if check.godot else 600
    try:
        done = run_child(command, limit, serial=check.serial, marks=marks)
    except subprocess.TimeoutExpired as e:
        partial = e.stdout.decode("utf-8", "replace") if isinstance(e.stdout, bytes) else (e.stdout or "")
        return False, f"timed out after {e.timeout} s", partial
    output = done.stdout + done.stderr
    if done.returncode == test_telemetry.EXIT_LOCKED:
        raise NotRunHere(parts_not_run(output) or f"exit code {done.returncode}: the check says it could not run")
    if done.returncode != 0:
        return False, "\n".join(why_failed(output)), output
    if check.godot and "SCRIPT ERROR" in output:
        return False, "\n".join(l for l in output.splitlines() if "SCRIPT ERROR" in l)[:2000], output
    if check.godot and (bad := engine_errors(check.command, output)):
        return False, "\n".join(bad)[:2000], output
    return True, "", output


class NotRunHere(Exception):
    """A check ended with exit code 75: it did not run (too little memory, the tests locked, ...). Neither passed nor failed."""


NOT_RUN_HERE: dict[str, str] = {}  # check name -> why


def parts_not_run(output: str) -> str:
    """The lines in which a check that passed says what it left out ("NOT RUN: the real files, no Factorio install"): its PASS
    doesn't cover that, so a run names it."""
    return "\n".join(l.strip() for l in output.splitlines() if l.startswith("NOT RUN"))


def log_result(check: Check, seconds: float, result: str, base: str, attempts: int, gentle: bool = False) -> None:
    path = main_checkout() / "art-src" / "check-log.jsonl"
    entry = {"at": time.strftime("%Y-%m-%dT%H:%M:%S"), "branch": git("rev-parse", "--abbrev-ref", "HEAD"), "base": base[:12],
             "check": check.name, "seconds": round(seconds, 1), "result": result, "attempts": attempts}
    if gentle:
        entry["gentle"] = True
    with _IO_LOCK:
        path.parent.mkdir(exist_ok=True)
        with path.open("a", encoding="utf-8") as f:
            f.write(json.dumps(entry) + "\n")


def first_line(why: str) -> str:
    return next((l.strip() for l in why.splitlines() if l.strip()), "")[:300]


def report_all(which: str, results: list, seconds: float, skipped: list[str] = ()) -> None:
    """--all's table: on the console, and on GitHub Actions in the job's summary and as annotations. `skipped`: skipped_checks()."""
    failed = [r for r in results if r[1] != "passed"]
    width = max((len(c.name) for c, *_ in results), default=10)
    print(f"\n{'check':<{width}}  result  seconds")
    for check, result, secs, why in results:
        print(f"{check.name:<{width}}  {result:6}  {secs:7.1f}" + (f"  {first_line(why)}" if why or result != "passed" else ""))
    partly = [c.name for c, result, _, why in results if result == "passed" and why]
    headline = (f"{len(results) - len(failed)} of {len(results)} passed in {seconds:.0f} s"
                + (f", {len(skipped)} skipped" if skipped else "")
                + (": failed " + ", ".join(c.name for c, *_ in failed) if failed else "")
                + (f"; partly NOT RUN: {', '.join(partly)}" if partly else "")
                + (f"; NOT RUN: {', '.join(NOT_RUN_HERE)}" if NOT_RUN_HERE else ""))
    for why in skipped:
        print(why)
    print(headline)
    if os.environ.get("GITHUB_ACTIONS"):
        for check, result, _, why in failed:
            # One line each: GitHub lists these on the run's page with the check's name.
            print(f"::error title={check.name} {result}::{first_line(why) or result}")
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as f:
            f.write(f"### check.py --all {which}: {headline}\n\n| check | result | seconds | first failure |\n|---|---|---|---|\n")
            for check, result, secs, why in results:
                cell = first_line(why).replace("|", "\\|")
                f.write(f"| {check.name} | {result} | {secs:.1f} | {cell} |\n")
            f.write("\n" + "".join(f"- {why}\n" for why in skipped) + "\n")


def _ensure_godot_import(checks: list[Check], godot: str | None, logs: pathlib.Path | None = None) -> None:
    if any(c.godot for c in checks):
        if not godot:
            print(GODOT_MISSING, flush=True)
        else:
            version = godot_version(godot)
            print(f"Godot: {godot} ({version or 'version unknown'})", flush=True)
            if version and not is_godot_series(version):
                print(f"warning: $GODOT is {version}; Zenith runs on Godot {GODOT_SERIES} only", flush=True)
    if any(c.godot for c in checks) and godot and not (REPO / "client" / ".godot").exists():
        print("first Godot run in this checkout: importing", flush=True)
        command = [godot, "--headless", "--audio-driver", "Dummy", "--path", str(REPO / "client"), *godot_log("import", logs), "--import"]
        try:
            with PACER.slot():
                if BESIDE["on"]:
                    subprocess.run(command, capture_output=True, timeout=900)
                else:
                    run_child(command, 900, env=dict(os.environ))
        except check_pace.Blocked:
            sys.exit(test_telemetry.EXIT_LOCKED)


def _start_check_telemetry(suite: str, suite_key: str, checks: list[Check]):
    try:
        return test_telemetry.start_telemetry(
            suite,
            suite_key,
            checks=[c.name for c in checks],
            repo=REPO,
            execution="headless",
            profile=os.environ.get("ZENITH_TEST_PROFILE", "shipped"),
        )
    except Exception:
        return None


def _finish_telemetry(telemetry, passed: int, failed: int, not_run: int) -> None:
    if telemetry is None:
        return
    try:
        status = "FAIL" if failed else "BLOCKED" if not_run else "PASS"
        telemetry.finish(ok=status == "PASS", status=status, passed=passed, failed=failed, skipped=not_run)
    except Exception:
        pass


def _exit_code(passed: int, failed: int, not_run: int) -> int:
    """The run's exit code; says so when the owner's lock kept checks from running."""
    if not_run:
        why = "not run here: " + ", ".join(NOT_RUN_HERE) if NOT_RUN_HERE else "locked"
        print(f"{passed} passed, " + (f"{failed} failed, " if failed else "") + f"{not_run} NOT RUN ({why})", flush=True)
    return 1 if failed else 0 if not not_run else 2 if passed else test_telemetry.EXIT_LOCKED


def _run_one_with_policy(*args, **kwargs) -> tuple[Check, str, float, str] | None:
    """_run_one() when the run's pace allows it; None when the owner locked the tests before it could start, or
    --stop-on-fail stopped the run."""
    try:
        with PACER.slot():
            return None if STOP.by else _run_one(*args, **kwargs)
    except (check_pace.Blocked, check_pace.Stopped):
        return None


def _run_one(
    check: Check,
    godot: str | None,
    logs: pathlib.Path | None,
    base: str,
    retry_flaky: bool,
    save_logs: bool,
    telemetry=None,
) -> tuple[Check, str, float, str] | None:
    marks = {"gentle": not check.serial and PACER.gentle(PACER.pace())}
    if telemetry is not None:
        try:
            if marks["gentle"]:
                telemetry.mark_gentle()
            telemetry.set_current(check.name)
        except Exception:
            pass
    start = time.monotonic()
    attempts = 1
    try:
        passed, why, output = run_once(check, godot, logs, marks)
        if not passed and retry_flaky and check.rerun:
            if STOP.by:
                STOP.notes[check.name] = "failed once, not run again"
                return None
            if not PACER.stopped:
                with _IO_LOCK:
                    print(f"{check.name}: failed, running it once more\n{why}", flush=True)
                attempts = 2
                try:
                    passed, why, output = run_once(check, godot, logs, marks)
                except NotRunHere as e:  # it did run once, and failed: that stands
                    why += f"\nthe second try was NOT RUN: {e}"
    except Ended:
        STOP.notes[check.name] = "ended while running" + (", after failing once" if attempts == 2 else "")
        return None
    except NotRunHere as e:
        secs = time.monotonic() - start
        NOT_RUN_HERE[check.name] = STOP.notes[check.name] = str(e)
        log_result(check, secs, "not run", base, attempts, marks["gentle"])
        _say(f"NOT RUN {secs:7.1f}s  {check.name}\n        {e}")
        return None
    if passed:
        why = parts_not_run(output)
    secs = time.monotonic() - start
    result = "failed" if not passed else "flaky" if attempts == 2 else "passed"
    if save_logs and logs is not None:
        (logs / (check.name.replace(" ", "_").replace("/", "_") + ".log")).write_text(output, encoding="utf-8")
    log_result(check, secs, result, base, attempts, marks["gentle"])
    if telemetry is not None:
        try:
            if marks["gentle"]:
                telemetry.mark_gentle()
            telemetry.mark_done(check.name)
        except Exception:
            pass
    with _IO_LOCK:
        print(f"{result:7} {secs:7.1f}s  {check.name}", flush=True)
        if passed and why:
            print("        " + why.replace("\n", "\n        ")[:3000], flush=True)
        elif not passed and save_logs:
            print("        " + why.replace("\n", "\n        ")[:3000], flush=True)
        elif not passed:
            print(why, flush=True)
    if result == "failed":
        STOP.fail(check.name)  # (still in its slot: nothing else starts first)
    return (check, result, secs, why)


def _run_checks_batch(
    checks: list[Check],
    godot: str | None,
    logs: pathlib.Path | None,
    base: str,
    *,
    retry_flaky: bool,
    save_logs: bool,
    jobs: int,
    telemetry=None,
    first: frozenset | set = frozenset(),
) -> list[tuple[Check, str, float, str]]:
    """The checks' results, in their order. Fewer than `checks` only when the owner locked the tests on the way or
    --stop-on-fail stopped the run. `first`: the names to start with (they failed last time)."""
    by_name: dict[str, tuple[Check, str, float, str]] = {}

    def in_turn(some: list[Check]) -> None:
        for c in some:
            res = _run_one_with_policy(c, godot, logs, base, retry_flaky, save_logs, telemetry=telemetry)
            if res is not None:
                by_name[res[0].name] = res

    if jobs <= 1 or len(checks) <= 1:
        in_turn(sorted(checks, key=lambda c: c.name not in first))
        return [by_name[c.name] for c in checks if c.name in by_name]
    # (failed last time first, then the long ones, not alone at the end)
    parallel = sorted((c for c in checks if not c.serial), key=lambda c: (c.name not in first, not c.slow))
    serial = [c for c in checks if c.serial]
    if parallel:
        print(f"running {len(parallel)} parallel-safe check(s) (jobs={jobs}), then {len(serial)} serial check(s) (timing/state-isolated)",
              flush=True)
    else:
        print(f"running {len(serial)} serial check(s) sequentially (timing/state-isolated)", flush=True)
    in_turn([c for c in serial if c.name in first])
    if parallel:
        with concurrent.futures.ThreadPoolExecutor(max_workers=min(jobs, len(parallel))) as pool:
            left = {pool.submit(_run_one_with_policy, c, godot, logs, base, retry_flaky, save_logs, telemetry) for c in parallel}
            try:
                while left:  # (with a time limit: on Windows Ctrl+C can't end a wait without one)
                    done, left = concurrent.futures.wait(left, 0.5, concurrent.futures.FIRST_COMPLETED)
                    for fut in done:
                        res = fut.result()
                        if res is not None:
                            by_name[res[0].name] = res
            except BaseException:  # Ctrl+C: nothing more starts
                STOP.end_all()
                PACER.stop()
                pool.shutdown(wait=False, cancel_futures=True)
                raise
    in_turn([c for c in serial if c.name not in first])
    return [by_name[c.name] for c in checks if c.name in by_name]


def run_all(
    which: str,
    logs: pathlib.Path,
    *,
    jobs: int = 1,
    fast: bool = False,
    bridge_only: str | None = None,
) -> int:
    checks = all_checks(which)
    notes: list[str] = []
    _apply_bridge_only(checks, bridge_only)
    if fast:
        checks = _apply_fast(checks, notes)
    checks = bridge_shards(checks, jobs)
    skipped = skipped_checks(which)
    godot = godot_path()
    _ensure_godot_import(checks, godot, logs)
    logs.mkdir(parents=True, exist_ok=True)
    print(f"{len(checks)} checks; each one's whole output in {logs}", flush=True)
    for note in notes + skipped:
        print("note: " + note, flush=True)
    if any(c.godot or "render_sync_check" in c.name for c in checks):
        print(profile_note(), flush=True)
    suite = f"check.py --all {which}" + (" --fast" if fast else "")
    suite_key = f"check:all:{which}" + (":fast" if fast else "")
    telemetry = _start_check_telemetry(suite, suite_key, checks)
    total = time.monotonic()
    passed_n = not_run = 0
    failed_n = len(checks)
    try:
        results = _run_checks_batch(
            checks, godot, logs, "all-" + which, retry_flaky=False, save_logs=True, jobs=jobs, telemetry=telemetry,
            first=last_failed(),
        )
        report_all(which, results, time.monotonic() - total, skipped)
        keep_failed(results)
        failed_n = sum(1 for r in results if r[1] != "passed")
        passed_n, not_run = len(results) - failed_n, len(checks) - len(results)
        if STOP.by:
            say_not_run(checks, results)
            return 1
        return _exit_code(passed_n, failed_n, not_run)
    finally:
        _finish_telemetry(telemetry, passed_n, failed_n, not_run)


def _format_check_label(c: Check) -> str:
    tags = []
    if c.slow:
        tags.append("slow")
    if c.serial:
        tags.append("serial")
    return f"  {c.name}" + (f"  [{','.join(tags)}]" if tags else "")


def main() -> int:
    global PACER, STOP
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--base", help="commit to compare with (default: where this branch left main)")
    ap.add_argument("--ui", metavar="SECTIONS", help="sections of the UI test, comma separated")
    ap.add_argument("--done", action="store_true", help="the change is finished: the slower checks for it too")
    ap.add_argument("--area", "--system", dest="area", metavar="AREAS",
                    help="run checks for comma-separated system areas (see --list-areas)")
    ap.add_argument("--list-areas", action="store_true", help="list all system areas and check counts")
    ap.add_argument("--name", metavar="NAMES", help="run checks matching comma-separated names or globs")
    ap.add_argument("--fast", action="store_true", help="skip slow checks (>45s) during fast iteration")
    ap.add_argument("--downstream", "--impact", dest="downstream", action="store_true",
                    help="also run downstream consumer checks for modified core files")
    ap.add_argument("--bridge-only", metavar="SLICES",
                    help="pass --only SLICES to test_bridge (marks it fast for targeted bridge checks)")
    ap.add_argument("-j", "--jobs", default="1",
                    help="parallel workers for parallel-safe checks (integer >= 1 or 'auto'; serial checks always run sequentially)")
    ap.add_argument("--list", action="store_true", help="say what would run, run nothing")
    stopping = ap.add_mutually_exclusive_group()
    stopping.add_argument("--stop-on-fail", action="store_true",
                          help="stop at the first failure (the default but for --done and --all)")
    stopping.add_argument("--keep-going", action="store_true", help="run every check even after a failure")
    ap.add_argument("--all", nargs="?", const="fast", choices=["fast", "godot", "both"],
                    help="every suite of that kind, whatever changed, each run once, then a table")
    ap.add_argument("--logs", type=pathlib.Path, help="with --all: where each check's whole output goes")
    ap.add_argument("--no-factorio", action="store_true",
                    help="run the tests as CI's runners see this PC: no Factorio install, Steam library or "
                         "Factorio folders found (ZENITH_NO_FACTORIO=1) and a fresh home/APPDATA for each run")
    ap.add_argument("--beside-window", action="store_true",
                    help="run gently beside a belt window test: idle priority, last cores only, limits doubled")
    ap.add_argument("--no-beside", action="store_true", help="never switch to --beside-window by itself")
    ap.add_argument("--beside-cores", type=int, default=0, metavar="N",
                    help="with --beside-window: how many of the last logical cores to use (default a quarter)")
    ap.add_argument("--full-speed", action="store_true",
                    help="don't slow down or wait for the owner's Agent Board (only when the owner asked for it)")
    args = ap.parse_args()
    if args.list_areas:
        print_areas()
        return 0
    if not args.list:
        test_telemetry.refuse_if_locked()
        CHILD_ENV[test_telemetry.RUN_ENV] = os.environ[test_telemetry.RUN_ENV]  # (made before the mark)
    jobs = parse_jobs(args.jobs)
    if args.beside_window or (not args.no_beside and window_lock_held(main_checkout())):
        set_beside(args.beside_cores)
        jobs = 1
        print(f"beside a window test: idle priority, last {BESIDE['cores']} of {os.cpu_count()} cores, "
              "one check at a time, time limits doubled", flush=True)
    if args.full_speed:
        os.environ[test_telemetry.PACE_ENV] = CHILD_ENV[test_telemetry.PACE_ENV] = "own"
    # Not with --beside-window, and not inside a test that sets its own pace (a speed tool's, a perf job of the board). A run
    # beside a window test by itself (nobody chose it) still waits for measurements.
    own_pace = os.environ.get(test_telemetry.PACE_ENV) == "own" or bool(os.environ.get(test_telemetry.TURN_ENV))
    PACER = check_pace.Pacer(jobs, on=not (args.list or args.beside_window or own_pace), full_speed=args.full_speed,
                             beside=BESIDE["on"], say=_say)
    STOP = StopOnFail(stops_on_fail(args))
    NOT_RUN_HERE.clear()
    if args.no_factorio:
        no_factorio_env(args.logs or main_checkout() / "art-src" / "check-logs")

    if args.all:
        if args.list:
            checks = all_checks(args.all)
            notes = skipped_checks(args.all)
            _apply_bridge_only(checks, args.bridge_only)
            if args.fast:
                checks = _apply_fast(checks, notes)
            for c in bridge_shards(checks, jobs):
                print(_format_check_label(c))
            for note in notes:
                print("note: " + note)
            return 0
        return run_all(args.all, args.logs or main_checkout() / "art-src" / "check-logs",
                       jobs=jobs, fast=args.fast, bridge_only=args.bridge_only)

    base = args.base or default_base()
    if args.area:
        checks, notes = select_by_area(args.area, fast=args.fast, bridge_only=args.bridge_only)
        print(f"area {args.area}; {len(checks)} checks")
    elif args.name:
        checks, notes = select_by_name(args.name, fast=args.fast, bridge_only=args.bridge_only)
        print(f"name {args.name}; {len(checks)} checks")
    else:
        files = changed_files(base)
        checks, notes = plan(files, args.ui, args.done, downstream=args.downstream,
                             fast=args.fast, bridge_only=args.bridge_only, base=base, jobs=jobs)
        print(f"{len(files)} files changed against {base[:12]}; {len(checks)} checks")
    checks = bridge_shards(checks, jobs)

    if args.list:
        for c in checks:
            print(_format_check_label(c))
    for note in notes:
        print("note: " + note)
    if args.list or not checks:
        return 0

    godot = godot_path()
    _ensure_godot_import(checks, godot)

    if any(c.godot or "render_sync_check" in c.name for c in checks):
        print(profile_note())
    if args.area:
        suite, suite_key = f"check.py --area {args.area}", f"check:area:{args.area}"
    elif args.name:
        suite, suite_key = f"check.py --name {args.name}", f"check:name:{args.name}"
    elif args.ui:
        suite, suite_key = f"check.py --ui {args.ui}", "check:ui"
    elif args.done:
        suite, suite_key = "check.py --done", "check:done"
    elif args.fast:
        suite, suite_key = "check.py --fast", "check:fast"
    else:
        suite, suite_key = "check.py", "check:changed"
    telemetry = _start_check_telemetry(suite, suite_key, checks)
    total = time.monotonic()
    failed = 1
    passed_n = not_run = 0
    try:
        results = _run_checks_batch(checks, godot, None, base, retry_flaky=True, save_logs=False, jobs=jobs, telemetry=telemetry,
                                    first=last_failed())
        keep_failed(results)
        failed = sum(1 for _c, res, _s, _w in results if res == "failed")
        passed_n, not_run = len(results) - failed, len(checks) - len(results)
        partly = [c.name for c, res, _s, why in results if res != "failed" and why]
        print(f"{passed_n} of {len(checks)} passed in {time.monotonic() - total:.1f}s" + (f"; partly NOT RUN: {', '.join(partly)}" if partly else ""))
        if STOP.by:
            say_not_run(checks, results)
            return 1
        return _exit_code(passed_n, failed, not_run)
    finally:
        _finish_telemetry(telemetry, passed_n, failed, not_run)


if __name__ == "__main__":
    sys.exit(main())
