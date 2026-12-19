#!/usr/bin/env python3
"""Unit tests for tools/belt_truth_session.py (which runs of a --compare / --repeat command can share one client) and the
session helpers in belt_truth_run.py / belt_truth_fixture.py. Pure Python, no game, no window."""
import argparse
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import belt_truth_fixture as F  # noqa: E402
import belt_truth_run as R  # noqa: E402
import belt_truth_session as S  # noqa: E402


class SessionPlan(unittest.TestCase):
    def test_live_table_read_from_the_client(self):
        ids = S.live_ids()
        self.assertIn("early_stop", ids)
        self.assertIn("predict", ids)
        self.assertTrue(S.HELLO_IDS <= set(ids), S.HELLO_IDS - set(ids))
        self.assertEqual(S.flag_table()["--belt-draw-early-stop"], "early_stop")
        self.assertNotIn("--belt-verify-predict", S.flag_table(hello=False))  # (a fixture can't answer a changed hello)
        self.assertEqual(S.flag_table()["--belt-verify-predict"], "predict")

    def test_classify(self):
        self.assertEqual(S.classify("--belt-draw-early-stop=off"), ("live", "early_stop", "off"))
        self.assertEqual(S.classify("--belt-draw-early-stop"), ("live", "early_stop", "on"))
        self.assertEqual(S.classify("--belt-draw-early-stop=on"), ("live", "early_stop", "on"))
        self.assertEqual(S.classify("--belt-draw-early-stop=3")[0], "fixed")
        self.assertEqual(S.classify("--belt-engine=v2")[0], "fixed")
        self.assertIn("hello", S.classify("--belt-verify-predict", hello=False)[1])
        self.assertEqual(S.classify("--belt-verify-predict"), ("live", "predict", "on"))

    def test_all_live_is_one_session(self):
        pl = S.plan([("A1", []), ("B1", ["--belt-draw-early-stop=off"]), ("A2", []), ("B2", ["--belt-draw-early-stop=off"])],
                    "shared", extra=["--x"])
        self.assertEqual(pl["groups"], [[0, 1, 2, 3]])
        self.assertEqual(pl["common"], ["--x"])
        self.assertEqual(pl["passes"][0]["live"], [("early_stop", "default")])  # (A undoes what B set)
        self.assertEqual(pl["passes"][1]["live"], [("early_stop", "off")])

    def test_hello_switches_rejoin_live_and_restart_in_a_fixture(self):
        sides = [("A1", []), ("B1", ["--belt-verify-predict"]), ("A2", []), ("B2", ["--belt-verify-predict"])]
        pl = S.plan(sides, "shared")
        self.assertEqual(pl["groups"], [[0, 1, 2, 3]])
        self.assertEqual([p["rejoin"] for p in pl["passes"]], [False, True, True, True])  # (A2 undoes B1's hello)
        self.assertIn("joins the server again", "\n".join(S.describe(pl)))
        fx = S.plan(sides, "shared", hello=False)
        self.assertEqual(fx["groups"], [[0, 2], [1, 3]])

    def test_a_plain_live_switch_never_rejoins(self):
        pl = S.plan([("A", []), ("B", ["--belt-draw-early-stop=off"])], "shared")
        self.assertEqual([p["rejoin"] for p in pl["passes"]], [False, False])

    def test_common_switches_stay_on_the_command_line(self):
        pl = S.plan([("A", ["--keep"]), ("B", ["--keep", "--belt-draw-early-stop=off"])], "shared")
        self.assertEqual(pl["common"], ["--keep"])

    def test_a_fixed_switch_splits_sessions_and_says_why(self):
        pl = S.plan([("A1", []), ("B1", ["--belt-engine=v2"]), ("A2", []), ("B2", ["--belt-engine=v2"])], "shared")
        self.assertEqual(pl["groups"], [[0, 2], [1, 3]])
        text = "\n".join(S.describe(pl))
        self.assertIn("--belt-engine=v2", text)
        self.assertIn("session 2", text)

    def test_per_run_is_the_old_way(self):
        pl = S.plan([("A", []), ("B", ["--belt-draw-early-stop=off"])], "per-run")
        self.assertEqual(pl["groups"], [[0], [1]])
        self.assertIn("per-run", S.describe(pl)[0])

    def test_session_mode(self):
        a = argparse.Namespace(session="shared", toggles=[], keep_stream=False, bridge_stats=False, client_early="off")
        self.assertEqual(R.session_mode(a, 4), ("shared", ""))
        self.assertEqual(R.session_mode(a, 1)[0], "per-run")
        a.toggles = [{"t": 1}]
        self.assertEqual(R.session_mode(a, 4)[0], "per-run")
        a.toggles = []
        a.session = "per-run"
        self.assertEqual(R.session_mode(a, 4)[0], "per-run")


class FixturePassCommands(unittest.TestCase):
    def test_pass_commands(self):
        a = argparse.Namespace(shot_every=4.0)
        lines, segs = F._pass_commands(a, {}, pathlib.Path("o"), "A2", [], {"x": (0, 0, 1, 1)}, {"A": (1000, 1240)})
        self.assertEqual(lines[0], "rects\t0,0,1,1")
        self.assertIn("at\t880\tlog\ton", lines)
        self.assertIn("at\t1270\tlog\toff", lines)
        self.assertEqual(segs, [["s0 (start)", -1]])

    def test_log_has(self):
        with tempfile.TemporaryDirectory() as d:
            p = pathlib.Path(d) / "log.jsonl"
            p.write_text('{"hello": 1}\n{"f": 3, "restart": true}\n', encoding="utf-8")
            self.assertEqual(F._log_has(p, "restart"), {"restart": True, "f": 3})
            self.assertIsNone(F._log_has(p, "nothing"))
            self.assertIsNone(F._log_has(p.with_name("none"), "restart"))


class TrackGround(unittest.TestCase):
    def test_station_clear_areas_do_not_overlap(self):
        """Every BT.clear(x0, y0, x1, y1) of the track is its station's own ground: a later station's clear must not
        wipe an earlier one's belts (station E's rows once ran through station R's underground)."""
        import re
        src = (pathlib.Path(__file__).resolve().parent / "belt_truth_track.py").read_text(encoding="utf-8")
        rects = [tuple(int(v) for v in m.groups()) + (src.count("\n", 0, m.start()) + 1,)
                 for m in re.finditer(r"^BT\.clear\((-?\d+), (-?\d+), (-?\d+), (-?\d+)\)", src, re.M)]
        self.assertGreaterEqual(len(rects), 6)
        for i, a in enumerate(rects):
            for b in rects[i + 1:]:
                over = a[0] <= b[2] and b[0] <= a[2] and a[1] <= b[3] and b[1] <= a[3]
                self.assertFalse(over, "clear areas overlap: line %d %s and line %d %s" % (a[4], a[:4], b[4], b[:4]))


if __name__ == "__main__":
    unittest.main()
