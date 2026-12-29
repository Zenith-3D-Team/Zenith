"""Test tools stop only the Factorio they started themselves, never one picked by a folder's name on its command line
(the owner's own server runs from the checkout whose path begins every test folder under it).

A tool keeps a note file (note_path()): the process id and start time of each server it started, and of the tool run that
wrote it. stop() ends a noted server only while that same process still runs (id AND start time), and only when this run
noted it or the run that did has ended (a leftover, or a server kept on purpose). No command line is read here."""
from __future__ import annotations

import ctypes
import json
import os
import pathlib
import signal
import sys
import time

import owner_game


def _open(pid: int, access: int):
    from ctypes import wintypes as wt
    k = ctypes.WinDLL("kernel32", use_last_error=True)
    k.OpenProcess.restype = wt.HANDLE
    k.CloseHandle.argtypes = [wt.HANDLE]
    k.GetProcessTimes.argtypes = [wt.HANDLE] + [ctypes.POINTER(wt.FILETIME)] * 4
    k.WaitForSingleObject.argtypes = [wt.HANDLE, wt.DWORD]
    k.TerminateProcess.argtypes = [wt.HANDLE, wt.UINT]
    return k, k.OpenProcess(access, False, pid)


def _times(k, handle) -> int | None:
    from ctypes import wintypes as wt
    t = [wt.FILETIME() for _ in range(4)]
    if not k.GetProcessTimes(handle, *[ctypes.byref(x) for x in t]):
        return None
    return (t[0].dwHighDateTime << 32) | t[0].dwLowDateTime


def _proc_stat(pid: int):
    """Linux: (state, start time)."""
    try:
        parts = pathlib.Path("/proc/%d/stat" % pid).read_text().rsplit(")", 1)[1].split()
        return parts[0], int(parts[19])
    except (OSError, IndexError, ValueError):
        return None


def created(pid: int) -> int | None:
    """When the process started (the system's own units); None when there is none. An ended process whose handle someone
    still holds answers too: see running()."""
    if os.name != "nt":
        s = _proc_stat(pid)
        return s[1] if s else None
    k, h = _open(pid, 0x1000)  # (limited information)
    if not h:
        return None
    try:
        return _times(k, h)
    finally:
        k.CloseHandle(h)


def running(pid: int, started: int) -> bool:
    """Whether the process that started then, with this id, still runs."""
    if os.name != "nt":
        s = _proc_stat(pid)
        return bool(s) and s[1] == started and s[0] != "Z"
    k, h = _open(pid, 0x101000)  # (synchronize, limited information)
    if not h:
        return False
    try:
        return _times(k, h) == started and k.WaitForSingleObject(h, 0) != 0
    finally:
        k.CloseHandle(h)


def end(pid: int, started: int) -> bool:
    """Ends that process. False: it isn't running any more (its id may be another program's now, which is left alone)."""
    if pid <= 0:
        return False
    if os.name != "nt":
        if not running(pid, started):
            return False
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            return False
        return True
    k, h = _open(pid, 0x101001)  # (terminate too: the same handle is checked and ended, so the id can't change under us)
    if not h:
        return False
    try:
        if _times(k, h) != started or k.WaitForSingleObject(h, 0) == 0:
            return False
        k.TerminateProcess(h, 1)
        k.WaitForSingleObject(h, 30000)
        return True
    finally:
        k.CloseHandle(h)


def note_path(folder, tool: str | None = None) -> pathlib.Path:
    """The note file in `folder` of one tool (the running one)."""
    return pathlib.Path(folder) / ("started-by-%s.json" % (tool or pathlib.Path(sys.argv[0]).stem or "python"))


def _read(path) -> list:
    try:
        return [e for e in json.loads(pathlib.Path(path).read_text(encoding="utf-8")) if len(e) == 4]
    except (OSError, ValueError, TypeError):
        return []


def _write(path, entries: list) -> None:
    path = pathlib.Path(path)
    if not entries:
        path.unlink(missing_ok=True)
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(entries), encoding="utf-8")


def record(path, pid: int) -> None:
    """Notes a server this run started."""
    started = created(pid)
    if started is None:
        return
    me = os.getpid()
    entries = [e for e in _read(path) if running(e[0], e[1]) and e[0] != pid]
    _write(path, entries + [[pid, started, me, created(me)]])


def record_children(path, root: int, name: str = "factorio") -> list:
    """Notes the programs whose name begins with `name` that `root` (a launcher this run started and still holds) started. Windows."""
    since, procs = created(root), owner_game.processes()
    if since is None:
        return []
    under = owner_game.tree(procs, root) - {root}
    found = [pid for pid, _parent, exe in procs
             if pid in under and exe.lower().startswith(name) and (created(pid) or 0) >= since]
    for pid in found:
        record(path, pid)
    return found


def _stoppable(entry, mine: bool = True) -> bool:
    pid, started, by, by_started = entry
    if not running(pid, started):
        return False
    return mine if by == os.getpid() else not running(by, by_started)


def pids(path) -> list:
    """The noted servers that run and that this run may stop."""
    return [e[0] for e in _read(path) if _stoppable(e)]


def stop(path, mine: bool = True) -> list:
    """Ends them; returns the ids ended. Another live run's server, and anything not noted, is left alone.
    mine False: only an earlier run's leftovers, this run's own servers stay."""
    ended, keep = [], []
    for e in _read(path):
        if _stoppable(e, mine) and end(e[0], e[1]):
            ended.append(e[0])
        elif running(e[0], e[1]):
            keep.append(e)
    _write(path, keep)
    return ended


def wait_gone(path, seconds: float) -> bool:
    """Waits for the noted servers this run may stop to end by themselves."""
    t0 = time.time()
    while pids(path):
        if time.time() - t0 > seconds:
            return False
        time.sleep(0.5)
    return True
