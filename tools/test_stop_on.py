#!/usr/bin/env python3
"""tools/stop_on.py and check.py --stop-on-fail: a failing run ends at once with all it started, a passing one runs
through. Only small Python commands; a few seconds.

    python tools/test_stop_on.py
"""
from __future__ import annotations

import contextlib
import io
import json
import os
import pathlib
import sys
import subprocess
import tempfile
import time
import unittest
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import check  # noqa: E402
import stop_on  # noqa: E402

PY = sys.executable
SLEEP = "import time; time.sleep(60)"


def alive(pid: int) -> bool:
    if sys.platform != "win32":
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return False
        try:  # (a killed process not yet collected still answers)
            return pathlib.Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[0] != "Z"
        except OSError:
            return True
    import ctypes
    k = ctypes.WinDLL("kernel32")
    k.OpenProcess.restype = ctypes.c_void_p
    h = k.OpenProcess(0x1000, False, pid)
    if not h:
        return False
    code = ctypes.c_ulong()
    k.GetExitCodeProcess(ctypes.c_void_p(h), ctypes.byref(code))
    k.CloseHandle(ctypes.c_void_p(h))
    return code.value == 259


def with_child(pidfile: pathlib.Path, then: str) -> str:
    """A program that starts a child of its own, notes its id, then does `then`."""
    return ("import subprocess, sys, time, pathlib\n"
            f"c = subprocess.Popen([sys.executable, '-c', {SLEEP!r}])\n"
            f"pathlib.Path({str(pidfile)!r}).write_text(str(c.pid))\n" + then)


class Base(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.dir = pathlib.Path(temp.name)

    def gone(self, pidfile: pathlib.Path):
        pid = int(pidfile.read_text())
        end = time.monotonic() + 5
        while alive(pid) and time.monotonic() < end:
            time.sleep(0.05)
        self.assertFalse(alive(pid), f"process {pid} still runs")

    def let_go(self, path: pathlib.Path):
        """Nothing holds the file any more: a virtual environment's Python runs the program in a child, which ends a
        moment after the parent that was stopped, and until then Windows doesn't delete what it writes to."""
        end = time.monotonic() + 30
        while True:
            try:
                path.unlink()
                return
            except PermissionError as e:
                if time.monotonic() > end:
                    self.fail(f"still held 30 s after its program was stopped: {e}")
            time.sleep(0.05)

    def stop(self, *args: str):
        out = io.StringIO()
        start = time.monotonic()
        with contextlib.redirect_stdout(out), mock.patch.object(sys.stdout, "reconfigure", lambda **k: None, create=True):
            code = stop_on.main(list(args))
        return code, out.getvalue(), time.monotonic() - start


# Lines as the repository's tests and tools print them.
FAILURE_LINES = [
    "FAIL: the belt stands", "FAIL the belt stands", "FAIL:  x", "  FAIL name: what", "FAIL (REGRESSION)",
    "FAIL  tools/x.py", "[FAIL] name", "SCRIPT ERROR: Invalid call.", "          SCRIPT ERROR: x",
    "FAILED: what", "FAILED (failures=1)", "FAIL: test_x (__main__.T.test_x)", "FAIL: timed out",
    "FAILS: 1", "FAILS:3", "SOUND POOL FAILS: 2", "FACTORIO KEYS FAILS: 12", "PROBE FAILS 4",
    "bridge fuzz: 200 rounds (random bytes 0.10 ms a packet), FAILS: 3", "belt_fixes_test (2 twins): FAILS: 1",
    "CHARACTER_GLTF PASS: 5  FAILS: 2", "cliff_fit_test: FAILS 2", "megabase_lights_shadows_test: 9 checks, FAILS 1",
    "core_split_test: FAIL (2)", "belt_v2_fixture_test: FAIL", "inserter_swing_test: FAIL (3 failure(s))",
    "step_marks_live: FAIL: no world", "collector_arms_live: FAILED (exit 1, 2 wrong)", "relay check: FAILED",
    "helicopters_test: 2 FAILED", "belt_v2_hsw_and_hrun_test: 2/31 FAILED", "model_preview_test: 5 models, 1 FAILED",
    "3 of 12 FAILED", "RESULT FAIL 2", "WORLD_STREAM_BENCH FAIL: no input", "VALID FAIL res 8: x",
    "6. FAIL: the client stopped", "OVER BUDGET: bridge",
]
PASSING_LINES = [
    "FAILS: 0", "FAILS:0", "FAILS: []", "SOUND POOL FAILS: 0", "SILO SHAFT FAILS: 0", "COMBAT SOUND FAILS: 0",
    "bridge fuzz: 200 rounds (random bytes 0.10 ms a packet), FAILS: 0", "CHARACTER_GLTF PASS: 5  FAILS: 0",
    "233 checks, FAILS: 0", "inserter_swing_test: PASS (0 failure(s))", "core_split_test: PASS", "cliff_fit_test: PASS",
    "ok   a failed check ends the run (FAIL: x)", "ok   vacuums flags 1 wipe loop and FAILS ({'wipes': 1})",
    "  ok   walk verdict: FAIL is kept", "all passed", "14 passed", "passed      1.0s  test_stop_on",
    '{"status": "FAIL"}', "belt_truth: PASS/FAIL by lane", "Failed to load the pack, using the next",
    "note: a FAIL here stops the run", "REGRESSION_FAIL exits 2", "within 1.5 ms of the budget",
]


class StopOn(Base):
    def test_a_fail_line_ends_the_run_and_its_children(self):
        pid = self.dir / "pid"
        code, out, secs = self.stop("--", PY, "-c", with_child(pid, "time.sleep(1); print('FAIL broken'); time.sleep(60)"))
        self.assertEqual(code, 1, out)
        self.assertIn("stopped after", out)
        self.assertIn("FAIL broken", out)
        self.assertLess(secs, 15)
        self.gone(pid)

    def test_the_default_pattern_against_real_lines(self):
        watch = stop_on.Watch()
        self.assertEqual([line for line in FAILURE_LINES if not watch.line(line)], [], "failures not caught")
        self.assertEqual([line for line in PASSING_LINES if watch.line(line)], [], "passing lines taken for failures")

    def test_a_passing_command_runs_through(self):
        code, out, _ = self.stop("--", PY, "-c", "import time; print('ok'); time.sleep(0.3); print('done')")
        self.assertEqual(code, 0, out)
        self.assertIn("done", out)

    def test_own_exit_code_and_a_fail_line_at_the_end(self):
        self.assertEqual(self.stop("--", PY, "-c", "raise SystemExit(5)")[0], 5)
        self.assertEqual(self.stop("--", PY, "-c", "print('SCRIPT ERROR: x')")[0], 1)

    def test_a_child_left_behind_is_ended(self):
        pid = self.dir / "pid"
        code, out, secs = self.stop("--", PY, "-c", with_child(pid, ""))
        self.assertEqual(code, 0, out)
        self.assertLess(secs, 15)
        self.gone(pid)

    def test_limit_in_a_jsonl_file_after_warmup(self):
        rows = self.dir / "ups.jsonl"
        rows.write_text(json.dumps({"ups": 1}) + "\n")  # an earlier run's: not read
        program = (f"import time\nf = open({str(rows)!r}, 'a')\n"
                   "for i in range(600):\n"
                   "    f.write('{\"unix\": %d, \"ups\": %d}\\n' % (i, 60 if i < 3 else 40)); f.flush(); time.sleep(0.05)\n")
        code, out, secs = self.stop("--jsonl", str(rows), "--invalid-min", "ups=57:10", "--time-field", "unix",
                                    "--", PY, "-c", program)
        self.assertEqual(code, 3, out)
        self.assertIn("ups 40 is under 57 for 10 s", out)
        self.assertLess(secs, 20)

    def test_a_dip_shorter_than_the_limit_passes(self):
        program = "import json\nfor i, u in enumerate([40, 40, 60, 40, 40]): print(json.dumps({'unix': i, 'ups': u}))"
        code, out, _ = self.stop("--invalid-min", "ups=57:2", "--time-field", "unix", "--", PY, "-c", program)
        self.assertEqual(code, 0, out)

    def test_over_a_maximum_in_the_output(self):
        program = "import json, time; print(json.dumps({'m': {'gc': 9.5}}), flush=True); time.sleep(60)"
        code, out, secs = self.stop("--fail-max", "m.gc=2", "--", PY, "-c", program)
        self.assertEqual(code, 1, out)
        self.assertLess(secs, 15)

    def test_a_field_never_seen_and_too_long_are_invalid(self):
        self.assertEqual(self.stop("--fail-max", "gc=2", "--", PY, "-c", "pass")[0], 3)
        code, out, secs = self.stop("--max-s", "1", "--", PY, "-c", SLEEP)
        self.assertEqual(code, 3, out)
        self.assertLess(secs, 15)


class Runners(Base):
    """tools/bench/walk_bench.py and soak/soak.py end at their client's first SCRIPT ERROR."""

    def test_walk_bench_mock_run(self):
        sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent / "bench"))
        import walk_bench
        (self.dir / "tools").mkdir()
        (self.dir / "tools" / "mock_server.py").write_text(SLEEP)
        client = [PY, "-u", "-c", "print('SCRIPT ERROR: broken'); import time; time.sleep(60)"]
        a = mock.Mock(port_list=[1, 2, 3], timeout=40.0, exe="x", keep_going=False)
        info: dict = {}
        start = time.monotonic()
        with mock.patch.object(walk_bench, "open_window", subprocess.Popen), contextlib.redirect_stdout(io.StringIO()):
            walk_bench.run_mock(a, self.dir, self.dir, client, info)
            self.assertIn("SCRIPT ERROR: broken", info["stopped"])
            with mock.patch.object(walk_bench, "summarize_run", return_value=0):
                self.assertEqual(walk_bench.finish(a, self.dir, info), 1)
        self.assertLess(time.monotonic() - start, 30)
        for name in ("mock.out", "client.out"):
            self.let_go(self.dir / name)
        for line in (self.dir / "pids.txt").read_text().splitlines():
            self.assertFalse(alive(int(line.split()[0])), line)

    @unittest.skipUnless(sys.platform == "win32", "soak.py is Windows only")
    def test_soak_watch(self):
        sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent / "bench" / "soak"))
        import soak
        self.assertIsNone(soak.stop_watch(mock.Mock(keep_going=True)))
        watch = soak.stop_watch(mock.Mock(keep_going=False, stop_ups=57.0))
        self.assertIsNone(watch.line("driver: no SCRIPT ERROR: so far"))
        self.assertEqual(watch.line("SCRIPT ERROR: y")[0], stop_on.FAILED)
        watch.started -= 200  # (past the warm-up)
        self.assertIsNone(watch.line('{"unix": 10, "ups": 50}'))
        self.assertEqual(watch.line('{"unix": 40, "ups": 50}')[0], stop_on.INVALID)


class CheckStopOnFail(Base):
    def setUp(self):
        super().setUp()
        for patch in (mock.patch.object(check, "main_checkout", lambda: self.dir),
                      mock.patch.object(check, "log_result", lambda *a, **k: None),
                      mock.patch.object(check, "PACER", check.check_pace.Pacer(on=False)),
                      mock.patch.dict(check.BESIDE, {"on": False, "cores": 0})):
            patch.start()
            self.addCleanup(patch.stop)
        self.addCleanup(lambda: setattr(check, "STOP", check.StopOnFail(False)))

    def check(self, name: str, code: str, serial: bool = False) -> check.Check:
        return check.Check(name, [PY, "-c", code], serial=serial, slow=False)

    def batch(self, checks, jobs, on=True, first=frozenset()):
        check.STOP = check.StopOnFail(on)
        with contextlib.redirect_stdout(io.StringIO()):
            return check._run_checks_batch(checks, None, None, "base", retry_flaky=True, save_logs=False, jobs=jobs, first=first)

    def test_the_first_failure_ends_the_rest(self):
        pid = self.dir / "pid"
        checks = [self.check("long", with_child(pid, "time.sleep(60)")),
                  self.check("bad", "import time; time.sleep(1.5); raise SystemExit(1)"),
                  self.check("later", "pass"), self.check("serial_later", "pass", serial=True)]
        start = time.monotonic()
        results = self.batch(checks, 2)
        self.assertLess(time.monotonic() - start, 25)
        self.assertEqual([(c.name, r) for c, r, _s, _w in results], [("bad", "failed")])
        self.assertEqual(check.STOP.by, "bad")
        self.assertIn("long", check.STOP.notes)
        self.gone(pid)

    def test_passing_checks_all_run_and_a_flaky_one_stops_nothing(self):
        mark = self.dir / "mark"
        flaky = f"import pathlib, sys\np = pathlib.Path({str(mark)!r})\nif not p.exists():\n    p.write_text('x'); sys.exit(1)"
        results = self.batch([self.check("flaky", flaky), self.check("a", "pass"), self.check("b", "pass", serial=True)], 1)
        self.assertEqual([r for _c, r, _s, _w in results], ["flaky", "passed", "passed"])
        self.assertEqual(check.STOP.by, "")

    def test_keep_going_runs_all(self):
        results = self.batch([self.check("bad", "raise SystemExit(1)"), self.check("a", "pass")], 1, on=False)
        self.assertEqual([r for _c, r, _s, _w in results], ["failed", "passed"])

    def test_last_failed_first(self):
        order = self.dir / "order"
        note = "open({!r}, 'a').write('{} ')"
        checks = [self.check(n, note.format(str(order), n), serial=n == "c") for n in ("a", "b", "c")]
        results = self.batch(checks, 1, first={"c"})
        self.assertEqual(order.read_text().split(), ["c", "a", "b"])
        self.assertEqual([c.name for c, *_ in results], ["a", "b", "c"])
        order.unlink()
        self.batch(checks, 2, first={"c"})
        self.assertEqual(order.read_text().split()[0], "c")

    def test_the_failed_names_are_kept(self):
        a, b = self.check("a", "pass"), self.check("b", "pass")
        check.keep_failed([(a, "failed", 1.0, ""), (b, "failed", 1.0, "")])
        check.keep_failed([(a, "passed", 1.0, "")])
        self.assertEqual(check.last_failed(), {"b"})

    def test_on_for_the_quick_runs_only(self):
        parse = lambda **k: check.stops_on_fail(mock.Mock(**{"stop_on_fail": False, "keep_going": False, "done": False,
                                                              "all": None, **k}))
        self.assertTrue(parse())
        self.assertFalse(parse(done=True))
        self.assertFalse(parse(all="fast"))
        self.assertTrue(parse(done=True, stop_on_fail=True))
        self.assertFalse(parse(keep_going=True))


if __name__ == "__main__":
    unittest.main()
