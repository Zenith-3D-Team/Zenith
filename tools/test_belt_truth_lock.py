#!/usr/bin/env python3
"""Unit test for belt_truth_run.WindowLock: two waiters racing on a stale lock (its pid is gone) must end with
exactly one holder (the loser used to delete the winner's new lock). Pure Python."""
import pathlib
import subprocess
import sys
import tempfile
import threading
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import belt_truth_run as R  # noqa: E402


def dead_pid():
    p = subprocess.Popen([sys.executable, "-c", "pass"])
    p.wait()
    return p.pid


class StaleRace(unittest.TestCase):
    def test_two_acquirers_one_holder(self):
        with tempfile.TemporaryDirectory() as td:
            lock = pathlib.Path(td) / "window.lock"
            dead = dead_pid()
            for rnd in range(40):
                lock.write_text("someone pid %d\n" % dead)
                barrier = threading.Barrier(2)
                results = []

                def run(name):
                    wl = R.WindowLock(path=lock, owner=name, wait=0.05, poll=0.01)
                    barrier.wait()
                    try:
                        wl.acquire()
                        results.append((name, True))
                    except SystemExit:
                        results.append((name, False))

                ts = [threading.Thread(target=run, args=("w%d" % i,)) for i in range(2)]
                for t in ts:
                    t.start()
                for t in ts:
                    t.join()
                self.assertEqual(sum(1 for _, ok in results if ok), 1, "round %d: %r" % (rnd, results))
                self.assertTrue(lock.exists(), "round %d: the winner's lock was deleted" % rnd)
                winner = [n for n, ok in results if ok][0]
                self.assertIn(winner, lock.read_text())
                self.assertEqual([p.name for p in lock.parent.iterdir()], ["window.lock"], "stale file left behind")
                lock.unlink()

    def test_live_lock_kept(self):
        with tempfile.TemporaryDirectory() as td:
            lock = pathlib.Path(td) / "window.lock"
            import os
            lock.write_text("someone pid %d\n" % os.getpid())
            with self.assertRaises(SystemExit):
                R.WindowLock(path=lock, wait=0.1, poll=0.02).acquire()
            self.assertIn("someone", lock.read_text())


if __name__ == "__main__":
    unittest.main()
