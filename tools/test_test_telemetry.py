#!/usr/bin/env python3
"""Unit tests for tools/test_telemetry.py and runner wiring."""

from __future__ import annotations

import concurrent.futures
import contextlib
from datetime import datetime, timezone
import io
import json
import os
import pathlib
import socket
import subprocess
import sys
import tempfile
import threading
import time
from unittest import mock

TOOLS = pathlib.Path(__file__).resolve().parent
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

import test_telemetry as tt  # noqa: E402
from fake_board import FakeBoard  # noqa: E402

FAILS: list[str] = []


def check(cond: bool, msg: str) -> None:
    if not cond:
        FAILS.append(msg)
        print(f"FAIL: {msg}")


def test_lifecycle_and_schema() -> None:
    with tempfile.TemporaryDirectory() as td:
        base = pathlib.Path(td)
        tel = tt.TestTelemetry(
            "check.py --done",
            "check:done",
            checks=["ui_test", "model_load_test", "gdparse"],
            base_dir=base,
            cwd="/fake/cwd",
            branch="main",
            session_id="sess-42",
            pid=12345,
        )
        tel.start()
        active = base / "active-tests" / "12345.json"
        check(active.is_file(), "active-tests/<pid>.json created on start")
        data = json.loads(active.read_text(encoding="utf-8"))
        expected_keys = {
            "pid", "suite", "suite_key", "current", "done", "total",
            "remaining_checks", "started_at", "updated_at", "cwd", "branch", "session_id",
        }
        check(expected_keys <= set(data.keys()), f"schema keys present: {sorted(data.keys())}")
        check(data["pid"] == 12345, "pid matches")
        check(data["suite"] == "check.py --done", "suite matches")
        check(data["suite_key"] == "check:done", "suite_key matches")
        check(data["done"] == 0 and data["total"] == 3, "initial done/total")
        check(data["remaining_checks"] == ["ui_test", "model_load_test", "gdparse"], "initial remaining_checks")
        check(data["branch"] == "main" and data["session_id"] == "sess-42", "branch & session_id")

        tel.set_current("ui_test")
        tel.mark_done("ui_test")
        data2 = json.loads(active.read_text(encoding="utf-8"))
        check(data2["done"] == 1, "done incremented to 1")
        check(data2["remaining_checks"] == ["model_load_test", "gdparse"], "ui_test removed from remaining")
        check(data2["current"] == "model_load_test", "current advances to next remaining")

        tel.mark_done("model_load_test")
        tel.mark_done("gdparse")
        tel.finish(ok=True)
        # Second finish() is idempotent and must not append a duplicate line
        tel.finish(ok=False)

        check(not active.exists(), "active file removed on finish")
        tmps = list((base / "active-tests").glob("*.tmp"))
        check(not tmps, f"no leftover temp files: {tmps}")

        hist = base / "test-history.jsonl"
        check(hist.is_file(), "test-history.jsonl created")
        lines = [ln for ln in hist.read_text(encoding="utf-8").splitlines() if ln.strip()]
        check(len(lines) == 1, f"exactly 1 history line written, got {len(lines)}")
        row = json.loads(lines[0])
        hist_keys = {"at", "suite_key", "suite", "seconds", "ok", "done", "total", "branch", "commit", "dirty", "status"}
        check(hist_keys <= set(row.keys()), f"history keys present: {sorted(row.keys())}")
        check("passed" not in row and "failed" not in row, f"counts not fabricated when omitted: {row}")
        check(row["ok"] is True and row["status"] == "PASS" and row["done"] == 3 and row["total"] == 3, "history ok/status/done/total")
        check(row["suite_key"] == "check:done" and row["branch"] == "main", "history suite_key/branch")


def test_parallel_thread_safety() -> None:
    with tempfile.TemporaryDirectory() as td:
        base = pathlib.Path(td)
        names = [f"chk_{i}" for i in range(20)]
        tel = tt.TestTelemetry("check.py --fast", "check:fast", checks=names, base_dir=base, pid=22222).start()

        def worker(n: str) -> None:
            tel.set_current(n)
            tel.mark_done(n)

        with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
            list(pool.map(worker, names))

        active = base / "active-tests" / "22222.json"
        data = json.loads(active.read_text(encoding="utf-8"))
        check(data["done"] == 20 and data["total"] == 20, f"parallel done/total: {data['done']}/{data['total']}")
        check(data["remaining_checks"] == [], f"parallel remaining empty: {data['remaining_checks']}")
        tel.finish(ok=False)
        row = json.loads((base / "test-history.jsonl").read_text(encoding="utf-8").strip())
        check(row["ok"] is False and row["status"] == "FAIL" and row["done"] == 20 and row["total"] == 20,
              f"done==total with ok=False is still FAIL: {row}")


def test_atexit_cleanup_subprocess() -> None:
    with tempfile.TemporaryDirectory() as td:
        base = pathlib.Path(td)
        code = (
            "import pathlib, sys\n"
            f"sys.path.insert(0, {str(TOOLS)!r})\n"
            "import test_telemetry as tt\n"
            f"t = tt.TestTelemetry('sub', 'sub:test', checks=['a'], base_dir=pathlib.Path({str(base)!r})).start()\n"
            "assert t.active_path.is_file()\n"
        )
        res = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True, timeout=15)
        check(res.returncode == 0, f"atexit child exited cleanly: {res.stderr}")
        leftovers = list((base / "active-tests").glob("*.json"))
        check(not leftovers, f"atexit removed active file, leftovers={leftovers}")
        check(not (base / "test-history.jsonl").exists(), "atexit cleanup did not append bogus history line")


def test_non_fatal_and_env_disable() -> None:
    with tempfile.TemporaryDirectory() as td:
        blocker = pathlib.Path(td) / "not-a-dir"
        blocker.write_text("file", encoding="utf-8")
        # Blocking path cannot create active-tests/ directory; must not raise
        tel = tt.TestTelemetry("bad", "bad:disk", checks=["x"], base_dir=blocker, pid=33333)
        tel.start()
        tel.set_current("x")
        tel.mark_done("x")
        tel.finish(ok=True)
        check(True, "unwritable base_dir is non-fatal")

    old = os.environ.get("ZENITH_TEST_TELEMETRY_DIR")
    try:
        os.environ["ZENITH_TEST_TELEMETRY_DIR"] = "off"
        t_off = tt.TestTelemetry("disabled", "off:test", checks=["a"]).start()
        check(t_off.active_path is None, "ZENITH_TEST_TELEMETRY_DIR=off disables active_path")
        t_off.finish(ok=True)
    finally:
        if old is None:
            os.environ.pop("ZENITH_TEST_TELEMETRY_DIR", None)
        else:
            os.environ["ZENITH_TEST_TELEMETRY_DIR"] = old


def test_main_checkout_and_runner_helpers() -> None:
    mc = tt.main_checkout()
    check((mc / ".git").exists(), f"main_checkout() points to git root: {mc}")

    import argparse
    import belt_truth_run as btr

    with tempfile.TemporaryDirectory() as td:
        old = os.environ.get("ZENITH_TEST_TELEMETRY_DIR")
        os.environ["ZENITH_TEST_TELEMETRY_DIR"] = td
        try:
            a_fx = argparse.Namespace(fixture="bus-stand-v2", save="", stations="A,W", compare=None, repeat=1)
            t1 = btr._bt_telemetry_start(a_fx)
            check(t1 is not None and t1.suite_key == "belt_truth:fixture:bus-stand-v2",
                  f"belt_truth fixture key: {t1.suite_key if t1 else None}")
            if t1:
                t1.finish(ok=True)

            a_sv = argparse.Namespace(fixture="", save="my_save.zip", stations="", compare=None, repeat=1)
            t2 = btr._bt_telemetry_start(a_sv)
            check(t2 is not None and t2.suite_key == "belt_truth:save",
                  f"belt_truth save key: {t2.suite_key if t2 else None}")
            if t2:
                t2.finish(ok=True)

            a_tr = argparse.Namespace(fixture="", save="", stations="A,W,L", compare=None, repeat=1)
            t3 = btr._bt_telemetry_start(a_tr)
            check(t3 is not None and t3.suite_key == "belt_truth:track",
                  f"belt_truth track key: {t3.suite_key if t3 else None}")
            btr._bt_telemetry_step("start", "station:A")
            btr._bt_telemetry_step("done", "station:A")
            if t3:
                check(t3.done == 1 and t3.current == "station:W", f"station progress: done={t3.done} cur={t3.current}")
                t3.finish(ok=True)
            btr._TELEMETRY[0] = None
        finally:
            if old is None:
                os.environ.pop("ZENITH_TEST_TELEMETRY_DIR", None)
            else:
                os.environ["ZENITH_TEST_TELEMETRY_DIR"] = old


def test_revision_provenance_and_metrics_isolation() -> None:
    # Worktree-aware provenance + dirty detection + mid-suite revision change detection.
    with tempfile.TemporaryDirectory() as td:
        repo = pathlib.Path(td) / "repo"
        repo.mkdir()
        subprocess.run(["git", "-C", str(repo), "init", "-b", "feat/prov-test"], check=True, capture_output=True)
        subprocess.run(["git", "-C", str(repo), "config", "user.name", "Test"], check=True, capture_output=True)
        subprocess.run(["git", "-C", str(repo), "config", "user.email", "test@example.invalid"], check=True, capture_output=True)
        (repo / "a.txt").write_text("v1\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(repo), "add", "a.txt"], check=True, capture_output=True)
        subprocess.run(["git", "-C", str(repo), "commit", "-m", "c1"], check=True, capture_output=True)
        c1 = subprocess.check_output(["git", "-C", str(repo), "rev-parse", "--short=9", "HEAD"], text=True).strip()

        prov_clean = tt.git_provenance(repo)
        check(prov_clean["branch"] == "feat/prov-test" and prov_clean["commit"] == c1 and prov_clean["dirty"] is False,
              f"clean repo provenance: {prov_clean}")

        base = pathlib.Path(td) / "tel"
        tel = tt.TestTelemetry("suite", "suite:prov", checks=["c1"], base_dir=base, cwd=str(repo), pid=44444).start()
        check(tel.branch == "feat/prov-test" and tel.commit == c1 and tel.dirty is False, "telemetry uses cwd repo")

        # Mutate repo mid-suite and commit a second revision.
        (repo / "a.txt").write_text("v2\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(repo), "add", "a.txt"], check=True, capture_output=True)
        subprocess.run(["git", "-C", str(repo), "commit", "-m", "c2"], check=True, capture_output=True)
        c2 = subprocess.check_output(["git", "-C", str(repo), "rev-parse", "--short=9", "HEAD"], text=True).strip()
        tel.mark_done("c1")
        tel.finish(ok=True, passed=1, failed=0, skipped=0, profile="shipped", execution="headless")
        row = json.loads((base / "test-history.jsonl").read_text(encoding="utf-8").strip())
        check(row["commit"] == c1 and row.get("revision_changed") is True and row.get("commit_end") == c2,
              f"mid-suite revision change detected: {row}")
        check(row["passed"] == 1 and row["failed"] == 0 and row["profile"] == "shipped" and row["execution"] == "headless",
              f"explicit counts and env saved: {row}")

        # Dirty detection + graceful fallback when git unavailable.
        (repo / "dirty.txt").write_text("untracked\n", encoding="utf-8")
        check(tt.git_provenance(repo)["dirty"] is True, "dirty state detected")
        nongit = pathlib.Path(td) / "notgit"
        nongit.mkdir()
        check(tt.git_provenance(nongit) == {"commit": "", "dirty": None, "branch": ""}, "graceful fallback on non-git dir")

        # record_metrics respects ZENITH_TEST_TELEMETRY_DIR, sanitizes user paths, rejects INVALID valid=True, and handles concurrency.
        old_env = os.environ.get("ZENITH_TEST_TELEMETRY_DIR")
        os.environ["ZENITH_TEST_TELEMETRY_DIR"] = str(base)
        try:
            sample_user = "alice"
            sample_home_path = "walk " + "C:" + "\\Users\\" + sample_user + "\\private\\run1"
            n_bad = tt.record_metrics(
                "walk_bench.fast",
                {"frame_p99_ms": 12.0, "bad_nan": float("nan"), "bad_bool": True},
                valid=True,
                status="INVALID",
                how=sample_home_path,
                env={"server": "mock", "execution": "headless"},
                qualifies_production=True,
            )
            check(n_bad == 1, f"only finite non-bool metric written: {n_bad}")
            m_lines = (base / "metrics.jsonl").read_text(encoding="utf-8").splitlines()
            m_rec = json.loads(m_lines[-1])
            check(m_rec["valid"] is False and m_rec["qualifies_production"] is False and m_rec["status"] == "INVALID",
                  f"INVALID status forces valid=False and qualifies_production=False: {m_rec}")
            check(sample_user not in m_rec["how"], f"private user path sanitized: {m_rec['how']}")
            check(m_rec["env"]["server"] == "mock" and m_rec["env"]["execution"] == "headless", f"env preserved: {m_rec}")

            def append_worker(idx: int) -> int:
                return tt.record_metrics("conc", {"val": float(idx)}, base_dir=base, at=f"2026-12-14T00:00:{idx:02d}Z")

            with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
                list(pool.map(append_worker, range(24)))
            all_lines = (base / "metrics.jsonl").read_text(encoding="utf-8").splitlines()
            parsed = [json.loads(x) for x in all_lines]
            check(len(parsed) == 25, f"all 25 concurrent JSONL lines valid JSON, got {len(parsed)}")
        finally:
            if old_env is None:
                os.environ.pop("ZENITH_TEST_TELEMETRY_DIR", None)
            else:
                os.environ["ZENITH_TEST_TELEMETRY_DIR"] = old_env

        # prune_stale_active removes dead PIDs only.
        dead = base / "active-tests" / "99999991.json"
        live = base / "active-tests" / f"{os.getpid()}.json"
        dead.parent.mkdir(parents=True, exist_ok=True)
        dead.write_text(json.dumps({"pid": 99999991}), encoding="utf-8")
        live.write_text(json.dumps({"pid": os.getpid()}), encoding="utf-8")
        pruned = tt.prune_stale_active(base, pid_check=lambda p: p == os.getpid())
        check(pruned == 1 and not dead.exists() and live.exists(), f"pruned stale active sidecar only: pruned={pruned}")


def _lock_file(root: pathlib.Path, text: str) -> pathlib.Path:
    path = root / "art-src" / "check-logs" / "TEST-LOCK.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


def test_owner_lock_file() -> None:
    now = tt._utc_now()
    with tempfile.TemporaryDirectory() as td:
        main_dir, wt = pathlib.Path(td).resolve() / "main", pathlib.Path(td).resolve() / "wt"
        git_dir = main_dir / ".git" / "worktrees" / "wt"
        git_dir.mkdir(parents=True)
        wt.mkdir()
        (git_dir / "commondir").write_text("../..\n", encoding="utf-8")
        (wt / ".git").write_text(f"gitdir: {git_dir.as_posix()}\n", encoding="utf-8")
        check(tt.test_lock(main_dir) is None and tt.test_lock(wt) is None, "no file is no lock")
        with mock.patch.dict(os.environ):
            os.environ.pop(tt.RUN_ENV, None)
            tt.refuse_if_locked(wt)  # returns
            check(os.environ.get(tt.RUN_ENV) == str(os.getpid()), "a run marks itself for what it starts")
            os.environ[tt.RUN_ENV] = "42"
            tt.refuse_if_locked(wt)
            check(os.environ[tt.RUN_ENV] == "42", "an outer runner's mark is kept")
        for text in ("", "{", "[]", "null", "true", '{"on": false}', '{"on": "yes"}', "{}"):
            _lock_file(main_dir, text)
            check(tt.test_lock(main_dir) is None, f"no lock from {text!r}")
        _lock_file(main_dir, json.dumps({"on": True, "pc": "x", "since": now, "reason": "playing\nnow"}))
        check((tt.test_lock(main_dir) or {}).get("pc") == "x", "lock read in the main checkout")
        check((tt.test_lock(wt) or {}).get("pc") == "x", "lock of the main checkout read from a worktree")
        out = io.StringIO()
        code = None
        with contextlib.redirect_stdout(out):
            try:
                tt.refuse_if_locked(wt)
            except SystemExit as e:
                code = e.code
        said = out.getvalue()
        check(code == 75, f"a lock ends the runner with 75: {code}")
        check(said.startswith("BLOCKED: tests are locked on this PC by the owner since ") and said.count("\n") == 1
              and "(playing now)" in said and str(main_dir) not in said
              and "Unlock on the Agent Board; if the board is gone, delete art-src/check-logs/TEST-LOCK.json" in said and said.endswith("say the tests were NOT RUN.\n"), f"one line: {said!r}")

    # The time is this PC's, with the day when it isn't today's; one that can't be read is left out.
    at = datetime(2020, 3, 4, 22, 55).astimezone()
    check(" since 4 Mar 10:55 pm." in tt.lock_message({"since": at.astimezone(timezone.utc).isoformat()}), "local time and day")
    today = datetime.now().replace(hour=0, minute=5).astimezone()
    check(" since 12:05 am." in tt.lock_message({"since": today.isoformat()}), "today's time without the day")
    for since in (None, "soon", 5):
        check("by the owner. Only the owner" in tt.lock_message({"since": since}), f"no time from {since!r}")
    check(tt._main_checkout_from_files(tt.REPO) == tt.main_checkout().resolve(), "the checkout found without git is git's")


def test_runners_refuse_under_lock() -> None:
    """Every runner as a program with a pretend lock (this PC's own lock file is never written)."""
    code = ("import runpy, sys; tools, tool = sys.argv[1:3]; sys.path.insert(0, tools); import test_telemetry as t; "
            "import rcon; rcon.run = lambda *a, **k: sys.exit('reached the game'); "  # (never a real game's console)
            "t.test_lock = lambda repo=None: {'on': True}; sys.modules['tools.test_telemetry'] = t; sys.argv = [tool] + sys.argv[3:]; "
            "import owner_game; owner_game.playing = lambda root=None: ''; "  # (a game the owner plays now ends the tools first)
            "sys.path.insert(0, tool.rpartition('/')[0]); runpy.run_path(tool, run_name='__main__')")

    def run(args: list[str]) -> tuple[list[str], subprocess.CompletedProcess]:
        cmd = [sys.executable, "-c", code, str(TOOLS), (TOOLS / args[0]).as_posix(), *args[1:]]
        return args, subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=120)

    refused = [["check.py", "--name", "test_check"], ["check.py", "--all", "both"], ["belt_truth.py"],
               ["belt_truth.py", "--fixture", "none-such"], ["belt_truth.py", "survey"], ["belt_sim_suite.py"],
               ["bench/walk_bench.py"], ["bench/walk_bench.py", "--mock"], ["live_check.py"], ["quit_soak.py", "--godot", "none-such"],
               ["belt_view_check.py"], ["belt_walk_check.py"], ["bench/compare_builds.py", "--before", "a", "--after", "b"],
               ["bench/soak/soak.py", "--out", "none-such"], ["formal/registry.py", "--run-all", "--check-drift"],
               ["busy_base.py"], ["busy_base.py", "--no-build"],
               ["busy_base.py", "--clear", "--measure", "none-such.json"]]
    allowed = [["check.py", "--base", "HEAD", "--name", "test_check", "--list"],  # (a checkout may have no main to compare with) ["check.py", "--list-areas"], ["belt_truth.py", "--fixtures"],
               ["formal/registry.py", "--check-drift"]]
    allowed += [[tool, "--help"] for tool in ("check.py", "belt_truth.py", "belt_sim_suite.py", "bench/walk_bench.py",
                                              "live_check.py", "quit_soak.py", "belt_view_check.py", "belt_walk_check.py",
                                              "bench/compare_builds.py", "bench/soak/soak.py", "formal/registry.py", "busy_base.py")]
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
        for args, res in pool.map(run, refused):
            check(res.returncode == 75 and res.stdout.startswith("BLOCKED: ") and res.stdout.count("\n") == 1,
                  f"{args} refuses first: {res.returncode} {res.stdout[-200:]!r} {res.stderr[-300:]!r}")
        for args, res in pool.map(run, allowed):
            check(res.returncode == 0 and "BLOCKED" not in res.stdout, f"{args} works: {res.returncode} {res.stderr[-300:]!r}")
    _args, res = run(["busy_base.py", "--clear"])
    check("reached the game" in res.stderr and "BLOCKED" not in res.stdout, f"busy_base --clear still tidies up: {res.stderr[-300:]!r}")


def test_run_mark_reaches_children() -> None:
    """check.py makes its children's environment at import, before the mark; Factorio gets run-server.ps1's own."""
    code = ("import sys; sys.path.insert(0, sys.argv[1]); import check, test_telemetry as t; t.test_lock = lambda repo=None: None\n"
            "sys.argv = ['check.py', '--name', 'no-such-check']\n"
            "try: check.main()\nexcept SystemExit: pass\nprint('MARK', check.CHILD_ENV.get(t.RUN_ENV))")
    env = {k: v for k, v in os.environ.items() if k != tt.RUN_ENV}
    for outer in ("", "42"):
        proc = subprocess.Popen([sys.executable, "-c", code, str(TOOLS)], stdout=subprocess.PIPE, text=True,
                                env=dict(env, **{tt.RUN_ENV: outer} if outer else {}))
        out = proc.communicate(timeout=60)[0]
        want = outer or "a pid"
        got = out.rpartition("MARK ")[2].strip()
        check(got == outer if outer else got.isdigit(), f"check.py's children get the mark ({want}): {out[-200:]!r}")
    script = (TOOLS.parent / "server" / "run-server.ps1").read_text(encoding="utf-8-sig")
    check("UseNewEnvironment" not in script, "run-server.ps1 passes its environment on to Factorio")


def _pace_file(root: pathlib.Path, **changes) -> None:
    said = {"v": 1, "gentle": False, "cores": 1, "hold": None, "port": 1, "pid": os.getpid(), "at": tt._utc_now(), **changes}
    path = root / tt.PACE_FILE
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(said), encoding="utf-8")


def _env_without_runs() -> dict:
    return {k: v for k, v in os.environ.items() if k not in (tt.RUN_ENV, tt.TURN_ENV, tt.PACE_ENV, tt.GENTLE_ENV)}


def _gone_pid() -> int:
    proc = subprocess.Popen([sys.executable, "-c", ""])
    proc.wait()
    return proc.pid


def test_pace_file() -> None:
    with tempfile.TemporaryDirectory() as td:
        root = pathlib.Path(td).resolve()
        check(tt.pace(root) is None, "no file is no pace")
        _pace_file(root, gentle=True, port=8787, hold={"label": "Camera\nflight", "since": "x", "pid": None})
        check(tt.pace(root) == {"gentle": True, "cores": 1, "port": 8787, "hold": {"label": "Camera flight", "pid": None}}, f"read: {tt.pace(root)}")
        _pace_file(root, cores=10 ** 6, port="x", hold={"label": "S", "pid": 12})
        got = tt.pace(root) or {}
        check(got.get("cores") == max(1, (os.cpu_count() or 1) // 4) and got.get("port") is None and got["hold"]["pid"] == 12, f"bad fields: {got}")
        old = datetime.fromtimestamp(time.time() - 121, timezone.utc).isoformat()
        for name, bad in (("a stale file", {"at": old}), ("a dead board", {"pid": _gone_pid()}), ("no time", {"at": None}),
                          ("no pid", {"pid": None}), ("a broken hold", {"hold": {"pid": "x"}})):
            _pace_file(root, **bad)
            check(tt.pace(root) is None, f"{name} is no pace")
        (root / tt.PACE_FILE).write_text("[", encoding="utf-8")
        check(tt.pace(root) is None, "a broken file is no pace")


def test_gentle_mark() -> None:
    with tempfile.TemporaryDirectory() as td, mock.patch.dict(os.environ, _env_without_runs(), clear=True), mock.patch.object(tt, "REPO", pathlib.Path(td)):
        base = pathlib.Path(td)
        for name, env, want in (("fast", {}, None), ("slow", {tt.GENTLE_ENV: "1"}, True), ("own", {tt.GENTLE_ENV: "1", tt.PACE_ENV: "own"}, None)):
            with mock.patch.dict(os.environ, env):
                tt.record_metrics(name, {"x_ms": 1.0}, base_dir=base)
                tel = tt.TestTelemetry(name, name, base_dir=base, branch="b", commit="", dirty=False).start()
                side = json.loads((base / "active-tests" / f"{os.getpid()}.json").read_text(encoding="utf-8"))
                tel.finish()
            line = json.loads((base / "metrics.jsonl").read_text(encoding="utf-8").splitlines()[-1])
            past = json.loads((base / "test-history.jsonl").read_text(encoding="utf-8").splitlines()[-1])
            check([d.get("gentle") for d in (line, side, past)] == [want] * 3, f"{name}: {line} {side} {past}")
        tel = tt.TestTelemetry("s", "s", base_dir=base, branch="b", commit="", dirty=False).start()
        tel.mark_gentle()
        check(json.loads((base / "active-tests" / f"{os.getpid()}.json").read_text(encoding="utf-8")).get("gentle") is True, "marked by its runner")
        tel.finish()


@contextlib.contextmanager
def _a_board():
    """(a pretend main checkout, a fake board its pace file names), in an environment no runner has marked."""
    board = FakeBoard()
    threading.Thread(target=board.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True).start()
    try:
        with (tempfile.TemporaryDirectory() as td, mock.patch.dict(os.environ, _env_without_runs(), clear=True),
              mock.patch.object(tt, "TURN_POLL_S", 0.02), mock.patch.object(tt, "_TURN", None)):
            root = pathlib.Path(td).resolve()
            _pace_file(root, port=board.server_address[1])
            yield root, board
    finally:
        board.shutdown()
        board.server_close()


def _turn(root: pathlib.Path, **kwargs) -> tuple[int, list[str]]:
    out, code = io.StringIO(), 0
    with contextlib.redirect_stdout(out):
        try:
            tt.perf_turn("Walk", "walk", repo=root, **kwargs)
        except SystemExit as e:
            code = e.code
    return code, out.getvalue().splitlines()


def test_perf_turn_granted_once() -> None:
    with _a_board() as (root, board):
        board.states, board.waiting = ["queued"] * 4 + ["running"], ["The PC is in use.", "The PC is in use.", "Chrome keeps it busy."]
        code, said = _turn(root, now=True)
        check((code, said) == (0, ["performance queue: waiting for its turn", "performance queue: The PC is in use.",
                                   "performance queue: Chrome keeps it busy.", "performance queue: Walk measures now"]), f"waits and says why once: {said}")
        ask = next(body for path, _q, body, _h in board.seen if path == "/api/tests/turn")
        check(set(ask) == {"label", "suite_key", "pid", "now", "by"} and ask["pid"] == os.getpid() and ask["now"] is True and len(ask["by"]["key"]) == 12,
              f"what it asks: {ask}")
        check(os.environ[tt.TURN_ENV] == "j1" and os.environ[tt.PACE_ENV] == "own", "what it starts knows of the turn")
        asked = len(board.seen)
        check(_turn(root) == (0, []) and len(board.seen) == asked, "a second ask in it does nothing")
        try:
            tt.run_main(lambda: 1 / 0)
        except ZeroDivisionError:
            pass
        check([(t["id"], t["exit_code"]) for t in board.turns] == [("j1", 1)], f"given back after an exception: {board.turns}")
        del os.environ[tt.TURN_ENV]
        for main, want in ((lambda: None, 0), (lambda: 3, 3), (lambda: sys.exit(4), 4), (lambda: sys.exit("no"), 1)):
            tt._TURN = {"id": "j9", "port": board.server_address[1], "by": {}}
            with contextlib.suppress(SystemExit):
                tt.run_main(main)
            check(board.turns[-1]["exit_code"] == want, f"exit code {want}: {board.turns[-1]}")
        os.environ[tt.RUN_ENV] = "1"
        check(_turn(root) == (0, []) and len([s for s in board.seen if s[0] == "/api/tests/turn" and not s[2].get("done")]) == 1, "none inside another run")


def test_perf_turn_without_one() -> None:
    def alone(why: str) -> tuple[int, list[str]]:
        os.environ.pop(tt.TURN_ENV, None)
        return 0, [f"performance queue: {why}; starting without a turn"]
    with _a_board() as (root, board):
        want = alone("the Agent Board gave no turn (not a test)")
        board.turn_answers = [(400, {"error": "not a test"})]
        check(_turn(root) == want, "refused: as without a board")
        check(os.environ[tt.TURN_ENV] == "none", "what it starts asks for none")
        want = alone("the Agent Board gave no turn (HTTP 404)")
        board.turn_answers = [(404, {})]
        check(_turn(root) == want, "an old board")
        want = alone("the Agent Board does not answer")
        _pace_file(root, port=1)
        check(_turn(root) == want, "nothing on its port")
        want = alone("no Agent Board runs on this PC")
        _pace_file(root, port=board.server_address[1], pid=_gone_pid())
        check(_turn(root) == want, "a dead board")
        # gone while it waits: borne for a while (a restart), then as without one; a board that lost it is asked again.
        alone("")
        _pace_file(root, port=board.server_address[1])
        board.states, board.drop = ["queued", "running"], 3
        check(_turn(root)[1][-1:] == ["performance queue: Walk measures now"], "a restart is borne")
        tt._TURN = None
        want = alone("the Agent Board does not answer")
        board.states, board.drop = ["queued"], 10 ** 6
        with mock.patch.object(tt, "TURN_SILENT_S", 0.2):
            check(_turn(root) == (0, ["performance queue: waiting for its turn", *want[1]]), "gone while it waited")
        alone("")
        board.drop, board.states = 0, ["running"]
        board.turn_answers = [(202, {"job": {"id": "lost", "state": "queued"}})]
        check(_turn(root)[1][-1:] == ["performance queue: Walk measures now"], "asked again after the board lost it")


def test_perf_turn_blocked() -> None:
    with _a_board() as (root, board):
        def blocked(what: str, words: str, **kwargs) -> None:
            os.environ.pop(tt.TURN_ENV, None)
            code, said = _turn(root, **kwargs)
            check(code == 75 and said[-1].startswith("BLOCKED: ") and words in said[-1] and said[-1].endswith("NOT RUN."), f"{what}: {code} {said}")
        board.turn_answers = [(423, {"error": "Tests are locked."})]
        blocked("locked", "Tests are locked. Do not retry")
        board.states = ["queued", "stopped"]
        blocked("dropped", "turn was dropped on the Agent Board (stopped)")
        board.states = ["queued"]
        given = len(board.turns)
        blocked("waited too long", "within 0.005 minutes", turn_wait=0.005)
        check(len(board.turns) == given + 1, "and its place in the queue is given back")
        locker = threading.Timer(0.2, _lock_file, [root, '{"on": true}'])
        locker.start()
        blocked("locked while it waits", "tests are locked on this PC by the owner")
        locker.join()
        check(len(board.turns) == given + 2, "a locked one is given back too")


def test_speed_tools_ask() -> None:
    """Every speed tool as a program: asks for its turn (answered: dropped), and --help and the readers don't."""
    code = ("import runpy, sys; tools, tool, root, port = sys.argv[1:5]; sys.path.insert(0, tools); import pathlib, test_telemetry as t\n"
            "t.REPO = pathlib.Path(root); t.test_lock = lambda repo=None: None\n"
            "import rcon; rcon.run = lambda *a, **k: sys.exit('reached the game')\n"
            "import owner_game; owner_game.playing = lambda root=None: ''\n"  # (a game the owner plays now ends the tools first)
            "sys.argv = [tool] + sys.argv[5:]; sys.path.insert(0, tool.rpartition('/')[0]); runpy.run_path(tool, run_name='__main__')")
    with _a_board() as (root, board):
        board.turn_answers = [(423, {"error": "stop here"})] * 100

        def run(args: list[str]) -> tuple[list[str], subprocess.CompletedProcess]:
            cmd = [sys.executable, "-c", code, str(TOOLS), (TOOLS / args[0]).as_posix(), str(root), str(board.server_address[1]), *args[1:]]
            return args, subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=120)

        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as busy:  # its ports come first: a turn can take hours to come
            busy.bind(("127.0.0.1", 0))
            port = busy.getsockname()[1]
            _args, res = run(["bench/compare_builds.py", "--before", "a", "--after", "b", "--port", str(port)])
            check(f"port {port} is in use" in res.stderr and not board.seen, f"a busy port, before the turn: {res.stderr[-300:]!r}")
        ask = [["bench/walk_bench.py"], ["bench/walk_bench.py", "--mock", "--headless", "--now"], ["bench/compare_builds.py", "--before", "a", "--after", "b", "--port", "36146"],
               ["bench/soak/soak.py", "--out", "none-such"], ["busy_base.py", "--measure", "none-such.json"], ["bench/bridge_load.py", "--mock"],
               ["bench/hand_load.py"], ["bench/hybrid_cost.py"], ["bench/main_trim.py", "--save", "x", "--at", "0,0"], ["bench/sched_join.py"],
               ["bench/sched_load.py"], ["bench/split_load.py"], ["bench/world_stream.py"], ["belt_live/v2/bench_g7.py"], ["belt_bench.py"],
               ["belt_sched_live.py"], ["belt_gsum_live.py"], ["alt_cost.py", "--x", "0", "--y", "0"], ["bridge_stress_test.py"]]
        quiet = [["busy_base.py"], ["bench/walk_bench.py", "--help"], ["bench/walk_bench.py", "--summarize", "none-such.json"],
                 ["bench/world_stream.py", "--help"], ["bench/bridge_load.py", "--dry-run"]]
        callers = {p.relative_to(TOOLS).as_posix() for p in TOOLS.rglob("*.py")
                   if not p.name.startswith("test_") and "test_telemetry.perf_turn(" in p.read_text(encoding="utf-8", errors="replace")}
        check(callers == {args[0] for args in ask}, f"a new speed tool belongs in this list and in the Agent Board's: {callers ^ {args[0] for args in ask}}")
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            for args, res in pool.map(run, ask):
                check(res.returncode == 75 and res.stdout.startswith("BLOCKED: stop here"), f"{args} asks first: {res.returncode} {res.stdout[-200:]!r} {res.stderr[-400:]!r}")
            asked = [s[2] for s in board.seen]
            check(len(asked) == len(ask) and sum(a["now"] for a in asked) == 1, f"once each, --now said by one: {len(asked)}")
            for args, _res in pool.map(run, quiet):
                check(len(board.seen) == len(ask), f"{args} doesn't ask")


def main() -> int:
    test_pace_file()
    test_gentle_mark()
    test_perf_turn_granted_once()
    test_perf_turn_without_one()
    test_perf_turn_blocked()
    test_speed_tools_ask()
    test_lifecycle_and_schema()
    test_parallel_thread_safety()
    test_atexit_cleanup_subprocess()
    test_non_fatal_and_env_disable()
    test_main_checkout_and_runner_helpers()
    test_revision_provenance_and_metrics_isolation()
    test_owner_lock_file()
    test_runners_refuse_under_lock()
    test_run_mark_reaches_children()
    if FAILS:
        print(f"test_test_telemetry: {len(FAILS)} failure(s)")
        return 1
    print("test_test_telemetry: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
