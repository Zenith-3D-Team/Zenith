#!/usr/bin/env python3
"""check.py's side of the owner's test pace (test_telemetry.pace(): what their Agent Board says about this PC).

Every check takes a slot first. While a performance test measures, a slot waits (at most HOLD_LIMIT_S for the whole
run); while the owner uses the PC, one check runs at a time instead of `jobs`. The pace is read again for every slot
and while a check runs, so a run follows it both ways. A lock set while a slot waits blocks it and all after it; running
checks end and keep their results. Without a board every slot is there at once.

A slot beside running checks also waits until MEMORY_KEEP_GB and what a check may take are free (`--jobs` says how many may
run, not whether they fit): one check at a time always goes on.

Threads: check.py's workers share one Pacer. A waiting slot holds no lock and no slot, so running checks always end.
"""
from __future__ import annotations

import contextlib
import ctypes
import os
import threading
import time

import test_telemetry

LOOK_S = 2.0              # how often a waiting slot and a running check read the pace
HOLD_LIMIT_S = 15 * 60.0  # waiting for measurements, the whole run together
MEMORY_KEEP_GB = 3.0      # stays free for whatever else runs on the PC
CHECK_GB, GROWS_S = 1.0, 15.0  # what a check may take, and how long after its start it may not have taken it yet
GENTLE_LIMITS = 3         # a slowed check's time limit, times this


def free_gb() -> float:
    """The memory free on this PC; a very large number where that can't be read."""
    try:
        if os.name == "nt":
            class Memory(ctypes.Structure):
                _fields_ = [("length", ctypes.c_ulong), ("load", ctypes.c_ulong), *((n, ctypes.c_ulonglong) for n in (
                    "total", "free", "page_total", "page_free", "virtual_total", "virtual_free", "extended"))]
            m = Memory(length=ctypes.sizeof(Memory))
            if ctypes.WinDLL("kernel32").GlobalMemoryStatusEx(ctypes.byref(m)):
                return m.free / 2 ** 30
        else:
            with open("/proc/meminfo", encoding="ascii") as f:
                return next(int(line.split()[1]) for line in f if line.startswith("MemAvailable:")) / 2 ** 20
    except (OSError, StopIteration, ValueError):
        pass
    return 1e9


class Stopped(Exception):
    """The run was ended (Ctrl+C) while this check waited."""


class Blocked(Exception):
    """The owner locked the tests while this check waited: it doesn't run."""


class Pacer:
    """`beside`: a run that slows itself beside a window test only waits for measurements, its speed stays its own."""

    def __init__(self, jobs: int = 1, on: bool = True, full_speed: bool = False, beside: bool = False, say=print) -> None:
        self.jobs, self.on, self.full_speed, self.beside, self.say = max(1, jobs), on, full_speed, beside, say
        self.stopped = self.blocked = False
        # A run the board (or another runner) started: while a hold only clears the PC, the board waits for this very run.
        self._started_by_another = os.environ.get(test_telemetry.RUN_ENV, str(os.getpid())) != str(os.getpid())
        self._cond = threading.Condition()
        self._running = 0
        self._starts: list[float] = []  # when the latest checks started
        self._full = False
        self._waited, self._hold_since, self._hold_over = 0.0, None, False
        self._gentle, self._explained = False, False
        self._board_seen = False
        self._idle_by_itself = self.pace() is None and test_telemetry.idle_priority()  # (started so, not by a board)

    def pace(self) -> dict | None:
        pace = test_telemetry.pace() if self.on else None
        self._board_seen = self._board_seen or pace is not None
        return pace

    def gentle(self, pace: dict | None) -> bool:
        return pace is not None and not self.beside and (pace["gentle"] or self._hold_over)

    def left_slowed(self) -> bool:
        """A board slowed this process and is gone, so nothing will restore it or what it starts."""
        return (self.on and not self.beside and self._board_seen and not self._idle_by_itself and self.pace() is None
                and test_telemetry.idle_priority())

    def stop(self) -> None:
        with self._cond:
            self.stopped = True
            self._cond.notify_all()

    @contextlib.contextmanager
    def slot(self):
        """Around one check: waits until it may run."""
        if not self.on:
            yield
            return
        while not self._take():
            pass
        try:
            yield
        finally:
            with self._cond:
                self._running -= 1
                self._cond.notify_all()

    def _take(self) -> bool:
        pace = self.pace()
        with self._cond:
            if self.blocked:
                raise Blocked
            if self.stopped:
                raise Stopped
            if self._held(pace):
                lock = test_telemetry.test_lock()
                if lock is not None:
                    self.blocked = True
                    self._cond.notify_all()
                    self.say(test_telemetry.lock_message(lock))
                    raise Blocked
            elif self._running < (1 if self._follow(pace) else self.jobs) and self._fits():
                self._running += 1
                self._starts.append(time.monotonic())
                return True
            self._cond.wait(LOOK_S)
            return False

    def _fits(self) -> bool:
        """Whether one more check has room in memory beside those that run."""
        if self._running == 0:
            return True
        now = time.monotonic()
        self._starts = [t for t in self._starts if now - t < GROWS_S]
        fits = free_gb() - CHECK_GB * min(len(self._starts), self._running) >= MEMORY_KEEP_GB + CHECK_GB
        if not fits and not self._full:
            self._full = True  # (said once a run)
            self.say(f"little free memory: no more checks beside the {self._running} that run until {MEMORY_KEEP_GB + CHECK_GB:.0f} GB are free")
        return fits

    def _held(self, pace: dict | None) -> bool:
        hold, now = (pace or {}).get("hold"), time.monotonic()
        # Never for a measurement this run is part of, nor, beside a window test, when another runner started it: that one
        # may be the window test, and the measuring tool may wait for its window lock, so for this run.
        if hold and (hold["pid"] in (os.getpid(), os.getppid()) or self._started_by_another and (self.beside or hold["pid"] is None)):
            hold = None
        if not hold:
            if self._hold_since is not None:
                self._waited += now - self._hold_since
                self.say(f"goes on: the measurement is over (waited {now - self._hold_since:.0f} s)")
            self._hold_since, self._hold_over = None, False
            return False
        if self._hold_over:
            return False
        if self._hold_since is None:
            self._hold_since = now
            if self._waited < HOLD_LIMIT_S:
                self.say(f"waiting: {hold['label']} measures on this PC; the next check starts after it "
                         f"(this run waits at most {HOLD_LIMIT_S / 60:.0f} minutes)")
        if self._waited + now - self._hold_since < HOLD_LIMIT_S:
            return True
        self._waited, self._hold_since, self._hold_over = HOLD_LIMIT_S, None, True
        self.say("waited long enough for measurements: goes on" + ("" if self.beside else " gently"))
        return False

    def _follow(self, pace: dict | None) -> bool:
        gentle = self.gentle(pace)
        if gentle != self._gentle:
            self._gentle = gentle
            if not gentle:
                self.say("full speed again")
            elif self._explained or not pace["gentle"]:
                self.say("gentle: one check at a time")
            else:
                self._explained = True
                self.say(f"gentle: the owner uses this PC; one check at a time at idle priority on the last {pace['cores']} of "
                         f"{os.cpu_count()} cores, time limits times {GENTLE_LIMITS} (timing checks keep normal priority and all cores)")
        return gentle
