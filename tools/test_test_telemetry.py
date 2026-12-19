#!/usr/bin/env python3
"""Unit tests for tools/test_telemetry.py and runner wiring."""

from __future__ import annotations

import concurrent.futures
import json
import os
import pathlib
import subprocess
import sys
import tempfile

TOOLS = pathlib.Path(__file__).resolve().parent
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

import test_telemetry as tt  # noqa: E402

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


def main() -> int:
    test_lifecycle_and_schema()
    test_parallel_thread_safety()
    test_atexit_cleanup_subprocess()
    test_non_fatal_and_env_disable()
    test_main_checkout_and_runner_helpers()
    test_revision_provenance_and_metrics_isolation()
    if FAILS:
        print(f"test_test_telemetry: {len(FAILS)} failure(s)")
        return 1
    print("test_test_telemetry: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
