#!/usr/bin/env python3
"""Is the owner in a game? One answer for every tool that opens a window (Windows; elsewhere always no).

Yes when one of these runs:
- a game named under "games" in tools/owner_games.json or, for this PC alone, in the main checkout's art-src/owner-games.json
  (git-ignored; same form; * works),
- a Factorio or Zenith that no test started (a test's has a mark on its command line, see is_test()),
- any program in front that fills its whole screen and isn't a test's ("not_games" in those files are never one: the desktop,
  the lock screen, launchers). A maximised window with a title bar isn't one either.

A tool asks before it starts anything, and opens its window through open_window(), which asks again, then every few seconds
while the window is open:

    import owner_game                               # (tools/ on sys.path)
    owner_game.refuse()                             # ends the tool: "NOT RUN: the owner is in a game (...)", exit code 75
    client = owner_game.open_window(cmd, ...)       # subprocess.Popen's arguments and result

When a game starts meanwhile, the window closes at once and the tool ends the same way: its `finally` blocks run (as after
Ctrl+C), then what is left of the programs it started is ended. A command with --headless has no window: plain Popen.

  python tools/owner_game.py                        # says it; exit code 0 = no game, 75 = in a game
  python tools/owner_game.py --watch <pid>          # for PowerShell tools (tools/owner_game.ps1): ends that window on a yes
"""
from __future__ import annotations

import argparse
import atexit
import ctypes
import fnmatch
import json
import os
import pathlib
import re
import signal
import subprocess
import sys
import threading
import time

LIST = pathlib.Path(__file__).resolve().with_name("owner_games.json")
OWN_LIST = pathlib.Path("art-src") / "owner-games.json"  # in the main checkout: what is played on this PC is nobody else's business
EXIT_NOT_RUN = 75  # (as under the owner's test lock: tools/test_telemetry.py)
EVERY_S = 3.0
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


class OwnerPlaying(SystemExit):
    """The owner is in a game: the tool ends with EXIT_NOT_RUN (a SystemExit, so no `except Exception` swallows it)."""

    def __init__(self, game: str) -> None:
        super().__init__(EXIT_NOT_RUN)
        self.game = game


# --- the decision (no Windows calls: tests give it made-up programs) ---------------------------------------------------

def lists() -> dict:
    out = json.loads(LIST.read_text(encoding="utf-8-sig"))
    own = own_list()
    if own.is_file():
        for key, more in json.loads(own.read_text(encoding="utf-8-sig")).items():
            out[key] = out.get(key, []) + more
    return out


def own_list() -> pathlib.Path:
    """OWN_LIST of the main checkout, also from a worktree (whose .git is a file that names the main one's)."""
    root = LIST.parents[1]
    git = root / ".git"
    if git.is_file():
        folder = pathlib.Path(git.read_text(encoding="utf-8").partition(":")[2].strip())  # (the worktree's folder inside the main one's)
        root = folder.parents[2] if folder.parent.name == "worktrees" else root
    return root / OWN_LIST


def _named(exe: str, patterns) -> bool:
    return any(fnmatch.fnmatch(exe.lower(), p.lower()) for p in patterns)


def is_zenith_or_factorio(exe: str, line: str) -> bool:
    low = exe.lower()
    if low in ("factorio.exe", "zenith.exe"):
        return True
    # Zenith from its source runs in Godot's editor program (the editor itself, -e, isn't a game).
    return low.startswith("godot") and bool(re.search(r"--path\s+\"?[^\"]*client\"?(\s|$)", line)) \
        and not re.search(r"(^|\s)(-e|--editor|--import|--export-\w+)(\s|$)", line)


def is_test(exe: str, line: str) -> bool:
    """A test's Zenith is muted, without a window or on a settings file of its own; its Factorio is a server, a one-off
    command or on a config of its own."""
    if exe.lower() == "factorio.exe":
        return bool(re.search(r"--(start-server|create|config|benchmark|dump-|version|help)", line))
    return bool(re.search(r"--headless|--settings-file=|--audio-driver\"?\s+\"?Dummy", line))


def decide(procs, line_of, front=None, ours=(), names=None) -> str:
    """The owner's game, "" when none. procs: [(pid, parent, exe)]; line_of(pid): its command line, None when it has ended
    or doesn't say; front: (pid, exe) of a window in front that fills its screen; ours: pids that are the test's."""
    names = names or lists()
    for pid, _parent, exe in procs:
        if pid in ours:
            continue
        if _named(exe, names["games"]):
            return exe
        low = exe.lower()
        if low in ("factorio.exe", "zenith.exe") or low.startswith("godot"):
            line = line_of(pid)
            if line and is_zenith_or_factorio(exe, line) and not is_test(exe, line):
                return exe
    if front and front[0] not in ours and not _named(front[1], names["not_games"]):
        line = line_of(front[0]) or ""
        if not is_test(front[1], line):
            return "%s, full screen" % front[1]
    return ""


def fills_screen(window, screen, maximised: bool, title_bar: bool) -> bool:
    """window, screen: (left, top, right, bottom). A maximised program with a title bar covers a screen without a taskbar too."""
    return window[0] <= screen[0] and window[1] <= screen[1] and window[2] >= screen[2] and window[3] >= screen[3] \
        and not (maximised and title_bar)


def tree(procs, root: int) -> set:
    """root and every program it started, directly or not."""
    out, more = {root}, True
    while more:
        new = {pid for pid, parent, _e in procs if parent in out and pid not in out}
        out |= new
        more = bool(new)
    return out


# --- what Windows says --------------------------------------------------------------------------------------------------

def processes() -> list:
    """[(pid, parent, exe name)]"""
    if os.name != "nt":
        return []
    from ctypes import wintypes as wt

    class Entry(ctypes.Structure):
        _fields_ = [("dwSize", wt.DWORD), ("cntUsage", wt.DWORD), ("pid", wt.DWORD), ("heap", ctypes.c_size_t), ("module", wt.DWORD),
                    ("threads", wt.DWORD), ("parent", wt.DWORD), ("pri", wt.LONG), ("flags", wt.DWORD), ("exe", wt.WCHAR * 260)]
    k = ctypes.WinDLL("kernel32", use_last_error=True)
    k.CreateToolhelp32Snapshot.restype = wt.HANDLE
    k.Process32FirstW.argtypes = k.Process32NextW.argtypes = [wt.HANDLE, ctypes.POINTER(Entry)]
    k.CloseHandle.argtypes = [wt.HANDLE]
    snap = k.CreateToolhelp32Snapshot(2, 0)
    e = Entry()
    e.dwSize = ctypes.sizeof(Entry)
    out, ok = [], k.Process32FirstW(snap, ctypes.byref(e))
    while ok:
        out.append((e.pid, e.parent, e.exe))
        ok = k.Process32NextW(snap, ctypes.byref(e))
    k.CloseHandle(snap)
    return out


def command_line(pid: int) -> str | None:
    """A program's command line, without starting one to ask; None when it has ended or Windows doesn't tell."""
    if os.name != "nt":
        return None
    from ctypes import wintypes as wt
    k, nt = ctypes.WinDLL("kernel32", use_last_error=True), ctypes.WinDLL("ntdll")
    k.OpenProcess.restype = wt.HANDLE
    k.CloseHandle.argtypes = [wt.HANDLE]
    nt.NtQueryInformationProcess.argtypes = [wt.HANDLE, ctypes.c_int, ctypes.c_void_p, wt.ULONG, ctypes.POINTER(wt.ULONG)]
    h = k.OpenProcess(0x1000, False, pid)  # (limited information)
    if not h:
        return None
    try:
        buf, need = ctypes.create_string_buffer(70000), wt.ULONG()
        if nt.NtQueryInformationProcess(h, 60, buf, len(buf), ctypes.byref(need)) != 0:  # (60: the command line, a UNICODE_STRING)
            return None
        size = ctypes.cast(buf, ctypes.POINTER(ctypes.c_ushort))[0]
        at = ctypes.cast(ctypes.byref(buf, ctypes.sizeof(ctypes.c_void_p)), ctypes.POINTER(ctypes.c_void_p))[0]
        return ctypes.wstring_at(at, size // 2) if at else ""
    finally:
        k.CloseHandle(h)


def full_screen_in_front(procs) -> tuple | None:
    """(pid, exe) of the window in front when it fills its screen."""
    if os.name != "nt":
        return None
    from ctypes import wintypes as wt

    class Monitor(ctypes.Structure):
        _fields_ = [("cbSize", wt.DWORD), ("screen", wt.RECT), ("work", wt.RECT), ("flags", wt.DWORD)]
    u = ctypes.WinDLL("user32")
    u.GetForegroundWindow.restype = wt.HWND
    u.MonitorFromWindow.restype = wt.HMONITOR
    u.MonitorFromWindow.argtypes = [wt.HWND, wt.DWORD]
    u.GetMonitorInfoW.argtypes = [wt.HMONITOR, ctypes.POINTER(Monitor)]
    u.GetWindowRect.argtypes = [wt.HWND, ctypes.POINTER(wt.RECT)]
    u.GetWindowThreadProcessId.argtypes = [wt.HWND, ctypes.POINTER(wt.DWORD)]
    u.GetWindowLongW.argtypes = [wt.HWND, ctypes.c_int]
    u.IsZoomed.argtypes = [wt.HWND]
    hwnd = u.GetForegroundWindow()
    if not hwnd:
        return None
    r, m, pid = wt.RECT(), Monitor(), wt.DWORD()
    m.cbSize = ctypes.sizeof(Monitor)
    if not u.GetWindowRect(hwnd, ctypes.byref(r)) or not u.GetMonitorInfoW(u.MonitorFromWindow(hwnd, 2), ctypes.byref(m)):
        return None
    s = m.screen
    title_bar = u.GetWindowLongW(hwnd, -16) & 0x00C00000 == 0x00C00000
    if not fills_screen((r.left, r.top, r.right, r.bottom), (s.left, s.top, s.right, s.bottom), bool(u.IsZoomed(hwnd)), title_bar):
        return None
    u.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
    exe = next((e for p, _q, e in procs if p == pid.value), "")
    return (pid.value, exe) if exe else None


def playing(root: int | None = None) -> str:
    """The owner's game now, "" when none. What this tool started (or `root`'s programs) is never one."""
    procs = processes()
    return decide(procs, command_line, full_screen_in_front(procs), tree(procs, root or os.getpid())) if procs else ""


# --- the tools' side ----------------------------------------------------------------------------------------------------

def _say(game: str, closed: bool = False) -> None:
    print("NOT RUN: the owner is in a game (%s)%s" % (game, "; the test's window is closed" if closed else ""), flush=True)


def refuse() -> None:
    """Before a tool starts anything: ends it when the owner is in a game."""
    game = playing()
    if game:
        _say(game)
        raise OwnerPlaying(game)


def end_tree(pid: int) -> None:
    if os.name == "nt" and pid > 0:
        subprocess.run(["taskkill", "/PID", str(pid), "/T", "/F"], capture_output=True, creationflags=NO_WINDOW)


_hit = ""
_old_handler = None


def _on_signal(signum, frame):
    if _hit:
        signal.signal(signal.SIGINT, signal.SIG_IGN)  # (once: the cleaning up isn't interrupted)
        raise OwnerPlaying(_hit)
    if callable(_old_handler):
        return _old_handler(signum, frame)


def _listen() -> bool:
    """Lets the guard end the main thread's work. False on another thread: there only the window is closed."""
    global _old_handler
    try:
        now = signal.getsignal(signal.SIGINT)
        if now is not _on_signal:
            signal.signal(signal.SIGINT, _on_signal)
            _old_handler = now
        return True
    except ValueError:
        return False


def _end_left(before) -> None:
    """At the tool's end: what it had started and its own cleaning up left running."""
    now = {(pid, exe) for pid, _parent, exe in processes()}
    for pid, exe in before:
        if (pid, exe) in now:
            end_tree(pid)


def _end_ours_at_exit() -> None:
    procs, me = processes(), os.getpid()
    mine = tree(procs, me) - {me}
    atexit.register(_end_left, [(pid, exe) for pid, _parent, exe in procs if pid in mine])


def _guard(proc, every: float, interrupt: bool) -> None:
    global _hit
    while True:
        try:
            proc.wait(every)
            return
        except subprocess.TimeoutExpired:
            pass
        game = playing()
        if game and proc.poll() is None:
            _end_ours_at_exit()
            _hit = game
            _say(game, True)
            end_tree(proc.pid)
            if interrupt:
                signal.raise_signal(signal.SIGINT)
            return


def open_window(cmd, every: float = EVERY_S, **kwargs) -> subprocess.Popen:
    """subprocess.Popen for a program with a window: not while the owner is in a game, and closed when they start one."""
    if "--headless" in [str(c) for c in cmd]:
        return subprocess.Popen(cmd, **kwargs)
    try:
        refuse()
    except OwnerPlaying:
        _end_ours_at_exit()  # (the server the tool has started for this window)
        raise
    interrupt = _listen()
    proc = subprocess.Popen(cmd, **kwargs)
    threading.Thread(target=_guard, args=(proc, every, interrupt), daemon=True, name="owner-game").start()
    return proc


def watch(pid: int, every: float = EVERY_S) -> int:
    """For a tool in another language: ends pid's window when the owner starts a game; returns when that program ended."""
    while any(p == pid for p, _q, _e in processes()):
        game = playing(pid)
        if game:
            _say(game, True)
            end_tree(pid)
            return EXIT_NOT_RUN
        time.sleep(every)
    return 0


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--watch", type=int, default=0, metavar="PID")
    a = ap.parse_args(argv)
    if a.watch:
        return watch(a.watch)
    game = playing()
    if game:
        _say(game)
        return EXIT_NOT_RUN
    print("no game of the owner's is running")
    return 0


if __name__ == "__main__":
    sys.exit(main())
