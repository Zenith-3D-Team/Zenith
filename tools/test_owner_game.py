#!/usr/bin/env python3
"""tools/owner_game.py: is the owner in a game, and what a window tool does then (no window; made-up programs)."""
from __future__ import annotations

import pathlib
import re
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
from unittest import mock

TOOLS = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS))
import owner_game as G  # noqa: E402

GODOT = "godot_editor_x86_64.exe"


def ask(*programs, front=None, ours=()):
    """programs: (pid, exe, command line)"""
    lines = {pid: line for pid, _exe, line in programs}
    return G.decide([(pid, 0, exe) for pid, exe, _line in programs], lines.get, front, ours)


class Decide(unittest.TestCase):
    def test_named_games(self):
        with tempfile.TemporaryDirectory() as tmp:
            own = pathlib.Path(tmp) / "owner-games.json"
            own.write_text('{"games": ["A Game.exe", "Shooter-*.exe"], "not_games": ["A Launcher.exe"]}', encoding="utf-8")
            with mock.patch.object(G, "own_list", lambda: own):
                for exe in ("A Game.exe", "a game.EXE", "Shooter-Win64.exe"):
                    self.assertTrue(ask((1, exe, None)), exe)
                self.assertEqual(ask(front=(7, "A Launcher.exe")), "")
                self.assertEqual(ask(front=(7, "steam.exe")), "")
        for exe in ("steam.exe", "steamwebhelper.exe", "python.exe", "claude.exe"):
            self.assertEqual(ask((1, exe, exe)), "", exe)

    def test_the_owners_factorio_and_zenith(self):
        for exe, line in (("factorio.exe", "factorio.exe"), ("factorio.exe", "factorio.exe --load-game x.zip"), ("Zenith.exe", '"D:\\Zenith.exe"'),
                          (GODOT, '"D:\\g\\%s" --path "D:\\my files\\client" -- "--addons=D:/a"' % GODOT), (GODOT, GODOT + " --path client")):
            self.assertEqual(ask((1, exe, line)), exe, line)

    def test_a_tests_factorio_and_zenith(self):
        for exe, line in (("factorio.exe", "factorio.exe --start-server s.zip"), ("factorio.exe", "factorio.exe --config c.ini --mod-directory m"),
                          ("factorio.exe", "factorio.exe --create s.zip"), ("Zenith.exe", "Zenith.exe --audio-driver Dummy -- --port=1"),
                          ("Zenith.exe", "Zenith.exe -- --settings-file=s.cfg"), (GODOT, GODOT + " --headless --path client -s t.gd"),
                          (GODOT, GODOT + " --path client --editor"), (GODOT, GODOT + " --path other/project")):
            self.assertEqual(ask((1, exe, line)), "", line)
        self.assertEqual(ask((1, "factorio.exe", None)), "")  # (it ended meanwhile)
        self.assertEqual(ask((1, "Zenith.exe", "Zenith.exe"), ours={1}), "")

    def test_full_screen_in_front(self):
        self.assertIn("other.exe", ask((7, "other.exe", "other.exe"), front=(7, "other.exe")))
        self.assertIn("secret.exe", ask(front=(7, "secret.exe")))  # (a game whose anti-cheat hides its command line)
        self.assertEqual(ask(front=(7, "other.exe"), ours={7}), "")
        for exe in ("explorer.exe", "LockApp.exe", "steam.exe", "Mystify.scr"):
            self.assertEqual(ask(front=(7, exe)), "", exe)
        self.assertEqual(ask((7, "Zenith.exe", "Zenith.exe --audio-driver Dummy"), front=(7, "Zenith.exe")), "")  # (another test's)

    def test_fills_screen(self):
        screen = (0, 0, 2560, 1440)
        self.assertTrue(G.fills_screen(screen, screen, False, False))
        self.assertTrue(G.fills_screen(screen, screen, True, False))
        self.assertFalse(G.fills_screen((-8, -8, 2568, 1448), screen, True, True))  # a maximised program, no taskbar there
        self.assertFalse(G.fills_screen((0, 0, 2560, 1400), screen, False, False))
        self.assertTrue(G.fills_screen((2560, 0, 4480, 1080), (2560, 0, 4480, 1080), False, False))  # the second screen

    def test_tree(self):
        self.assertEqual(G.tree([(1, 0, ""), (3, 2, ""), (2, 1, ""), (9, 8, "")], 1), {1, 2, 3})


# A tool of its own in a second Python: `playing` says no, then yes. It starts a "server" and a "window" that would run a
# minute, sleeps, and cleans up in `finally` (which forgets the server, as some tools do).
TOOL = """
import subprocess, sys, time
sys.path.insert(0, sys.argv[1])
import owner_game as G
said = ["", "", "A Game.exe"] if "late" in sys.argv else ["A Game.exe"]
G.playing = lambda root=None: said.pop(0) if len(said) > 1 else said[0]
wait = [sys.executable, "-c", "import time; time.sleep(60)"]
try:
    server = subprocess.Popen(wait, stdout=subprocess.DEVNULL)
    print("pid", server.pid, flush=True)
    try:
        window = G.open_window(wait, every=0.3, stdout=subprocess.DEVNULL)
        print("pid", window.pid, flush=True)
        time.sleep(50)
        print("not reached")
    except Exception:
        print("swallowed")
finally:
    print("cleaned", flush=True)
"""


@unittest.skipUnless(sys.platform == "win32", "Windows' programs")
class Tool(unittest.TestCase):
    def run_tool(self, *args, flags=0):
        with tempfile.TemporaryDirectory() as d:
            path = pathlib.Path(d) / "tool.py"
            path.write_text(textwrap.dedent(TOOL), encoding="utf-8")
            t = time.monotonic()
            r = subprocess.run([sys.executable, "-B", str(path), str(TOOLS), *args], capture_output=True, text=True, timeout=40,
                               creationflags=G.NO_WINDOW | flags)
        return r, [int(x) for x in re.findall(r"^pid (\d+)", r.stdout, re.M)], time.monotonic() - t

    def test_no_window_while_the_owner_plays(self):
        r, pids, _s = self.run_tool()
        left = {p for p, _q, _e in G.processes()} & set(pids)
        for pid in left:
            G.end_tree(pid)
        self.assertEqual((r.returncode, len(pids), left), (75, 1, set()), r.stdout + r.stderr)  # (the server only: no window)
        self.assertIn("NOT RUN: the owner is in a game (A Game.exe)", r.stdout)
        self.assertIn("cleaned", r.stdout)

    def test_a_game_that_starts_meanwhile_closes_the_window_and_ends_the_tool(self):
        for flags in (0, subprocess.CREATE_NEW_PROCESS_GROUP):  # (that one starts with Ctrl+C ignored)
            r, pids, seconds = self.run_tool("late", flags=flags)
            left = {p for p, _q, _e in G.processes()} & set(pids)
            for pid in left:
                G.end_tree(pid)
            self.assertEqual((r.returncode, len(pids), left), (75, 2, set()), r.stdout + r.stderr)
            self.assertIn("the test's window is closed", r.stdout)
            self.assertIn("cleaned", r.stdout)
            self.assertNotIn("not reached", r.stdout)
            self.assertNotIn("swallowed", r.stdout)
            self.assertEqual(r.stderr, "")
            self.assertLess(seconds, 20)

    def test_windows_answers(self):
        import os
        procs = G.processes()
        self.assertIn(os.getpid(), {p for p, _q, _e in procs})
        self.assertIn("test_owner_game", G.command_line(os.getpid()) or "")
        self.assertIsNone(G.command_line(3))
        self.assertIsInstance(G.playing(), str)

    def test_powershell_file_parses(self):
        for name in ("owner_game.ps1", "bench/run_matrix.ps1", "godot/dlss_window_test.ps1", "godot/fsr_window_test.ps1", "godot/hook_window_test.ps1"):
            code = "$e=$null;[void][System.Management.Automation.Language.Parser]::ParseFile('%s',[ref]$null,[ref]$e);$e.Count" % (TOOLS / name)
            r = subprocess.run(["powershell", "-NoProfile", "-Command", code], capture_output=True, text=True, creationflags=G.NO_WINDOW)
            self.assertEqual(r.stdout.strip(), "0", name)


class Everywhere(unittest.TestCase):
    def test_every_tool_with_a_frame_cap_asks(self):
        found = 0
        for p in sorted(TOOLS.rglob("*")):
            if p.suffix not in (".py", ".ps1") or p.name.startswith("test_") or p.name in ("frame_cap.py", "check.py"):
                continue
            if p.name == "closer_looks.py":  # (its windows are look_run.py's and planet_nauvis.py's, both of which ask)
                continue
            text = p.read_text(encoding="utf-8", errors="replace")
            if p.suffix == ".py" and re.search(r"frame_cap\.choose\(", text):
                found += 1
                self.assertIn("open_window(", text, "%s opens its window without tools/owner_game.py" % p.name)
            elif p.suffix == ".ps1" and "FpsCap" in text:
                found += 1
                self.assertTrue("Stop-IfOwnerPlaying" in text and "Start-OwnerGuard" in text, p.name)
        self.assertGreater(found, 18)


if __name__ == "__main__":
    unittest.main()
