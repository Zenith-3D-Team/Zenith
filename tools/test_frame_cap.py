#!/usr/bin/env python3
"""tools/frame_cap.py and what the window tools make of it (no window, no Godot, no Factorio)."""
from __future__ import annotations

import argparse
import contextlib
import io
import os
import pathlib
import re
import sys
import tempfile
import unittest
from unittest import mock

TOOLS = pathlib.Path(__file__).resolve().parent
sys.path[:0] = [str(TOOLS), str(TOOLS / "bench"), str(TOOLS / "bench" / "fps_caps")]
import belt_truth_compare as C  # noqa: E402
import belt_truth_run as R  # noqa: E402
import frame_cap as F  # noqa: E402

YELLOW, RED, BLUE, TURBO = sorted(C.TIERS)
# Files that start Godot and need no cap of a purpose, each with its reason (most never show a window).
NO_WINDOW = {
    "quick_belts_client.py": "a recording replayed headless at a fixed 60 frames a second of game time",
    "saves_in_place_check.py": "headless: the menu driven without a window",
    "belt_gsum_live.py": "headless", "belt_lab.py": "headless", "belt_live/lines_replay.py": "headless",
    "belt_live/walk_replay.py": "headless", "belt_live/v2/v2_cost_parity.py": "headless, fixed 60",
    "bench/fps_caps/compare.py": "the caps are what it compares", "bench/main_trim.py": "headless", "bench/world_stream.py": "headless", "bench/far_shots.py": "still pictures, no speed read from them", "bench/zoom_lod_census.py": "headless",
    "check.py": "headless", "code_health.py": "names switches", "dlss/consent_proof.ps1": "headless",
    "formal/verify_belt_v2.py": "headless", "live/building_and_planners.py": "headless", "quick_belts.py": "headless", "release/package.py": "exports, no game",
    "render_sync_check.py": "headless", "rule_enforcer.py": "names switches", "shader_compile.py": "no game: draws each shader once and ends",
    "world_facts_check.py": "headless: the menu driven without a window",
}


class Caps(unittest.TestCase):
    def test_every_purpose(self):
        for name in F.PURPOSES:
            c = F.choose(name)
            self.assertTrue(c.auto)
            self.assertIn("purpose " + name, c.text())
        self.assertEqual({n: F.choose(n).cap for n in ("look", "film", "logic", "ups", "frames", "soak", "replay")},
                         {"look": 60, "film": 60, "logic": 60, "ups": 60, "frames": 0, "soak": 60, "replay": 0})
        self.assertEqual(F.choose("look").settings_lines(), ["fps_cap=60", "vsync=false"])

    def test_belts_follow_the_tiers_by_the_comparisons_own_formula(self):
        self.assertEqual([F.belt_cap([s]) for s in (YELLOW, RED, BLUE, TURBO)], [60, 75, 113, 150])
        self.assertEqual(F.choose("belts", speeds=[YELLOW, RED]).cap, 75)
        for unknown in (None, []):
            self.assertEqual(F.choose("belts", speeds=unknown).cap, 150)
        for s in C.TIERS:  # a frame that isn't "slow" at the cap is one the comparison can measure
            self.assertLessEqual(s * 60 / F.belt_cap([s]) * F.SLOW_FRAME, C.STEP_MAX_MOTION + 1e-9)

    def test_film_draws_twice_the_clips_rate(self):
        self.assertEqual([F.choose("film", clip_fps=n).cap for n in (0, 24, 30, 60)], [60, 60, 60, 120])

    def test_asked_wins(self):
        self.assertEqual((F.choose("look", 144).cap, F.choose("look", 0).cap, F.choose("belts", 60).auto), (144, 0, False))
        self.assertEqual(F.choose("frames", given=['graphics/fps_cap=90', "vsync=false"]).settings_lines(), ["fps_cap=90", "vsync=false"])
        self.assertEqual(F.choose("frames", 30, given=["fps_cap=90"]).cap, 30)
        self.assertEqual((F.asked("auto"), F.asked("0"), F.asked("75")), ("auto", 0, 75))
        for bad in ("-1", "fast", "1.5"):
            with self.assertRaises(argparse.ArgumentTypeError):
                F.asked(bad)

    def test_help_prints(self):
        for name in F.PURPOSES:
            ap = argparse.ArgumentParser()
            F.add_argument(ap, name)
            self.assertIn("--fps-cap", ap.format_help())
            self.assertEqual(ap.parse_args([]).fps_cap, "auto")


class Settings(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = pathlib.Path(tmp.name)

    def test_a_new_file_is_a_new_players(self):
        F.write_settings(self.dir / "s.cfg", ["fps_cap=60", "vsync=false"])
        text = (self.dir / "s.cfg").read_text()
        self.assertIn("addons_off_by_default=true", text)
        self.assertIn("[graphics]\n\nfps_cap=60\nvsync=false\n", text)

    def test_replaces_only_its_own_keys(self):
        p = self.dir / "s.cfg"
        p.write_text('[graphics]\n\nfps_cap=0\nlook="cinematic"\nvsync=true\n\n[other]\n\nfps_cap=7\n')
        F.write_settings(p, ["fps_cap=60", "vsync=false"])
        text = p.read_text()
        self.assertEqual((text.count("fps_cap=60"), text.count("vsync="), text.count("fps_cap=0\n")), (1, 1, 0))
        self.assertIn('look="cinematic"', text)
        self.assertIn("[other]\n\nfps_cap=7", text)

    def test_apply(self):
        cmd = ["godot", "--path", "client", "--", "--settings-file=%s" % (self.dir / "a.cfg")]
        got = F.choose("logic").apply(cmd)
        self.assertLess(got.index("--print-fps"), got.index("--"))
        self.assertIn("fps_cap=60", (self.dir / "a.cfg").read_text())
        self.assertNotIn("--print-fps", cmd)
        F.choose("frames").apply(["godot", "--", "--settings-file=%s" % (self.dir / "b.cfg")])
        self.assertFalse((self.dir / "b.cfg").exists())  # (as shipped: nothing written)

    def test_the_owners_settings_are_copied_never_written(self):
        own = self.dir / "Godot" / "app_userdata" / "Zenith" / "settings.cfg"
        own.parent.mkdir(parents=True)
        own.write_text("[graphics]\n\nfps_cap=240\n")
        with mock.patch.object(F, "user_path", lambda p: own if str(p).startswith("user://") else pathlib.Path(p)):
            for cmd in (["godot"], ["godot", "--", "--x"]):
                got = F.choose("look").apply(cmd, copy_to=self.dir / "run" / "s.cfg")
                self.assertIn("--settings-file=%s" % (self.dir / "run" / "s.cfg").resolve().as_posix(), got)
                self.assertIn("fps_cap=60", (self.dir / "run" / "s.cfg").read_text())
            with self.assertRaises(ValueError):
                F.choose("look").apply(["godot"])
        self.assertEqual(own.read_text(), "[graphics]\n\nfps_cap=240\n")


class Results(unittest.TestCase):
    def test_line_and_verdicts(self):
        good = F.choose("ups").result(frames_ms=[16.7] * 500, ups=60.0)
        for part in ("purpose ups", "cap 60 (auto)", "V-Sync off", "frames 60 a second", "UPS 60.0", "ok"):
            self.assertIn(part, good)
        self.assertIn("INVALID: UPS 50.0", F.choose("look").result(frames_ms=[16.7] * 500, ups=50.0))
        self.assertIn("INVALID: 4.0% of the frames under the cap", F.choose("soak").result(frames_ms=[16.7] * 480 + [40.0] * 20, ups=60))
        self.assertIn("frames not measured; UPS not measured; INVALID", F.choose("logic").result())
        self.assertTrue(F.choose("look").result().endswith("ok"))  # (a picture needs one frame)
        self.assertIn("INVALID: 20 frames a second, it needs 30", F.choose("film", clip_fps=30).result(frames_ms=[50.0] * 100))

    def test_frames_from_the_log(self):
        with tempfile.TemporaryDirectory() as d:
            log = pathlib.Path(d) / "godot.log"
            log.write_text("Project FPS: 7 (142.8 mspf)\n" + "Project FPS: 60 (16.66 mspf)\nother\n" * 25 + "Project FPS: 3 (300 mspf)\n")
            self.assertEqual(F.from_log(log), {"mid": 60.0, "low": 60.0, "n": 20})
        self.assertIsNone(F.from_log("no such file"))


class Tools(unittest.TestCase):
    def test_every_file_that_starts_the_client_has_a_cap_or_a_reason(self):
        for p in sorted(TOOLS.rglob("*")):
            rel = p.relative_to(TOOLS).as_posix()
            if p.suffix not in (".py", ".ps1") or p.name.startswith("test_") or "/build" in rel:
                continue
            text = p.read_text(encoding="utf-8", errors="replace")
            starts = re.search(r"--audio-driver\"?, *\"?Dummy|Add\(\"Dummy\"\)|\"--settings-file=%s\"|f\"--settings-file=|\"--audio-driver\",\s*\"Dummy\"", text)
            if starts and rel not in NO_WINDOW and rel not in ("frame_cap.py", "test_profile.py"):
                self.assertTrue("frame_cap" in text or "FpsCap" in text, "%s opens a client window without tools/frame_cap.py: choose a purpose "
                                "(or list it in NO_WINDOW with the reason)" % rel)

    def test_belt_truth(self):
        record = R.parse(["--record", "x"])
        self.assertEqual((record.fps_cap, record.fps_auto), (60, False))
        a = R.parse([])
        self.assertEqual((a.fps_cap, a.fps_auto), (150, True))  # (every tier, until the game has told its belts)
        self.assertIsNone(R.parse(["--fixture", "x", "--fps-cap", "auto"]).fps_cap)
        self.assertEqual((R.parse(["--fps-cap", "60"]).fps_cap, R.parse(["--fps-cap", "0"]).fps_cap), (60, 0))
        self.assertIsNone(R.parse(["--fixture", "x"]).fps_cap)
        with tempfile.TemporaryDirectory() as d:
            run = R.Run(a, d, [], [])
            asked = []
            run.rects = lambda: {"r": (0, 0, 4, 4)}
            run.rc = lambda cmd, timeout=60.0: asked.append(cmd) or "speeds 0.03125,0.06250"
            with contextlib.redirect_stdout(io.StringIO()) as said:
                run._pick_cap(False)
            self.assertEqual(a.fps_cap, 75)
            self.assertIn("before, the default was 60", said.getvalue())
            self.assertIn("{{0,0},{4,4}}", asked[0])
            run.rc = lambda cmd, timeout=60.0: "error"
            with contextlib.redirect_stdout(io.StringIO()):
                run._pick_cap(False)
            self.assertEqual(a.fps_cap, 150)
            b = R.parse(["--fps-cap", "60"])
            run.a = b
            with contextlib.redirect_stdout(io.StringIO()):
                run._pick_cap(False)
            self.assertEqual(b.fps_cap, 60)

    def test_a_pc_too_slow_for_the_belts_cap_is_told_so(self):
        def said(fps, cap="auto", ups=60.0):
            with tempfile.TemporaryDirectory() as d:
                log = pathlib.Path(d) / "godot.log"
                log.write_text("Project FPS: %d (1 mspf)\n" % fps * 10, encoding="utf-8")
                return F.choose("belts", cap).result(log=log, ups=ups)
        slow = said(90)
        self.assertIn("INVALID", slow.splitlines()[0])
        self.assertIn("This PC drew 90 frames a second here, not 150. That is enough for yellow and red belts, not for blue and turbo: "
                      "run it again with --fps-cap 75", slow.splitlines()[1])
        self.assertIn("too few to judge any belt's motion", said(40))
        self.assertIn("enough for yellow and red belts: run", said(77, 100))
        self.assertEqual(len(said(149).splitlines()), 1)
        self.assertNotIn("This PC", said(150, ups=50.0))  # (the game was slow, not the picture)

    def test_belt_truth_tells_a_slow_pc_so_too(self):
        v = {"ups": {"avg": 60.0}, "fps": {"avg": 90.0, "slow_pct": 80.0}, "cap": 150}
        self.assertIn("--fps-cap 75 and judge only yellow and red", R.too_slow_for_the_cap(v))
        self.assertEqual(R.too_slow_for_the_cap(dict(v, ups={"avg": 40.0})), "")
        self.assertEqual(R.too_slow_for_the_cap(dict(v, fps={"avg": 150.0, "slow_pct": 0.0})), "")
        self.assertEqual(R.too_slow_for_the_cap(None), "")

    def test_a_tier_on_its_limit_is_not_measured(self):
        at_limit = [0.999, 1.001] * 100
        self.assertEqual(C.unmeasured([RED], 60.06)["motion"], [])  # (the middle pair alone: it depended on the run)
        self.assertEqual(C.unmeasured([YELLOW, RED], 60.06, at_limit)["motion"], ["red"])
        self.assertEqual(C.unmeasured([RED], 75, [0.8] * 95 + [1.4] * 5)["motion"], [])

    def test_walk_bench_keeps_its_defaults(self):
        import walk_bench as W
        a = W.parse_args([])
        self.assertFalse([x for x in W.settings_lines(a) if x.startswith(("fps_cap", "vsync"))])
        self.assertIn("fps_cap=0", W.settings_lines(W.parse_args(["--view", "4k-dlss"])))
        asked = W.settings_lines(W.parse_args(["--view", "4k-dlss", "--fps-cap", "60"]))
        self.assertEqual([x for x in asked if x.startswith("fps_cap")], ["fps_cap=60"])
        self.assertIn("UPS 60.0", W.cap_line(a, {"frames": [[1000 / 60.0] + [0] * 10 + [t] for t in range(100, 201)]} ).replace("59.4", "60.0"))

    def test_the_comparisons_belt_runs_know_that_the_lock_is_held(self):
        import subprocess
        import compare as P
        py = P.numpy_python()
        if subprocess.run([py, "-c", "import numpy"], capture_output=True).returncode:
            self.skipTest("no Python with numpy here")
        said = P.HELD.replace("R.main()", "0 if R.HELD_LOCK[0].held and R.C.USE_NP else 9")
        self.assertNotEqual(said, P.HELD)
        self.assertEqual(subprocess.run([py, "-c", said, str(TOOLS)], capture_output=True).returncode, 0)

    def test_the_comparison_plan(self):
        import compare as P
        todo = P.plan(4)
        self.assertEqual(len(todo), 32)
        place = lambda n, l: [i for i, s in enumerate(todo) if (s["name"], s["load"]) == (n, l)]
        self.assertEqual({sum(place(n, l)) for n, _c, _v in P.CAPS for l, _b, _s in P.LOADS}, {62})  # (a steady drift weighs the same on all)
        self.assertEqual({(s["name"], s["load"]) for s in todo[:8]}, {(n, l) for n, _c, _v in P.CAPS for l, _b, _s in P.LOADS})


if __name__ == "__main__":
    unittest.main()
