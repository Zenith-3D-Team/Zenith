#!/usr/bin/env python3
"""Run a long test and end it at its first failure, with everything it started.

    python tools/stop_on.py -- <command ...>
    python tools/stop_on.py --jsonl out/ups.jsonl --invalid-min ups=57:10 --warmup 30 -- <command ...>

It follows the command's output (both streams, passed through) and, with --jsonl, the lines added to that file.
The run ends at once when

  a line matches --pattern (repeatable; default: a test's failure line or SCRIPT ERROR)        exit 1
  a line matches --invalid-pattern (repeatable)                                                 exit 3
  --fail-min / --fail-max FIELD=VALUE[:SECONDS]: a JSON record's FIELD is under / over VALUE    exit 1
  --invalid-min / --invalid-max: the same, for a run that doesn't count (UPS under 57, ...)     exit 3
  --max-s N seconds have passed                                                                 exit 3

With :SECONDS a limit counts only once it has been broken that long without a record inside it between. Records are
JSON objects, one a line, in the output or the --jsonl file; FIELD may be dotted (modules.belt_items). Limits ignore
the first --warmup seconds. --time-field NAME takes a record's time (seconds) from it, else from when it was read.

It says why and when it stopped. A stopped run is never a pass. A command that ends by itself keeps its own exit code,
except: a matching line still makes it 1 or 3, and a limit whose field never showed up makes a 0 a 3. Only the
processes started here are ended (a Windows job, a POSIX process group), never anything looked up by name.
"""
from __future__ import annotations

import argparse
import json
import os
import pathlib
import queue
import re
import signal
import subprocess
import sys
import threading
import time

# A failure line as this repository's tests and tools print one, and no passing summary ("FAILS: 0", "ok   ... FAIL").
DEFAULT_PATTERN = (
    r"^(?!\s*ok\b)(?:"
    r"\s*(?:SCRIPT ERROR\b|FAIL(?:ED)?\b|\[FAIL\])"  # "FAIL: what", "  FAIL name", "FAILED: what"
    r"|OVER BUDGET:"
    r"|(?:[A-Z0-9_]+|\d+\.|\[[^\]]*\]) FAIL\b"  # "RESULT FAIL 2", "6. FAIL: ...", "[Zenith] FAIL ..."
    r"|[\w .()/-]*[\w)]: +FAIL(?:ED)?\b"  # "x_test: FAIL (2)"
    r"|.*\bFAILS:? *(?:[1-9]|\[[^\]])"  # "FAILS: 3", "x_test: FAILS 2"
    r"|.*\b[1-9]\d*(?:/\d+)? FAILED\b"  # "x_test: 2/9 FAILED"
    r")")
SCRIPT_ERROR = r"^\s*SCRIPT ERROR:"  # what the long runners end at
FAILED, INVALID = 1, 3
DRAIN_S = 3.0  # for the last output of a command that has ended
CREATE_SUSPENDED = 0x00000004


# --- a process tree this program started --------------------------------------------------------------------------

def _job():
    """A new Windows job object: every process its members start is in it too, unless it asks to break away."""
    import ctypes
    from ctypes import wintypes as wt

    class Basic(ctypes.Structure):
        _fields_ = [("PerProcessUserTimeLimit", ctypes.c_int64), ("PerJobUserTimeLimit", ctypes.c_int64),
                    ("LimitFlags", wt.DWORD), ("MinimumWorkingSetSize", ctypes.c_size_t),
                    ("MaximumWorkingSetSize", ctypes.c_size_t), ("ActiveProcessLimit", wt.DWORD),
                    ("Affinity", ctypes.c_size_t), ("PriorityClass", wt.DWORD), ("SchedulingClass", wt.DWORD)]

    class Extended(ctypes.Structure):
        _fields_ = [("Basic", Basic), ("Io", ctypes.c_uint64 * 6), ("ProcessMemoryLimit", ctypes.c_size_t),
                    ("JobMemoryLimit", ctypes.c_size_t), ("PeakProcessMemoryUsed", ctypes.c_size_t),
                    ("PeakJobMemoryUsed", ctypes.c_size_t)]

    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    k32.CreateJobObjectW.restype = wt.HANDLE
    k32.CreateJobObjectW.argtypes = [ctypes.c_void_p, wt.LPCWSTR]
    k32.SetInformationJobObject.argtypes = [wt.HANDLE, ctypes.c_int, ctypes.c_void_p, wt.DWORD]
    k32.AssignProcessToJobObject.argtypes = [wt.HANDLE, wt.HANDLE]
    k32.TerminateJobObject.argtypes = [wt.HANDLE, wt.UINT]
    k32.CloseHandle.argtypes = [wt.HANDLE]
    handle = k32.CreateJobObjectW(None, None)
    if not handle:
        raise OSError(ctypes.get_last_error(), "no job object")
    return k32, handle, Extended


class Tree:
    """One started command and all it starts. popen_args() go into Popen; add() right after it, while the process is
    still suspended on Windows (so nothing it starts is missed); resume() then, or the caller resumes it itself.
    `kill_on_close`: what still runs ends with close(), and with this program however it ends."""

    def __init__(self, kill_on_close: bool = False) -> None:
        self.kill_on_close = kill_on_close
        self.ended = False  # end() found the command still running
        self.proc = None
        self._lock = threading.Lock()
        self._k32 = self._handle = None
        if sys.platform == "win32":
            import ctypes
            self._k32, self._handle, extended = _job()
            info = extended()
            # BREAKAWAY_OK: a program that asks to leave a job (the launcher does) may, instead of failing to start.
            info.Basic.LimitFlags = 0x800 | (0x2000 if kill_on_close else 0)
            self._k32.SetInformationJobObject(self._handle, 9, ctypes.byref(info), ctypes.sizeof(info))

    @staticmethod
    def popen_args(flags: int = 0) -> dict:
        if sys.platform == "win32":
            return {"creationflags": flags | CREATE_SUSPENDED}
        return {"start_new_session": True}

    def add(self, proc) -> None:
        self.proc = proc
        if self._handle is not None:
            import ctypes
            if not self._k32.AssignProcessToJobObject(self._handle, int(proc._handle)):
                error = ctypes.get_last_error()
                proc.kill()
                raise OSError(error, "the command couldn't be put in its job")

    def resume(self) -> None:
        if self._handle is not None:
            import ctypes
            status = ctypes.WinDLL("ntdll").NtResumeProcess(ctypes.c_void_p(int(self.proc._handle)))
            if status != 0:
                self.proc.kill()
                raise OSError(f"the command couldn't be started ({status & 0xffffffff:#x})")

    def end(self) -> None:
        """Ends every process of the tree that still runs."""
        with self._lock:
            if self.proc is not None and self.proc.poll() is None:
                self.ended = True
            if self._handle is not None:
                self._k32.TerminateJobObject(self._handle, 1)
            elif self.proc is not None and sys.platform != "win32":
                try:
                    os.killpg(self.proc.pid, signal.SIGKILL)
                except (ProcessLookupError, PermissionError):
                    pass

    def close(self) -> None:
        if self.kill_on_close and sys.platform != "win32":
            self.end()
        with self._lock:
            if self._handle is not None:
                self._k32.CloseHandle(self._handle)
                self._handle = None


# --- what ends a run ----------------------------------------------------------------------------------------------

class Limit:
    """field under (or over) value for `seconds`."""

    def __init__(self, spec: str, under: bool, code: int) -> None:
        match = re.fullmatch(r"([^=]+)=([^:]+)(?::(.+))?", spec)
        if not match:
            raise ValueError(f"a limit is FIELD=VALUE[:SECONDS], not {spec!r}")
        self.field, self.value = match[1], float(match[2])
        self.seconds = float(match[3] or 0)
        self.under, self.code = under, code
        self.since = None
        self.seen = False

    def look(self, record: dict, at: float, warm: bool):
        got = record
        for part in self.field.split("."):
            if not isinstance(got, dict) or part not in got:
                return None
            got = got[part]
        if isinstance(got, bool) or not isinstance(got, (int, float)):
            return None
        self.seen = True
        if not warm or not (got < self.value if self.under else got > self.value):
            self.since = None
            return None
        self.since = at if self.since is None else self.since
        if at - self.since < self.seconds:
            return None
        held = f" for {at - self.since:.0f} s" if self.seconds else ""
        return self.code, f"{self.field} {got:g} is {'under' if self.under else 'over'} {self.value:g}{held}"


class Watch:
    """The rules of one run; line() and record() give (exit code, why) when it must end. Also for a runner that
    watches its own numbers (tools/bench/soak/soak.py)."""

    def __init__(self, patterns=(DEFAULT_PATTERN,), invalid_patterns=(), limits=(), warmup: float = 0.0,
                 time_field: str = "") -> None:
        self.patterns = [(re.compile(p), FAILED) for p in patterns] + [(re.compile(p), INVALID) for p in invalid_patterns]
        self.limits, self.warmup, self.time_field = list(limits), warmup, time_field
        self.started = time.monotonic()

    def line(self, text: str):
        for pattern, code in self.patterns:
            if pattern.search(text):
                return code, f"line matches {pattern.pattern!r}: {text[:300]}"
        if self.limits and text.startswith("{"):
            try:
                record = json.loads(text)
            except ValueError:
                return None
            if isinstance(record, dict):
                return self.record(record)
        return None

    def record(self, record: dict):
        now = time.monotonic()
        at = record.get(self.time_field) if self.time_field else None
        at = at if isinstance(at, (int, float)) else now
        for limit in self.limits:
            hit = limit.look(record, at, now - self.started >= self.warmup)
            if hit:
                return hit
        return None

    def unseen(self) -> list[str]:
        return [limit.field for limit in self.limits if not limit.seen]


class Follow:
    """The lines added to a file from now on, or all of one just opened for writing (`from_start`). A file that
    shrinks was written anew: read from its start."""

    def __init__(self, path, from_start: bool = False) -> None:
        self.path = pathlib.Path(path)
        self.at = 0 if from_start else self._size()
        self.rest = b""

    def _size(self) -> int:
        try:
            return self.path.stat().st_size
        except OSError:
            return 0

    def lines(self, last: bool = False) -> list[str]:
        size = self._size()
        if size < self.at:
            self.at, self.rest = 0, b""
        data = b""
        if size > self.at:
            try:
                with self.path.open("rb") as f:
                    f.seek(self.at)
                    data = f.read(size - self.at)
            except OSError:
                return []
            self.at += len(data)
        parts = (self.rest + data).split(b"\n")
        self.rest = parts.pop()
        if last and self.rest:
            parts.append(self.rest)
            self.rest = b""
        return [p.decode("utf-8", "replace").rstrip("\r") for p in parts]


def first_hit(watch: Watch, *follows: Follow, last: bool = False):
    """watch.line() of the files' new lines: the first (exit code, why), or None."""
    for follow in follows:
        for text in follow.lines(last):
            hit = watch.line(text)
            if hit:
                return hit
    return None


def run(command: list[str], watch: Watch, jsonl=None, max_s: float | None = None, echo=None, cwd=None, env=None):
    """(exit code, why the run was stopped or "", seconds). `echo`: what each output line is passed to."""
    follow = Follow(jsonl) if jsonl else None
    tree = Tree(kill_on_close=True)
    lines: queue.Queue = queue.Queue()
    start = watch.started = time.monotonic()
    proc = None
    try:
        flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)  # (never a console window over the owner's game)
        proc = subprocess.Popen(command, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                                encoding="utf-8", errors="replace",
                                env={**(os.environ if env is None else env), "PYTHONUNBUFFERED": "1"}, **tree.popen_args(flags))
        tree.add(proc)
        tree.resume()

        def read() -> None:
            for text in proc.stdout:
                lines.put(text.rstrip("\n"))
            lines.put(None)
            proc.stdout.close()

        threading.Thread(target=read, daemon=True).start()
        hit = None
        open_pipe = True
        ended_at = None
        while hit is None:
            if proc.poll() is not None:
                if ended_at is None:
                    ended_at = time.monotonic()
                    tree.end()  # what it left behind
                if not open_pipe or time.monotonic() - ended_at > DRAIN_S:
                    break
            try:
                text = lines.get(timeout=0.1)
                while hit is None:
                    if text is None:
                        open_pipe = False
                    else:
                        if echo:
                            echo(text)
                        hit = watch.line(text)
                    text = lines.get_nowait()
            except queue.Empty:
                pass
            if not open_pipe and proc.poll() is None:
                time.sleep(0.1)
            if hit is None and follow:
                hit = first_hit(watch, follow)
            if hit is None and max_s is not None and proc.poll() is None and time.monotonic() - start >= max_s:
                hit = INVALID, f"still running after {max_s:g} s"
        if hit is None and follow:
            hit = first_hit(watch, follow, last=True)
        seconds = time.monotonic() - start
        if hit:
            return hit[0], hit[1], seconds
        code = proc.returncode
        if code == 0 and watch.unseen():
            return INVALID, "a limit's field was never seen: " + ", ".join(watch.unseen()), seconds
        return code, "", seconds
    finally:
        if proc is not None:
            tree.end()
            try:
                proc.wait(timeout=DRAIN_S)
            except subprocess.TimeoutExpired:
                pass
        tree.close()


def main(argv: list[str] | None = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter,
                                 usage="%(prog)s [options] -- <command ...>")
    ap.add_argument("--pattern", action="append", help="a regular expression that fails the run (replaces the default)")
    ap.add_argument("--no-pattern", action="store_true", help="no failing pattern, not even the default")
    ap.add_argument("--invalid-pattern", action="append", default=[])
    for name in ("--fail-min", "--fail-max", "--invalid-min", "--invalid-max"):
        ap.add_argument(name, action="append", default=[], metavar="FIELD=VALUE[:SECONDS]")
    ap.add_argument("--jsonl", help="a file whose new lines are watched too")
    ap.add_argument("--time-field", default="")
    ap.add_argument("--warmup", type=float, default=0.0, help="seconds before limits count")
    ap.add_argument("--max-s", type=float, help="the run's longest time")
    if "--" not in argv:
        ap.parse_args(argv)
        ap.error("the command goes after --")
    cut = argv.index("--")
    args, command = ap.parse_args(argv[:cut]), argv[cut + 1:]
    if not command:
        ap.error("no command after --")
    try:
        limits = [Limit(spec, under, code) for specs, under, code in (
            (args.fail_min, True, FAILED), (args.fail_max, False, FAILED),
            (args.invalid_min, True, INVALID), (args.invalid_max, False, INVALID)) for spec in specs]
        watch = Watch([] if args.no_pattern else args.pattern or [DEFAULT_PATTERN], args.invalid_pattern, limits,
                      args.warmup, args.time_field)
    except (ValueError, re.error) as e:
        ap.error(str(e))
    sys.stdout.reconfigure(errors="backslashreplace")
    code, why, seconds = run(command, watch, jsonl=args.jsonl, max_s=args.max_s, echo=lambda t: print(t, flush=True))
    if why:
        print(f"stop_on: {'INVALID' if code == INVALID else 'FAIL'}, stopped after {seconds:.1f} s: {why}", flush=True)
    else:
        print(f"stop_on: the command ended by itself after {seconds:.1f} s with exit code {code}", flush=True)
    return code


if __name__ == "__main__":
    sys.exit(main())
