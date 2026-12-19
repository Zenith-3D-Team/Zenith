"""Unit and forensics tests for tools/belt_lab.py."""

from __future__ import annotations

import os
import pathlib
import sys
import unittest

TOOLS_DIR = pathlib.Path(__file__).resolve().parents[1]
REPO_ROOT = TOOLS_DIR.parent
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

import belt_lab


class BeltLabTests(unittest.TestCase):
    def test_rotate_lane_at_and_per_tick_lane_segs(self) -> None:
        """compile_scenario saves 'fwd' in rotate 'before' metadata, and analyze_trace uses
        _lane_at(l, t) for lane_segs, rewinds, packed-hole checks, and truth comparison."""
        scenario = {
            "name": "unit_rotate_per_tick",
            "engine": "v2",
            "ticks": 6,
            "draw_lag": 0,
            "engine_ahead": 0,
            "belts": [
                {"id": "b1", "from": [0, 0], "to": [0, 0], "dir": "E", "tier": "yellow", "fill": ["packed", "packed"]},
            ],
            "events": [
                {"at": 3, "type": "rotate", "target": "b1[0]", "to_dir": "S"},
            ],
        }
        compiled = belt_lab.compile_scenario(scenario)
        lanes = {int(k): v for k, v in compiled["lanes"].items()}
        self.assertEqual(len(lanes), 2)
        for lane in lanes.values():
            before_list = lane.get("before", [])
            self.assertEqual(len(before_list), 1)
            self.assertEqual(before_list[0]["until"], 3)
            self.assertEqual(before_list[0]["fwd"], [1, 0])  # was East before rotating South
            self.assertEqual(lane["fwd"], [0, 1])  # rotated to South at t=3
            self.assertIs(belt_lab._lane_at(lane, 2), before_list[0])
            self.assertIs(belt_lab._lane_at(lane, 3), lane)

        # Build a clean synthetic trace matching _lane_at(l, t) on every tick 0..5
        frames = []
        truth_frames = compiled["truth_frames"]
        for t in range(6):
            sim_rows = []
            drawn_rows = []
            for lk, titems in truth_frames[t].items():
                lt = belt_lab._lane_at(lanes[lk], t)
                for uid, kind, pos, stack in titems:
                    wx, wz = belt_lab._lane_world_pt(lt, pos)
                    sim_rows.append([uid, lk, pos, kind, stack])
                    drawn_rows.append([uid, kind, stack, wx, 0.16, wz, 1])
            frames.append({
                "t": t,
                "v2_lanes": len(lanes),
                "v1_lanes": 0,
                "sim": sim_rows,
                "drawn": drawn_rows,
            })

        trace = {
            "engine": "v2",
            "ticks": 6,
            "frames": frames,
            "asks": [],
            "ledger_breaks": 0,
            "block_errors": 0,
        }
        res = belt_lab.analyze_trace(compiled, trace)
        m = res["metrics"]
        self.assertEqual(m["drawn_holes"], 0, f"unexpected anomalies: {res['anomalies']}")
        self.assertEqual(m["drawn_rewinds"], 0, f"unexpected rewinds: {res['anomalies']}")
        self.assertEqual(m["phantom_moves"], 0)
        self.assertAlmostEqual(m["drawn_near_pct"], 100.0, places=2)
        self.assertAlmostEqual(m["drawn_uid_exact_pct"], 100.0, places=2)
        self.assertEqual(m["missing_item_ticks"], 0)
        self.assertEqual(m["extra_item_ticks"], 0)

    def test_v2_rejects_uid_mismatch_and_early_mine_disappearance(self) -> None:
        """v2 must fail on UID relabel mismatches (no spatial fallback) and on items vanishing
        draw_lag ticks before a mine (u < ct - 1)."""
        scenario = {
            "name": "unit_strict_v2",
            "engine": "v2",
            "ticks": 12,
            "draw_lag": 4,
            "belts": [
                {"id": "b1", "from": [0, 0], "to": [1, 0], "dir": "E", "tier": "yellow", "fill": ["packed", "empty"]},
            ],
            "events": [
                {"at": 8, "type": "mine", "target": "b1[1]"},
            ],
            "expect": {"ledger_ok": True, "max_change_missing": 0, "max_change_extra": 0},
        }
        compiled = belt_lab.compile_scenario(scenario)
        lanes = {int(k): v for k, v in compiled["lanes"].items()}
        truth_frames = compiled["truth_frames"]
        mined_k = set(compiled["mined_keys_by_tick"]["8"])

        # Case 1: items drawn at exact world positions, but two UIDs swapped on v2 -> must FAIL.
        frames_swap = []
        for t in range(12):
            sim_rows, drawn_rows = [], []
            for lk, titems in truth_frames[t].items():
                lt = belt_lab._lane_at(lanes[lk], t)
                for uid, kind, pos, stack in titems:
                    wx, wz = belt_lab._lane_world_pt(lt, pos)
                    sim_rows.append([uid, lk, pos, kind, stack])
                    draw_uid = uid + 999999 if t == 4 else uid
                    drawn_rows.append([draw_uid, kind, stack, wx, 0.16, wz, 1])
            frames_swap.append({"t": t, "v2_lanes": len(lanes), "v1_lanes": 0, "sim": sim_rows, "drawn": drawn_rows})
        res_swap = belt_lab.analyze_trace(compiled, {"engine": "v2", "ticks": 12, "frames": frames_swap, "asks": [], "ledger_breaks": 0, "block_errors": 0})
        self.assertEqual(res_swap["status"], "FAIL")
        self.assertLess(res_swap["metrics"]["drawn_uid_exact_pct"], 100.0)
        self.assertLess(res_swap["metrics"]["drawn_near_pct"], 100.0)

        # Case 2: mined belt items vanish 3 ticks early (t=5, which is u < ct - 1 = 7) -> change_windows & total missing must FAIL.
        frames_early = []
        for t in range(12):
            sim_rows, drawn_rows = [], []
            for lk, titems in truth_frames[t].items():
                lt = belt_lab._lane_at(lanes[lk], t)
                for uid, kind, pos, stack in titems:
                    wx, wz = belt_lab._lane_world_pt(lt, pos)
                    sim_rows.append([uid, lk, pos, kind, stack])
                    if not (t >= 5 and lk in mined_k):
                        drawn_rows.append([uid, kind, stack, wx, 0.16, wz, 1])
            frames_early.append({"t": t, "v2_lanes": len(lanes), "v1_lanes": 0, "sim": sim_rows, "drawn": drawn_rows})
        res_early = belt_lab.analyze_trace(compiled, {"engine": "v2", "ticks": 12, "frames": frames_early, "asks": [], "ledger_breaks": 0, "block_errors": 0})
        self.assertEqual(res_early["status"], "FAIL")
        self.assertGreater(res_early["metrics"]["missing_item_ticks"], 0)
        self.assertGreater(res_early["metrics"]["change_windows"][0]["missing_item_ticks"], 0)

    def test_forensics_gpu_zero_holes(self) -> None:
        """All 4 forensics scenarios (remove_standing, reroute_standing, rotate_standing,
        rotate_moving) run under --belt-lab-draw=gpu with 0 holes, 0 rewinds, and 100% drawn_near."""
        main_root = belt_lab.main_checkout()
        default_godot = main_root / "art-src" / "godot-build" / "out" / "4.8-clang" / "godot_editor_x86_64_console.exe"
        if "GODOT" not in os.environ and default_godot.is_file():
            os.environ["GODOT"] = str(default_godot)
        if not belt_lab.godot_path():
            self.skipTest("Godot headless binary not configured")

        for name in ("remove_standing", "reroute_standing", "rotate_standing", "rotate_moving"):
            with self.subTest(scenario=name):
                spec_path = belt_lab.resolve_scenario_path(name)
                _compiled, _trace, analysis = belt_lab.run_single_scenario(
                    spec_path,
                    engine_override="v2",
                    extra_switches=["--belt-lab-draw=gpu", "--belt-lab-frac=0.5"],
                )
                m = analysis["metrics"]
                self.assertEqual(m["drawn_holes"], 0, f"{name}: {m}")
                self.assertEqual(m["drawn_rewinds"], 0, f"{name}: {m}")
                self.assertEqual(m["missing_item_ticks"], 0, f"{name}: {m}")
                self.assertAlmostEqual(m["drawn_near_pct"], 100.0, places=2)


if __name__ == "__main__":
    unittest.main()
