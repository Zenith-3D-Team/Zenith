#!/usr/bin/env python3
"""tools/profile_log.py against a game that doesn't always answer, and the soak's result line (no game, no window)."""
from __future__ import annotations

import contextlib
import io
import json
import os
import pathlib
import sys
import tempfile
import types
import unittest
from unittest import mock

TOOLS = pathlib.Path(__file__).resolve().parent
sys.path[:0] = [str(TOOLS), str(TOOLS / "bench" / "soak")]
import frame_cap  # noqa: E402
import profile_log as P  # noqa: E402
import soak  # noqa: E402


class Game:
    """A clock, and a game at 60 ticks a second that answers nothing while `silent` says so."""

    def __init__(self, silent=lambda t: False):
        self.t, self.silent, self.on = 1000.0, silent, False

    def sleep(self, s):
        self.t += s

    def run(self, command, **_kw):
        if self.silent(self.t):
            self.t += 10.0
            raise TimeoutError("timed out")
        if command == "/f3d-profile":
            self.on = not self.on
            return "Zenith profiling " + ("on" if self.on else "off")
        if command == "/f3d-status":
            return "[Zenith] poll: Duration: 0.25ms per tick"
        return "1" if "game.tick" not in command else str(int((self.t - 1000.0) * 60))


def log(game, minutes):
    with tempfile.TemporaryDirectory() as d:
        out = pathlib.Path(d) / "ups.jsonl"
        (pathlib.Path(d) / "pw").write_text("x")
        clock = types.SimpleNamespace(time=lambda: game.t, sleep=game.sleep)
        with mock.patch.object(P, "time", clock), mock.patch.object(P.rcon, "run", game.run), contextlib.redirect_stderr(io.StringIO()):
            try:
                P.main([str(out), "--password-file", str(pathlib.Path(d) / "pw"), "--minutes", str(minutes)])
                end = ""
            except SystemExit as e:
                end = str(e)
        return [json.loads(line) for line in out.read_text().splitlines()] if out.exists() else [], end


class ProfileLog(unittest.TestCase):
    def test_a_busy_game_does_not_end_it(self):
        game = Game(lambda t: 1060 <= t < 1100 or t < 1015)
        rows, end = log(game, 3)
        self.assertEqual(end, "")
        self.assertGreater(rows[-1]["unix"], 1170)
        self.assertTrue(all(abs(r["ups"] - 60) < 0.5 for r in rows[1:]), rows)
        self.assertGreater(max(b["unix"] - a["unix"] for a, b in zip(rows, rows[1:])), 40)
        self.assertFalse(game.on)  # (off again at the end)

    def test_a_game_that_is_gone_ends_it(self):
        game = Game(lambda t: t > 1050)
        rows, end = log(game, 600)
        self.assertIn("no answer", end)
        self.assertLess(game.t, 1050 + P.GIVE_UP + 60)
        self.assertTrue(rows)


class SoakLine(unittest.TestCase):
    def line(self, ups):
        with tempfile.TemporaryDirectory() as d:
            frames = os.path.join(d, "frames.jsonl")
            pathlib.Path(frames).write_text("".join(json.dumps(r) + "\n" for r in [
                {"k": "sum", "phase": "join", "unix": 100.0, "frames": [900] * 9},
                {"k": "sum", "phase": "stand@1", "unix": 200.0, "frames": [167] * 500}]))
            pathlib.Path(d, "ups.jsonl").write_text("".join(json.dumps({"unix": u, "ups": v}) + "\n" for u, v in ups))
            return soak.Session.cap_line(types.SimpleNamespace(dir=d, cap=frame_cap.choose("soak")), frames)

    def test_loading_does_not_count(self):
        self.assertIn("UPS 60.0; ok", self.line([(90.0, 3.0), (105.0, 20.0), (120.0, 60.0), (130.0, 60.0)]))

    def test_nothing_measured_in_play_is_said(self):
        line = self.line([(80.0, 7.5), (90.0, 7.5)])
        self.assertIn("not measured in play", line)
        self.assertIn("not a valid run", line)


if __name__ == "__main__":
    unittest.main()
