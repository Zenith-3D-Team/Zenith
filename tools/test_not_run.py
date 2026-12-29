#!/usr/bin/env python3
"""A check that could not run is never a pass (audit F097), and the render test takes no earlier run's result (F096).
No Godot: the programs started are stand-ins."""
from __future__ import annotations

import contextlib
import io
import json
import pathlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent / "belt_live" / "v2"))
import check  # noqa: E402
import render_sync_check as rs  # noqa: E402


class Program:
    """A mock server or client that ends at once with `code`, writing the client's [profile] line."""

    code = 0

    def __init__(self, cmd, stdout=None, **kw):
        self.pid, self.returncode = 1, self.code
        if "--headless" in cmd and stdout is not None:
            stdout.write("[profile] bare; packs: ; add-ons: ; look: x\nprobe\n")

    def poll(self):
        return self.returncode

    def kill(self):
        pass


class RenderRun(unittest.TestCase):
    def run_it(self, out, free=10000.0, code=0):
        import test_profile
        with mock.patch.object(rs, "free_mb", return_value=free), mock.patch.object(rs.subprocess, "Popen", type("P", (Program,), {"code": code})), \
                mock.patch.object(rs.time, "sleep"), mock.patch.object(test_profile, "resolve", return_value={"line": "fake", "args": []}), \
                contextlib.redirect_stdout(io.StringIO()) as said:
            return rs.run_check("godot", 1, pathlib.Path(out), 60, 4500.0), said.getvalue()

    def test_an_old_result_file_does_not_stand_for_this_run(self):
        with tempfile.TemporaryDirectory() as out:
            (pathlib.Path(out) / "probe.json").write_text("{}")
            code, said = self.run_it(out)
            self.assertEqual(1, code, said)

    def test_the_clients_exit_code_counts(self):
        with tempfile.TemporaryDirectory() as out:
            code, said = self.run_it(out, code=-1073741819)
            self.assertEqual(1, code, said)
            self.assertIn("exit code", said)

    def test_too_little_memory_is_not_run(self):
        with tempfile.TemporaryDirectory() as out:
            code, said = self.run_it(out, free=1000.0)
            self.assertEqual(75, code, said)
            self.assertTrue(said.startswith("NOT RUN"), said)


class CheckPy(unittest.TestCase):
    def test_exit_75_is_neither_passed_nor_failed(self):
        one = check.Check("needs_room", [sys.executable, "-c", "print('NOT RUN: no room'); raise SystemExit(75)"], serial=False, slow=False)
        with mock.patch.object(check, "log_result") as logged, contextlib.redirect_stdout(io.StringIO()) as said:
            res = check._run_one(one, None, None, "base", True, False)
        self.assertIsNone(res, said.getvalue())  # (not among the results: counted as NOT RUN)
        self.assertEqual("not run", logged.call_args[0][2])
        self.assertIn("NOT RUN", said.getvalue())


class SecondTry(unittest.TestCase):
    def test_a_failure_stays_one_when_the_second_try_cannot_run(self):
        one = check.Check("x", ["x"], serial=False, slow=False)
        object.__setattr__(one, "rerun", True)
        with mock.patch.object(check, "run_once", side_effect=[(False, "FAIL: x", ""), check.NotRunHere("no room")]), \
                mock.patch.object(check, "log_result"), mock.patch.object(check.STOP, "fail"), \
                contextlib.redirect_stdout(io.StringIO()):
            res = check._run_one(one, None, None, "base", True, False)
        self.assertIsNotNone(res)
        self.assertEqual("failed", res[1])


class BenchSeries(unittest.TestCase):
    """bench_g7 goes on after a slow walk_bench run, and marks one under 59.5 UPS as not counting."""

    def test_the_series_goes_on_after_exit_3_and_1(self):
        import bench_g7
        import test_telemetry
        codes, ran = [3, 1, 0], []

        def one(out_dir, **kw):
            out_dir.mkdir(parents=True)
            (out_dir / "probe.json").write_text("{}")
            ran.append(codes[len(ran)])
            return ran[-1]

        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(bench_g7, "run_one", one), \
                mock.patch.object(bench_g7, "ensure_isolated_inputs", return_value=(pathlib.Path(tmp), pathlib.Path(tmp))), \
                mock.patch.object(test_telemetry, "refuse_if_locked"), mock.patch.object(test_telemetry, "perf_turn"), \
                contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(0, bench_g7.main(["--count", "3", "--g7-dir", tmp]))
        self.assertEqual([3, 1, 0], ran)

    def test_under_59_5_ups_does_not_count(self):
        import bench_g7
        with tempfile.TemporaryDirectory() as tmp:
            rows = [[16.0] + [0.0] * 11 for _ in range(600)]  # 9.6 s at 59.2 UPS
            for i, row in enumerate(rows):
                row[11] = 1000 + int(i * 0.016 * 59.2)
            (pathlib.Path(tmp) / "probe.json").write_text(json.dumps({"frames": rows}))
            why = bench_g7.evaluate_validity(pathlib.Path(tmp))["why"]
        self.assertTrue(any(w.startswith("UPS") for w in why), why)


class EngineErrors(unittest.TestCase):
    """Shader and loading errors fail a Godot test that exits 0 (audit F145)."""

    DELIBERATE = "SHADER ERROR: Invalid arguments to operator '+': 'float, void'.\n"

    def passes(self, script, output):
        one = check.Check("t", ["-s", "res://tests/" + script] if script.endswith(".gd") else ["res://tests/" + script],
                          godot=True)
        done = subprocess.CompletedProcess([], 0, stdout=output, stderr="")
        with mock.patch.object(check, "run_child", return_value=done), mock.patch.object(check, "godot_log", return_value=[]):
            return check.run_once(one, "godot")[0]

    def test_a_shader_or_loading_error_fails(self):
        self.assertFalse(self.passes("x_test.gd", "SHADER ERROR: No matching function found for: 'f'.\n"))
        self.assertFalse(self.passes("x_test.gd", "ERROR: Failed loading resource: res://a.png.\n"))
        self.assertTrue(self.passes("x_test.gd", "ERROR: something else the engine says\n"))

    def test_only_the_named_tests_print_the_deliberate_one_and_once(self):
        self.assertFalse(self.passes("x_test.gd", self.DELIBERATE))
        for script in ("inserter_events_test.gd", "ui_test.tscn"):
            self.assertTrue(self.passes(script, self.DELIBERATE), script)
            self.assertFalse(self.passes(script, self.DELIBERATE * 2), script)


if __name__ == "__main__":
    unittest.main()
