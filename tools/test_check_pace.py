#!/usr/bin/env python3
"""check.py under the owner's test pace (tools/check_pace.py): held, gentle, both ways while it runs, with small checks
of its own and a pretend main checkout (this PC's own pace and lock files are never written, no board is asked)."""
from __future__ import annotations

import _thread
import concurrent.futures
import contextlib
import ctypes
import io
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import check  # noqa: E402
import check_pace  # noqa: E402
import test_telemetry as tt  # noqa: E402

CORES = os.cpu_count() or 1
LAST = max(1, CORES // 4)
WINDOWS = os.name == "nt"
NORMAL, IDLE = 0x20, 0x40
INNER = "ZENITH_PACE_TEST_INNER"
FREE_GB = check_pace.free_gb  # the real one: the tests say there is room, whatever this PC has
AT_ONCE = 5
# A check: its times, priority class, core mask and the two marks go to <argv[1]>-<name>.
CHILD = """
import ctypes, json, os, sys, time
start, prio, mask = time.time(), None, None
if os.name == "nt":
    k = ctypes.WinDLL("kernel32"); k.GetCurrentProcess.restype = ctypes.c_void_p
    k.GetPriorityClass.argtypes = [ctypes.c_void_p]
    a, b = ctypes.c_size_t(), ctypes.c_size_t()
    k.GetProcessAffinityMask.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_size_t), ctypes.POINTER(ctypes.c_size_t)]
    prio = k.GetPriorityClass(k.GetCurrentProcess())
    k.GetProcessAffinityMask(k.GetCurrentProcess(), ctypes.byref(a), ctypes.byref(b)); mask = [a.value, b.value]
open(sys.argv[1] + "." + sys.argv[2], "w").write("started")
time.sleep(float(sys.argv[3]))
with open(sys.argv[1] + "-" + sys.argv[2], "w") as f:
    f.write(json.dumps({"name": sys.argv[2], "start": start, "end": time.time(), "prio": prio, "mask": mask,
                        "own": os.environ.get("AGENT_BOARD_TEST_PACE"), "gentle": os.environ.get("ZENITH_TEST_GENTLE")}))
"""


def most_at_once(rows: list[dict]) -> int:
    return max((sum(r["start"] <= x["start"] < r["end"] for r in rows) for x in rows), default=0)


class PaceTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        self.addCleanup(tmp.cleanup)
        self.main = pathlib.Path(tmp.name).resolve()
        (self.main / "art-src" / "check-logs").mkdir(parents=True)
        self.rows_file = self.main / "rows"
        env = mock.patch.dict(os.environ)
        env.start()
        self.addCleanup(env.stop)
        for name in (tt.PACE_ENV, tt.TURN_ENV, tt.GENTLE_ENV, tt.RUN_ENV):
            os.environ.pop(name, None)
        clean = {k: v for k, v in check.CHILD_ENV.items() if k not in (tt.PACE_ENV, tt.TURN_ENV, tt.GENTLE_ENV)}
        for patch in (mock.patch.object(tt, "REPO", self.main), mock.patch.object(check, "main_checkout", lambda: self.main),
                      mock.patch.object(check_pace, "LOOK_S", 0.05), mock.patch.object(check_pace, "free_gb", lambda: 64.0),
                      mock.patch.dict(check.CHILD_ENV, clean, clear=True),
                      mock.patch.dict(check.BESIDE, {"on": False, "cores": 0}), mock.patch.object(check, "PACER", check.PACER)):
            patch.start()
            self.addCleanup(patch.stop)
        self.said: list[str] = []

    def board(self, gentle: bool = False, hold: dict | None = None) -> None:
        """What a board would write; this test's process stands for it."""
        said = {"v": 1, "gentle": gentle, "cores": LAST, "hold": hold, "port": 1, "pid": os.getpid(), "at": tt._utc_now()}
        self.while_read(lambda: tt._atomic_write_json(self.main / tt.PACE_FILE, said))

    def no_board(self) -> None:
        self.while_read((self.main / tt.PACE_FILE).unlink)

    @staticmethod
    def while_read(change) -> None:
        """Windows refuses to replace or delete a file while a runner (every 0.05 s here, on several threads) reads it."""
        end = time.monotonic() + 30
        while True:
            try:
                return change()
            except PermissionError:
                if time.monotonic() > end:
                    raise
                time.sleep(0.01)

    def pacer(self, jobs: int = 1, **kwargs) -> check_pace.Pacer:
        check.PACER = check_pace.Pacer(jobs, say=self.said.append, **kwargs)
        return check.PACER

    def a_check(self, name: str, seconds: float = 0.0, serial: bool = False) -> check.Check:
        return check.Check(name, [sys.executable, "-c", CHILD, str(self.rows_file), name, str(seconds)],
                           serial=serial, slow=False)

    def run_checks(self, checks: list, jobs: int = 1) -> dict[str, dict]:
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            results = check._run_checks_batch(checks, None, None, "base", retry_flaky=False, save_logs=False, jobs=jobs)
        self.out = out.getvalue()
        self.assertEqual([r[1] for r in results], ["passed"] * len(checks), self.out)
        return {r["name"]: r for r in self.rows()}

    def slow_this_process(self) -> None:
        """As the board does to the whole tree of a run."""
        k32 = ctypes.WinDLL("kernel32")
        me, full, _all = ctypes.c_void_p(-1), ctypes.c_size_t(), ctypes.c_size_t()
        k32.GetProcessAffinityMask(me, ctypes.byref(full), ctypes.byref(_all))
        self.addCleanup(k32.SetPriorityClass, me, k32.GetPriorityClass(me))
        self.addCleanup(k32.SetProcessAffinityMask, me, full)
        k32.SetPriorityClass(me, IDLE)
        k32.SetProcessAffinityMask(me, ctypes.c_size_t(((1 << LAST) - 1) << (CORES - LAST)))

    def rows(self) -> list[dict]:
        return [json.loads(p.read_text()) for p in self.main.glob("rows-*")]

    def started(self) -> int:
        return len(list(self.main.glob("rows.*")))

    def logged(self) -> dict[str, dict]:
        return {e["check"]: e for e in map(json.loads, (self.main / "art-src" / "check-log.jsonl").read_text().splitlines())}

    def later(self, step) -> threading.Thread:
        thread = threading.Thread(target=step, daemon=True)
        thread.start()
        self.addCleanup(thread.join, 30)
        return thread

    def until(self, true, seconds: float = 120.0) -> None:
        end = time.monotonic() + seconds
        while not true() and time.monotonic() < end:
            time.sleep(0.01)
        self.assertTrue(true())

    def test_without_a_board_nothing_changes(self) -> None:
        self.pacer(4)
        rows = self.run_checks([self.a_check(f"c{i}", 1.0) for i in range(4)] + [self.a_check("timing", serial=True)], jobs=4)
        self.assertGreater(most_at_once(list(rows.values())), 1)
        self.assertEqual(self.said, [])
        self.assertEqual({r["gentle"] for r in rows.values()}, {None})
        self.assertEqual(set(self.logged()["c0"]), {"at", "branch", "base", "check", "seconds", "result", "attempts"})
        if WINDOWS:  # as this process is, whatever that is
            self.assertEqual({r["prio"] for r in rows.values()}, {ctypes.WinDLL("kernel32").GetPriorityClass(ctypes.c_void_p(-1))})

    def test_little_memory(self) -> None:
        """Checks run beside each other only while there is room; one always goes on."""
        self.pacer(4)
        with mock.patch.object(check_pace, "free_gb", lambda: 1.0):
            rows = self.run_checks([self.a_check(f"c{i}", 0.2) for i in range(4)], jobs=4)
        self.assertEqual(most_at_once(list(rows.values())), 1)
        self.assertEqual([s.split(":")[0] for s in self.said], ["little free memory"])
        self.pacer(4)
        with mock.patch.object(check_pace, "free_gb", lambda: 5.5):  # (room for one more until the last ones have grown)
            rows = self.run_checks([self.a_check(f"d{i}", 1.0) for i in range(4)], jobs=4)
        self.assertEqual(most_at_once([r for r in rows.values() if r["name"].startswith("d")]), 2)
        self.assertGreater(FREE_GB(), 0)

    def test_gentle_children_and_timing_checks(self) -> None:
        self.board(gentle=True)
        self.pacer(4)
        checks = [self.a_check("plain"), self.a_check("other"), self.a_check("timing", serial=True)]
        if WINDOWS:  # check.py too, so a timing check must not start as its parent is
            self.slow_this_process()
        rows = self.run_checks(checks, jobs=4)
        self.assertEqual((rows["plain"]["gentle"], rows["plain"]["own"]), ("1", None))
        self.assertEqual((rows["timing"]["gentle"], rows["timing"]["own"]), (None, "own"))
        if WINDOWS:
            self.assertEqual((rows["plain"]["prio"], rows["plain"]["mask"][0]), (IDLE, ((1 << LAST) - 1) << (CORES - LAST)))
            self.assertEqual((rows["timing"]["prio"], rows["timing"]["mask"][0]), (NORMAL, rows["timing"]["mask"][1]))
        logged = self.logged()
        self.assertEqual((logged["plain"].get("gentle"), logged["timing"].get("gentle")), (True, None))
        self.assertEqual(len(self.said), 1, self.said)
        self.assertIn(f"gentle: the owner uses this PC; one check at a time at idle priority on the last {LAST} of {CORES} cores", self.said[0])

    def test_gentle_on_and_off_in_the_middle(self) -> None:
        self.board()
        self.pacer(4)
        when = {}

        def owner() -> None:
            self.until(lambda: self.started() >= 4)
            self.board(gentle=True)
            when["on"] = time.time() + 0.5  # (by then every worker has read it)
            self.until(lambda: self.started() >= 11)
            when["off"] = time.time()
            self.board()

        self.later(owner)
        rows = sorted(self.run_checks([self.a_check(f"c{i}", 0.7) for i in range(20)], jobs=4).values(), key=lambda r: r["start"])
        self.assertEqual(most_at_once([r for r in rows if when["on"] < r["start"] < when["off"]]), 1)
        self.assertGreater(most_at_once([r for r in rows if r["start"] > when["off"] + 0.5]), 1)
        self.assertEqual([s.split(":")[0].split(" again")[0] for s in self.said], ["gentle", "full speed"], self.said)

    def test_held_then_released(self) -> None:
        for jobs in (1, 4):
            before = self.started()
            self.said.clear()
            self.board(hold={"label": "Camera flight", "since": tt._utc_now(), "pid": None})
            self.pacer(jobs)

            def release() -> None:
                time.sleep(0.6)
                self.held = self.started() - before
                self.board(hold={"label": "Camera flight", "since": tt._utc_now(), "pid": 4})  # (it measures now)
                time.sleep(0.3)
                self.held += self.started() - before
                self.board()

            self.later(release)
            self.run_checks([self.a_check(f"h{jobs}{i}") for i in range(4)], jobs=jobs)
            self.assertEqual(self.held, 0)
            self.assertEqual(len(self.said), 2, self.said)
            self.assertTrue(self.said[0].startswith("waiting: Camera flight measures on this PC;"), self.said)
            self.assertTrue(self.said[1].startswith("goes on: the measurement is over"), self.said)
            self.assertNotIn("gentle", self.logged()[f"h{jobs}0"])

    def test_held_longer_than_the_limit(self) -> None:
        self.board(hold={"label": "Soak", "pid": 4})
        self.pacer(4)
        with mock.patch.object(check_pace, "HOLD_LIMIT_S", 0.4):
            rows = self.run_checks([self.a_check(f"c{i}", 0.2) for i in range(4)], jobs=4)
        self.assertEqual(most_at_once(list(rows.values())), 1)
        self.assertEqual({e.get("gentle") for e in self.logged().values()}, {True})
        self.assertEqual([s.split(":")[0] for s in self.said], ["waiting", "waited long enough for measurements", "gentle"])

    def test_a_hold_that_waits_for_this_run(self) -> None:
        os.environ[tt.RUN_ENV] = "1"  # the board started this run
        self.board(hold={"label": "Soak", "pid": None})
        self.pacer()
        self.run_checks([self.a_check("c")])
        self.assertEqual(self.said, [])

    def test_a_check_slowed_while_it_runs_gets_the_longer_limit(self) -> None:
        self.board()
        self.pacer()
        sleep = [sys.executable, "-c", "import time; print('here', flush=True); time.sleep(6)"]
        with self.assertRaises(subprocess.TimeoutExpired) as over:
            check.run_child(sleep, 4)
        self.assertEqual((over.exception.timeout, over.exception.stdout), (4, "here\n"))
        with self.assertRaises(subprocess.TimeoutExpired):  # a timing check isn't slowed
            self.board(gentle=True)
            check.run_child(sleep, 1, serial=True)
        self.board()
        marks = {"gentle": False}
        threading.Timer(0.5, self.board, [True]).start()
        with mock.patch.object(check_pace, "LOOK_S", 10):  # (slowed after the last look: seen before the limit counts)
            self.assertEqual(check.run_child(sleep, 4, marks=marks).returncode, 0)
        self.assertEqual(marks, {"gentle": True})

    def test_a_killed_check_whose_child_keeps_the_pipe(self) -> None:
        self.pacer()
        code = "import subprocess, sys; subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(25)']); import time; time.sleep(25)"
        start = time.monotonic()
        with mock.patch.object(check, "DRAIN_S", 0.5), self.assertRaises(subprocess.TimeoutExpired):
            check.run_child([sys.executable, "-c", code], 4)
        self.assertLess(time.monotonic() - start, 20)

    def test_godots_own_time_limit(self) -> None:
        def given(serial: bool = False, *args: str) -> list[str]:
            ran = []
            with mock.patch.object(check, "run_child", lambda command, *_a, **_k: ran.append(command) or subprocess.CompletedProcess(command, 0, "", "")):
                self.assertTrue(check.run_once(check.Check("x_test", ["-s", "res://tests/x_test.gd", *args], godot=True, serial=serial), "godot", self.main)[0])
            command = ran[0]
            return [a for a in command[command.index("--"):] if a.startswith("--time-limit=")]

        self.pacer()
        self.assertEqual(given(), [])
        self.board()  # (free now, but it can be slowed midway)
        self.assertEqual(given(), [f"--time-limit={check.GODOT_LIMIT * 3}"])
        self.assertEqual(given(False, "--", "--time-limit=50"), ["--time-limit=50"])
        self.assertEqual(given(True), [])
        check.set_beside(1)
        self.assertEqual((given(), given(True)), ([f"--time-limit={check.GODOT_LIMIT * 2}"],) * 2)

    def test_beside_a_window_test_by_itself(self) -> None:
        """It keeps waiting for a measurement, at its own speed; one another runner started doesn't."""
        check.set_beside(1)
        self.board(gentle=True, hold={"label": "Soak", "pid": 4})
        pacer = self.pacer(beside=True)
        threading.Timer(0.5, self.board, [True]).start()
        rows = self.run_checks([self.a_check("c")])
        self.assertEqual([s.split(":")[0] for s in self.said], ["waiting", "goes on"])
        self.assertEqual((rows["c"]["own"], rows["c"]["gentle"], pacer.gentle(pacer.pace())), ("own", None, False))
        self.assertNotIn("gentle", self.logged()["c"])
        self.said.clear()
        with mock.patch.object(check_pace, "HOLD_LIMIT_S", 0.2):
            self.board(gentle=True, hold={"label": "Soak", "pid": 4})
            self.pacer(beside=True)
            self.run_checks([self.a_check("d")])
        self.assertEqual(self.said[1:], ["waited long enough for measurements: goes on"])
        self.said.clear()
        os.environ[tt.RUN_ENV] = "1"
        self.pacer(beside=True)
        self.run_checks([self.a_check("e")])
        del os.environ[tt.RUN_ENV]
        self.board(hold={"label": "Soak", "pid": os.getppid()})  # (what started this run measures)
        self.pacer()
        self.run_checks([self.a_check("f")])
        self.assertEqual(self.said, [])

    @unittest.skipUnless(WINDOWS, "priority classes")
    def test_slowed_by_a_board_that_is_gone(self) -> None:
        self.board(gentle=True)
        self.pacer(2)
        self.slow_this_process()
        self.no_board()
        rows = self.run_checks([self.a_check("plain"), self.a_check("timing", serial=True)], jobs=2)
        for row in rows.values():
            self.assertEqual((row["prio"], row["mask"][0], row["gentle"]), (NORMAL, row["mask"][1], None))
        self.pacer()  # started slow by someone, never a board: as it is
        self.assertEqual(self.run_checks([self.a_check("own")])["own"]["prio"], IDLE)
        self.board(gentle=True)  # gone while the check runs: it stays slowed, and so does its longer limit
        self.pacer()
        threading.Timer(0.5, self.no_board).start()
        marks = {"gentle": False}
        self.assertEqual(check.run_child([sys.executable, "-c", "import time; time.sleep(6)"], 4, marks=marks).returncode, 0)
        self.assertEqual(marks, {"gentle": True})

    @unittest.skipUnless(WINDOWS, "core masks")
    def test_a_checks_own_child_gets_its_cores(self) -> None:
        """A program that starts another at once, from a slowed check.py: both have the check's cores, not check.py's."""
        self.board(gentle=True)
        self.pacer()
        self.slow_this_process()
        limit = check._limit_affinity

        def late(pid: int, n: int) -> None:  # (a busy PC)
            time.sleep(0.5)
            limit(pid, n)

        start = "import subprocess, sys; sys.exit(subprocess.call(sys.argv[1:]))"
        with mock.patch.object(check, "_limit_affinity", late):
            rows = self.run_checks([check.Check(c.name, [sys.executable, "-c", start, *c.command], serial=c.serial, slow=False)
                                    for c in (self.a_check("plain"), self.a_check("timing", serial=True))])
        self.assertEqual((rows["plain"]["prio"], rows["plain"]["mask"][0]), (IDLE, ((1 << LAST) - 1) << (CORES - LAST)))
        self.assertEqual((rows["timing"]["prio"], rows["timing"]["mask"][0]), (NORMAL, rows["timing"]["mask"][1]))

    def test_beside_a_window_test_as_before(self) -> None:
        self.board(gentle=True, hold={"label": "Soak", "pid": 4})
        self.pacer(on=False)
        check.set_beside(1)
        rows = self.run_checks([self.a_check("c")])
        self.assertEqual((self.said, rows["c"]["own"], rows["c"]["gentle"]), ([], "own", None))
        if WINDOWS:
            self.assertEqual((rows["c"]["prio"], rows["c"]["mask"][0]), (IDLE, 1 << (CORES - 1)))
        with self.assertRaises(subprocess.TimeoutExpired) as over:
            check.run_child([sys.executable, "-c", "import time; time.sleep(5)"], 0.2)
        self.assertEqual(over.exception.timeout, 0.4)

    def test_main_makes_the_pacer(self) -> None:
        self.board(gentle=True, hold={"label": "Soak", "pid": 4})
        got = {}

        def batch(checks, *_args, **_kwargs):
            got["pacer"] = check.PACER
            got["row"] = json.loads(check.run_child(
                [sys.executable, "-c", "import json, os; print(json.dumps(dict(os.environ)))"], 60).stdout) if got["run"] else {}
            return [(c, "passed", 0.0, "") for c in checks]

        def main(*args: str, **env: str) -> check_pace.Pacer:
            got["run"] = "--full-speed" in args
            argv = ["check.py", "--name", "test_check_docs", "--base", "HEAD", "-j", "3", *args]
            with (mock.patch.object(check, "_run_checks_batch", batch), mock.patch.object(sys, "argv", argv), mock.patch.dict(os.environ, env),
                  mock.patch.dict(check.CHILD_ENV), mock.patch.object(tt, "start_telemetry", lambda *a, **k: None),
                  contextlib.redirect_stdout(io.StringIO())):
                os.environ.setdefault(tt.RUN_ENV, str(os.getpid()))
                self.assertEqual(check.main(), 0)
            check.BESIDE["on"] = False
            return got["pacer"]

        self.assertEqual((main().on, main().jobs), (True, 3))
        self.assertFalse(main("--full-speed").on)
        self.assertEqual(got["row"].get(tt.PACE_ENV), "own")
        self.assertFalse(main("--beside-window").on)
        with mock.patch.object(check, "window_lock_held", lambda _main: True):
            pacer = main()
            self.assertEqual((pacer.on, pacer.beside, pacer.jobs), (True, True, 1))
            self.assertFalse(main(**{tt.TURN_ENV: "t1"}).on)
        self.assertFalse(main(**{tt.TURN_ENV: "t1"}).on)
        self.assertFalse(main(**{tt.PACE_ENV: "own"}).on)

    def test_ctrl_c_ends_a_waiting_run(self) -> None:
        self.board(hold={"label": "Soak", "pid": 4})
        for jobs in (1, 4):
            self.pacer(jobs)
            threading.Timer(0.5, _thread.interrupt_main).start()
            start = time.monotonic()
            with self.assertRaises(KeyboardInterrupt), contextlib.redirect_stdout(io.StringIO()):
                check._run_checks_batch([self.a_check(f"c{i}") for i in range(8)], None, None, "base", retry_flaky=True, save_logs=False, jobs=jobs)
            self.assertLess(time.monotonic() - start, 15)
            self.assertEqual(self.started(), 0)

    def test_locked_while_it_waits(self) -> None:
        self.board(hold={"label": "Soak", "pid": 4})
        (self.main / tt.LOCK_FILE).write_text('{"on": true}', encoding="utf-8")
        for _ in range(20):  # (any of the four workers may be the first to end)
            self.said.clear()
            pacer = self.pacer(4)
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(check._run_checks_batch([self.a_check(f"c{i}") for i in range(8)], None, None, "base",
                                                         retry_flaky=True, save_logs=False, jobs=4), [])
            self.assertEqual((pacer.blocked, self.started()), (True, 0))
            self.assertEqual(sum("BLOCKED: tests are locked" in s for s in self.said), 1, self.said)

    def test_locked_after_some_checks(self) -> None:
        """The whole of main(), both ways it runs checks: finished results count, whatever the lock keeps from running."""
        failing = check.Check("bad", [sys.executable, "-c", "raise SystemExit(3)"], serial=False, slow=False)
        for way in (["--name", "x"], ["--all"]):
            for first, jobs, code, line, status in (([self.a_check("a", 0.5)], 1, 2, "1 passed, 2 NOT RUN (locked)", "BLOCKED"),
                                                    ([self.a_check("a", 0.5), self.a_check("b", 0.5)], 2, 2, "2 passed, 2 NOT RUN (locked)", "BLOCKED"),
                                                    ([failing], 1, 1, "0 passed, 1 failed, 2 NOT RUN (locked)", "FAIL"),
                                                    ([], 4, 75, "0 passed, 2 NOT RUN (locked)", "BLOCKED")):
                checks = first + [self.a_check("late1"), self.a_check("late2", serial=True)]
                lock = self.main / tt.LOCK_FILE
                lock.unlink(missing_ok=True)
                for p in self.main.glob("rows*"):
                    p.unlink()
                hold = {"label": "Soak", "pid": 4}
                self.board(hold=None if first else hold)
                took = check_pace.Pacer._take

                def take(pacer, _took=took, n=len(first)):  # (a measurement and the lock, once the first checks have started)
                    if pacer._running == 0 and len(done) >= n or pacer.taken >= n:
                        self.board(hold=hold)
                        lock.write_text('{"on": true}', encoding="utf-8")
                    got = _took(pacer)
                    pacer.taken += got
                    return got

                done: list = []
                out, told = io.StringIO(), mock.Mock()
                with (mock.patch.object(check_pace.Pacer, "_take", take), mock.patch.object(check_pace.Pacer, "taken", 0, create=True),
                      mock.patch.object(check, "select_by_name", lambda *a, **k: (checks, [])), mock.patch.object(check, "all_checks", lambda _w: checks),
                      mock.patch.object(check, "_start_check_telemetry", lambda *a: told), mock.patch.object(tt, "refuse_if_locked", lambda: os.environ.setdefault(tt.RUN_ENV, str(os.getpid()))),
                      mock.patch.object(sys, "argv", ["check.py", *way, "--base", "HEAD", "-j", str(jobs), "--no-beside", "--keep-going"]),
                      contextlib.redirect_stdout(out)):
                    self.assertEqual(check.main(), code, out.getvalue())
                self.assertIn(line, out.getvalue())
                self.assertFalse((self.main / "rows.late1").exists())
                passed = 0 if first in ([], [failing]) else len(first)
                told.finish.assert_called_once_with(ok=False, status=status, passed=passed, failed=int(first == [failing]), skipped=2)


def main() -> int:
    """The tests in a process under one marked "own": this PC's real board leaves all under that alone. (Else it gave the
    children, slowed here by a pretend board, their normal speed back.) The mark can't be the tests' own, they change it."""
    keep = "import subprocess, sys; sys.exit(subprocess.call(sys.argv[1:]))"

    def run(*args: str) -> subprocess.CompletedProcess:
        return subprocess.run([sys.executable, "-c", keep, sys.executable, *(["-B"] if sys.dont_write_bytecode else []), os.path.abspath(__file__), *args],
                              env={**os.environ, tt.PACE_ENV: "own", INNER: "1"}, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")

    if sys.argv[1:]:
        done = [run(*sys.argv[1:])]
    else:  # each test in a process of its own, some at once: they mostly wait for real time, and each has a folder of its own
        names = [f"PaceTest.{n}" for n in unittest.defaultTestLoader.getTestCaseNames(PaceTest)]
        with concurrent.futures.ThreadPoolExecutor(max_workers=AT_ONCE) as pool:
            done = list(pool.map(run, names))
    for d in done:
        print(d.stdout if sys.argv[1:] or d.returncode else d.stdout.splitlines()[0], flush=True)
    failed = sum(d.returncode != 0 for d in done)
    print(f"{failed} of {len(done)} FAILED" if failed else f"{len(done)} passed", flush=True)
    return 1 if failed or not done else 0


if __name__ == "__main__":
    if os.environ.pop(INNER, "") != "1":
        sys.exit(main())
    unittest.main(verbosity=2)
