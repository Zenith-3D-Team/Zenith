"""Offline Belt v2 clock, view and material checks on a tiny stationary recording."""
import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import belt_replay_audit as A  # noqa: E402
import belt_truth_compare as C  # noqa: E402


class SharedWindow(unittest.TestCase):
    def setUp(self):
        self.an = SimpleNamespace(t_lo=100, t_hi=106, rects={"save": (0, 0, 1, 2)},
                                  frames=[(f, f, (-1, -1, 2, 3), [], 0) for f in range(100, 106)])
        self.clocks = {f: (None, f - 1) for f in range(100, 106)}

    def window(self):
        return A.shared_window(self.an, self.clocks, (0.5, 1))

    def test_camera_must_cover_entire_requested_box(self):
        for view in (None, [], (0, 0, 0, 2), (0, 0, float("nan"), 2), (0, 0, 0.9, 2), (5, 6, 7, 8)):
            with self.subTest(view=view), self.assertRaises(ValueError):
                self.an.frames[3] = (103, 103, view, [], 0)
                self.window()

    def test_station_must_be_inside_request(self):
        with self.assertRaises(ValueError):
            A.shared_window(self.an, self.clocks, (5, 1))

    def test_trim_only_edges_and_keep_missing_live_clock_unknown(self):
        self.clocks[105] = (None, 105.5)
        window = self.window()
        self.assertEqual((window["first"], window["last"], window["samples"]), (101, 104, 4))
        self.assertIsNone(window["live_lag"])
        self.assertEqual(window["live_samples"], 0)

    def test_do_not_join_across_a_missing_frame_or_clock(self):
        for tick in (None, 99, float("nan")):
            with self.subTest(tick=tick), self.assertRaises(ValueError):
                self.clocks[103] = (None, tick)
                self.window()
        del self.an.frames[3]
        with self.assertRaises(ValueError):
            self.window()

    def test_require_enough_shared_frames_for_a_gap(self):
        self.an.frames = self.an.frames[:C.JOINT_MIN_FRAMES]
        with self.assertRaises(ValueError):
            self.window()

    def test_rewrite_origins_do_not_count_as_moves(self):
        # Multiple affected pieces can share a read. Another piece may be corrected
        # by a wall pulse on the same tick. Legacy logs have no source information.
        change = [100, 10, 12, 0, 1, 1, 9, 64, 9, 0]
        header = [100, 8, -1, 1, 0, 0]
        wall = [100, 6, -1, 2, 0, 0]
        rows = C.parse_rewrites(header + change + change + wall + change)
        self.assertEqual([r["source_key"] for r in rows], [8, 8, 6])
        self.assertEqual([r["source_type"] for r in rows], ["read", "read", "wall"])
        self.assertNotIn("source_key", C.parse_rewrites(change)[0])
        self.assertEqual(C.parse_rewrites(header + change[:-1]), [])

    def test_drawn_mode_keeps_original_reference_for_audit_only(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "client_draw.jsonl"
            path.write_text(json.dumps(dict(f=1, t=102, tc=109, points_tick=102, k=[])), encoding="utf-8")
            self.assertEqual(C.read_client(path, point_clocks={})[0][0][1], 109)
            self.assertEqual(C.read_client(path)[0][0][1], 102)

    def test_point_clock_does_not_fall_back_to_presentation_or_target(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "client_draw.jsonl"
            row = dict(f=1, t=110, t2=[104], requested=105, g=124, k=[])
            path.write_text(json.dumps(row) + "\n" + json.dumps(dict(row, f=2, points_tick=102)), encoding="utf-8")
            clocks = {}
            frames, *_ = C.read_client(path, point_clocks=clocks)
            self.assertEqual(clocks, {1: (124, None), 2: (124, 102)})
            self.assertEqual([frame[1] for frame in frames], [110, 110])


def make_capture(path):
    # A held mixed row, a moving steel row and one outside the requested box.
    (path / "run.json").write_text(json.dumps({
        "stations": {"save": {"at": [0.5, 1]}}, "rects": {"save": [0, 0, 1, 2]},
        "segments": [["all", -1]],
    }), encoding="utf-8")
    (path / "report.json").write_text('{"valid":true,"pass":false,"rows":[{"valid":true}]}', encoding="utf-8")
    lines, ids = [], []
    for j, names in enumerate(((1, 1, 1, 2), (3,) * 4, (4,) * 4), 1):
        y = 64 + (j - 1) * 256
        lines.append([j, j, 1, 1, 1, 6 / 256, "transport-belt", "transport-belt", [256, y, 0, y]])
        for i, name in enumerate(names):
            ids.extend((10 * j + i, name, 1))
    (path / "bt_save_lanes.json").write_text(json.dumps({"lines": lines}), encoding="utf-8")
    with (path / "bt_save_truth.jsonl").open("w", encoding="utf-8") as truth:
        for t in range(100, 107):
            data = []
            for j in (1, 2, 3):
                data.extend((j, 4))
                for i in range(4):
                    data.extend((10 * j + i, 256 - (8 + i * 64 + (t - 100) * 6)))
            print(json.dumps(dict(t=t, l=data, u=ids if t == 100 else [])), file=truth)
        print(json.dumps(dict(done=True, names=["copper", "iron", "steel", "coal"])), file=truth)

    # Only t=103..105 and points_tick=100..102 have both clocks inside the truth interval.
    with (path / "client_draw.jsonl").open("w", encoding="utf-8") as log:
        for t in range(100, 107):
            steel = [v for i in range(4) for v in (8 + 64 * i + 6 * (t - 103), 320)]
            kinds = [["copper", 0, 1, [8, 64, 72, 64, 136, 64]], ["iron", 0, 1, [200, 64]],
                     ["steel", 0, 1, steel]]
            print(json.dumps(dict(f=t + 20, t=t, g=t + 14, points_tick=t - 3, t2=[t - 1],
                                  vr=[-1, -1, 2, 3], k=kinds)), file=log)


class ReplayAudit(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name)
        make_capture(self.path)

    def test_no_numpy_is_an_explicit_error(self):
        with patch.object(C, "USE_NP", False):
            self.assertIn("numpy", A.audit(self.path)["error"].lower())
            with self.assertRaisesRegex(ValueError, "NumPy"):
                C.matched_bus_diagnostic(None, None, {}, detailed=True)

    @unittest.skipUnless(C.USE_NP, "Detailed replay requires NumPy")
    def test_reject_invalid_timing_and_walking_recordings(self):
        report = self.path / "report.json"
        original = report.read_text(encoding="utf-8")
        report.write_text('{"valid":true,"rows":[{"valid":false}]}', encoding="utf-8")
        self.assertIn("timing", A.audit(self.path)["error"])
        report.write_text(original, encoding="utf-8")
        path = self.path / "run.json"
        info = json.loads(path.read_text(encoding="utf-8"))
        info["stations"]["save"]["walk"] = True
        path.write_text(json.dumps(info), encoding="utf-8")
        self.assertIn("stationary", A.audit(self.path)["error"])

    @unittest.skipUnless(C.USE_NP, "Detailed replay requires NumPy")
    def test_four_scores_share_exact_frames_and_preserve_source(self):
        before = {p.name: p.read_bytes() for p in self.path.iterdir()}
        result = A.rescore(self.path)
        self.assertEqual(result["source_status"], "FAIL")
        self.assertEqual(before, {p.name: p.read_bytes() for p in self.path.iterdir()})
        self.assertEqual(result["frames"], 3)
        window = result["window"]
        self.assertEqual((window["first"], window["last"], window["samples"]), (123, 125, 3))
        self.assertEqual((window["reference_lag"], window["live_lag"]), (3, 17))
        for key, count, pct in (("view", 36, 0), ("inner", 24, 0), ("aligned", 36, 200 / 3), ("draw", 24, 100)):
            with self.subTest(score=key):
                self.assertEqual(result[key]["game_items"], count)
                self.assertAlmostEqual(result[key]["strict_pct"], pct)
        self.assertEqual(result["outside_item_frames"], 12)

    @unittest.skipUnless(C.USE_NP, "Detailed replay requires NumPy")
    def test_mixed_chain_motion_and_full_lane_gaps(self):
        scores = A.rescore(self.path)
        self.assertEqual(scores["draw"]["materials"], {
            "copper": {"moving": 6, "frozen": 6}, "iron": {"moving": 2, "frozen": 2},
            "steel": {"moving": 8, "frozen": 0},
        })
        self.assertEqual(scores["draw"]["frozen_pct"], 50)
        self.assertEqual(scores["draw"]["gaps"], 0)
        self.assertEqual(scores["aligned"]["materials"]["coal"]["gaps"], 4)
        self.assertEqual(scores["aligned"]["gaps"], 4)

    @unittest.skipUnless(C.USE_NP, "Detailed replay requires NumPy")
    def test_totally_missing_drawing_is_still_evidence(self):
        path = self.path / "client_draw.jsonl"
        lines = [json.dumps(dict(json.loads(line), k=[])) for line in path.read_text().splitlines()]
        path.write_text("\n".join(lines), encoding="utf-8")
        score = A.rescore(self.path)["draw"]
        self.assertEqual((score["drawn_pct"], score["gaps"]), (0, 8))
        self.assertIsNone(score["frozen_pct"])
        self.assertEqual(score["materials"]["steel"]["gaps"], 4)

    @unittest.skipUnless(C.USE_NP, "Detailed replay requires NumPy")
    def test_empty_truth_inside_request_is_invalid(self):
        path = self.path / "run.json"
        info = json.loads(path.read_text())
        info["rects"]["save"] = [0, 0.9, 1, 1.1]
        path.write_text(json.dumps(info), encoding="utf-8")
        self.assertIn("no game items", A.audit(self.path)["error"])


if __name__ == "__main__":
    unittest.main()
