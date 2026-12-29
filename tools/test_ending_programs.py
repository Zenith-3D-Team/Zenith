#!/usr/bin/env python3
"""No tool and no script ends "program" 0, -1 or below: off Windows such a number means a whole group of programs, or every
one the user has. Nothing is ended here: the calls that would are stand-ins.

    python tools/test_ending_programs.py
"""
import os
import pathlib
import re
import subprocess
import sys
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parent.parent
TOOLS = ROOT / "tools"
LAUNCHER = ROOT / "launcher" / "tools"  # (not in the public source)
sys.path[:0] = [str(TOOLS), str(TOOLS / "bench" / "soak"), str(LAUNCHER)]

OWN = "OS.get_process_id()"
# Where a number is looked at before it is used, in the same function.
GUARDED = {"client/scripts/menu/programs.gd": 1, "client/scripts/menu/boot.gd": 2, "client/scripts/menu/game_swap.gd": 1,
           "client/scripts/menu/perf_game.gd": 1, "launcher/app/tests/logs_test.gd": 1, "launcher/app/tests/video_player_test.gd": 1,
           "launcher/app/scripts/core/factorio_run.gd": 2, "launcher/app/scripts/core/self_update.gd": 1}


class NoSuchProgram(unittest.TestCase):
    def nothing_ended(self, end, *more) -> None:
        for windows in (True, False):
            for pid in (0, -1, -7):
                with self.subTest(pid=pid, windows=windows), mock.patch.object(subprocess, "run") as run, \
                        mock.patch.object(os, "kill") as kill, mock.patch.object(os, "killpg", create=True) as group, \
                        mock.patch.object(sys, "platform", "win32" if windows else "linux"):
                    run.return_value.stdout = ""
                    end(pid, *more)
                    self.assertEqual([c.args for c in [*run.call_args_list, *kill.call_args_list, *group.call_args_list]], [])

    def test_tools(self) -> None:
        import belt_view_check
        import owner_game
        import own_server
        import saves_in_place_check
        self.nothing_ended(belt_view_check.kill_tree)
        self.nothing_ended(owner_game.end_tree)
        self.nothing_ended(own_server.end, 1)
        self.nothing_ended(saves_in_place_check.end_now)

    def test_soak(self) -> None:
        import soak
        self.nothing_ended(soak.kill_tree)

    @unittest.skipUnless(LAUNCHER.is_dir(), "the launcher's tools aren't in the public source")
    def test_launcher_tools(self) -> None:
        import real_saves
        self.nothing_ended(real_saves.kill)

    def test_scripts(self) -> None:
        """A script ends itself, or goes through programs.gd stop(), which knows those numbers."""
        bare: dict[str, list[str]] = {}
        for folder in ("client/scripts", "client/tests", "launcher/app"):
            for path in (ROOT / folder).rglob("*.gd"):
                for line in path.read_text(encoding="utf-8").splitlines():
                    code = line.split("#")[0]
                    if re.search(r"\bOS\.kill\(", code) and f"OS.kill({OWN})" not in code:
                        bare.setdefault(path.relative_to(ROOT).as_posix(), []).append(line.strip())
        left = {name: lines for name, lines in bare.items() if len(lines) > GUARDED.get(name, 0)}
        self.assertEqual(left, {})


if __name__ == "__main__":
    unittest.main()
