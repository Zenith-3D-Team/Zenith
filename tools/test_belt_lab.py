#!/usr/bin/env python3
"""Unit and headless Godot end-to-end tests for tools/belt_lab.py."""
from __future__ import annotations

import contextlib
import io
import json
import pathlib
import sys
import tempfile
import unittest

TOOLS_DIR = pathlib.Path(__file__).resolve().parent
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

import belt_lab  # noqa: E402


class TestBeltLabUnit(unittest.TestCase):
    def test_normalize_argv_switches_dash(self) -> None:
        raw = ["splitter_priority_deadend", "--switches", "--belt-v2-patch=off", "--ticks", "60"]
        norm = belt_lab._normalize_argv(raw)
        self.assertEqual(
            norm,
            ["splitter_priority_deadend", "--switches=--belt-v2-patch=off", "--ticks", "60"],
        )

    def test_compile_directions_curves_splitters_and_set(self) -> None:
        spec = {
            "name": "unit_mix",
            "ticks": 20,
            "draw_lag": 2,
            "update_every": 6,
            "belts": [
                {"id": "b_e", "from": [0, 0], "length": 2, "dir": "E", "fill": ["copper", "empty"]},
                {"id": "b_s", "from": [4, 0], "length": 1, "dir": "S", "fill": ["empty", "iron"]},
                {"id": "b_w", "from": [6, 4], "length": 1, "dir": "W", "fill": "empty"},
                {"id": "b_n", "from": [8, 4], "length": 1, "dir": "N", "fill": "empty"},
            ],
            "curves": [
                {"id": "cv1", "at": [2, 0], "from_dir": "E", "to_dir": "S", "fill": "empty"},
            ],
            "splitters": [
                {
                    "id": "sp1",
                    "at": [10, 0],
                    "dir": "E",
                    "tier": "yellow",
                    "in_prio": "none",
                    "out_prio": "right",
                    "filter": "iron",
                }
            ],
            "events": [],
        }
        belt_lab.apply_set_override(spec, "splitters.sp1.in_prio=left")
        belt_lab.apply_set_override(spec, "belts.b_e.tier=red")
        self.assertEqual(spec["splitters"][0]["in_prio"], "left")
        self.assertEqual(spec["belts"][0]["tier"], "red")

        comp = belt_lab.compile_scenario(spec)
        refs = comp["refs"]
        lanes = {int(k): v for k, v in comp["lanes"].items()}

        # E/S/W/N forward unit vectors and red step
        be_tiles = refs["runs"]["b_e"]
        self.assertEqual(len(be_tiles), 2)
        self.assertEqual(lanes[be_tiles[0]["lanes"][0]]["fwd"], [1, 0])
        self.assertEqual(lanes[be_tiles[0]["lanes"][0]]["step"], 16)
        self.assertEqual(lanes[refs["runs"]["b_s"][0]["lanes"][0]]["fwd"], [0, 1])
        self.assertEqual(lanes[refs["runs"]["b_w"][0]["lanes"][0]]["fwd"], [-1, 0])
        self.assertEqual(lanes[refs["runs"]["b_n"][0]["lanes"][0]]["fwd"], [0, -1])

        # Curve length asymmetry (right turn: left lane 295, right lane 106)
        cv_lanes = refs["curves"]["cv1"]["lanes"]
        self.assertEqual(lanes[cv_lanes[0]]["kind"], belt_lab.K_CURVE)
        self.assertEqual(lanes[cv_lanes[0]]["len"], 295)
        self.assertEqual(lanes[cv_lanes[1]]["len"], 106)

        # Splitter 8 lanes, len 179 (in) / 128 (out), extra = 1 + 3*2 + 9*2 = 25
        sp_lanes = refs["splitters"]["sp1"]["lanes"]
        self.assertEqual(len(sp_lanes), 8)
        for idx in range(4):
            self.assertEqual(lanes[sp_lanes[idx]]["kind"], belt_lab.K_SPLIT_IN)
            self.assertEqual(lanes[sp_lanes[idx]]["len"], 179)
            self.assertEqual(lanes[sp_lanes[idx]]["extra"], 25)
        for idx in range(4, 8):
            self.assertEqual(lanes[sp_lanes[idx]]["kind"], belt_lab.K_SPLIT_OUT)
            self.assertEqual(lanes[sp_lanes[idx]]["len"], 128)
            self.assertEqual(lanes[sp_lanes[idx]]["extra"], 25)

    def test_analyze_trace_detectors_and_no_false_holes(self) -> None:
        spec = {
            "name": "synth_detect",
            "ticks": 3,
            "draw_lag": 0,
            "belts": [
                {"id": "b1", "from": [0, 0], "length": 1, "dir": "E", "fill": ["packed", "empty"]},
            ],
            "watch_static": [{"target": "b1", "after_tick": 0}],
            "expect": {},
        }
        comp = belt_lab.compile_scenario(spec)
        k1, _k2 = comp["refs"]["runs"]["b1"][0]["lanes"]

        # Override truth_frames: t=0,1 packed (4 items), t=2 sparse with feed gap [24, 88, 223]
        comp["truth_frames"] = [
            {k1: [[1, 1, 0, 1], [2, 1, 64, 1], [3, 1, 128, 1], [4, 1, 192, 1]]},
            {k1: [[1, 1, 0, 1], [2, 1, 64, 1], [3, 1, 128, 1], [4, 1, 192, 1]]},
            {k1: [[1, 1, 24, 1], [2, 1, 88, 1], [4, 1, 223, 1]]},
        ]
        # Synthetic trace:
        # t=0: normal packed (all 4 drawn on lane k1)
        # t=1: uid 1 sim_rewind (0 -> 8) & phantom_move, Y pop 5mm, AND missing item #3 -> real drawn_hole!
        # t=2: sparse feed gap [24, 88, 223] (only 3 items in both sim and drawn) -> MUST NOT flag drawn_hole
        trace = {
            "engine": "v2",
            "ledger_breaks": 0,
            "block_errors": 0,
            "asks": [],
            "frames": [
                {
                    "t": 0,
                    "v2_lanes": 2,
                    "v1_lanes": 0,
                    "sim": [[1, k1, 0, 0, 0], [2, k1, 64, 0, 0], [3, k1, 128, 0, 0], [4, k1, 192, 0, 0]],
                    "drawn": [
                        [1, 0, 0.0, 1.0, 0.160, 0.2656, 1],
                        [2, 0, 64.0, 0.75, 0.160, 0.2656, 1],
                        [3, 0, 128.0, 0.50, 0.160, 0.2656, 1],
                        [4, 0, 192.0, 0.25, 0.160, 0.2656, 1],
                    ],
                },
                {
                    "t": 1,
                    "v2_lanes": 2,
                    "v1_lanes": 0,
                    "sim": [[1, k1, 8, 0, 0], [2, k1, 64, 0, 0], [3, k1, 128, 0, 0], [4, k1, 192, 0, 0]],
                    "drawn": [
                        [1, 0, 8.0, 0.96, 0.165, 0.2656, 1],
                        [2, 0, 64.0, 0.75, 0.160, 0.2656, 1],
                        [4, 0, 192.0, 0.25, 0.160, 0.2656, 1],
                    ],
                },
                {
                    "t": 2,
                    "v2_lanes": 2,
                    "v1_lanes": 0,
                    "sim": [[1, k1, 24, 0, 0], [2, k1, 88, 0, 0], [4, k1, 223, 0, 0]],
                    "drawn": [
                        [1, 0, 24.0, 0.90, 0.160, 0.2656, 1],
                        [2, 0, 88.0, 0.65, 0.160, 0.2656, 1],
                        [4, 0, 223.0, 0.125, 0.160, 0.2656, 1],
                    ],
                },
            ],
        }
        anal = belt_lab.analyze_trace(comp, trace)
        m = anal["metrics"]
        self.assertGreaterEqual(m["sim_rewinds"], 1)
        self.assertGreaterEqual(m["phantom_moves"], 1)
        self.assertAlmostEqual(m["max_y_pop_mm"], 5.0, places=2)
        self.assertEqual(m["drawn_holes"], 1)  # Only t=1 hole, NOT t=2 sparse feed gap!


class TestBeltLabBuildCompile(unittest.TestCase):
    def test_build_event_loads_lane_and_neighbours(self) -> None:
        spec = {
            "name": "unit_build", "ticks": 20, "draw_lag": 2, "update_every": 6, "sample": "live",
            "belts": [{"id": "m", "from": [0, 0], "length": 4, "dir": "E", "fill": "empty"}],
            "events": [{"type": "build", "target": "m[2]", "at": 10}],
        }
        comp = belt_lab.compile_scenario(spec)
        refs = comp["refs"]
        new_keys = refs["runs"]["m"][2]["lanes"]
        up_keys = refs["runs"]["m"][1]["lanes"]
        down_keys = refs["runs"]["m"][3]["lanes"]
        lm0 = comp["events_by_tick"]["0"][0]["lm"]
        self.assertNotIn(new_keys[0], lm0[0::12])
        ev = comp["events_by_tick"]["10"][0]
        self.assertEqual(sorted(set(ev["lm"][0::12])), sorted(new_keys + up_keys))
        self.assertEqual(sorted(ev["sl_truth"]), sorted(new_keys + up_keys + down_keys))
        self.assertEqual(comp["sample"], "live")
        self.assertEqual(comp["change_ticks"], [10])

    def test_out_edge_emits_ew_or_sl_truth_only_when_moving(self) -> None:
        # Moving out_edge lane: emits ew while front advances uniformly, sl_truth when item leaves, and nothing once standing empty.
        spec_mv = {
            "name": "unit_out_edge_mv", "ticks": 48, "draw_lag": 0, "update_every": 6,
            "belts": [{"id": "m", "from": [0, 0], "length": 1, "dir": "E", "fill": [[[192, "copper"]], "empty"], "out_edge": True}],
            "events": [],
        }
        comp_mv = belt_lab.compile_scenario(spec_mv)
        k1, _k2 = comp_mv["refs"]["runs"]["m"][0]["lanes"]
        uid1 = comp_mv["events_by_tick"]["0"][0]["sl"][3]
        self.assertEqual(comp_mv["events_by_tick"]["6"][0]["ew"], [k1, 6, uid1, 144])
        self.assertEqual(comp_mv["events_by_tick"]["24"][0]["ew"], [k1, 24, uid1, 0])
        self.assertEqual(comp_mv["events_by_tick"]["30"][0]["sl_truth"], [k1])
        self.assertNotIn("36", comp_mv["events_by_tick"])
        self.assertNotIn("42", comp_mv["events_by_tick"])

        # Standing out_edge lane (off=True): emits no ew or sl_truth on update ticks.
        spec_st = {
            "name": "unit_out_edge_st", "ticks": 24, "draw_lag": 0, "update_every": 6,
            "belts": [{"id": "m", "from": [0, 0], "length": 1, "dir": "E", "fill": ["packed", "empty"], "out_edge": True, "off": True}],
            "events": [],
        }
        comp_st = belt_lab.compile_scenario(spec_st)
        for tk in ("6", "12", "18"):
            self.assertNotIn(tk, comp_st["events_by_tick"])


class TestBeltLabReference(unittest.TestCase):
    """The reference stepper's input priority, as measured on Factorio 2.1 (tools/belt_live/v2/inprio_measure.py)."""

    def _truth_at(self, comp: dict, t: int, sp_slot: int) -> list[int]:
        key = comp["refs"]["splitters"]["sp1"]["lanes"][sp_slot]
        frame = comp["truth_frames"][t]
        return sorted(int(r[2]) for r in (frame.get(key) or frame.get(str(key)) or []))

    def test_priority_input_squeezes_into_full_output(self) -> None:
        spec = json.loads(belt_lab.resolve_scenario_path("splitter_priority_deadend").read_text(encoding="utf-8"))
        plain = belt_lab.compile_scenario(json.loads(json.dumps(spec)))
        belt_lab.apply_set_override(spec, "splitters.sp1.in_prio=left")
        left = belt_lab.compile_scenario(spec)
        # lane slots 4..7 are the outputs (lines 5-8): full ([0, 64]) and standing; with priority the left input's
        # front goes in at the very back (127, 63 behind the standing item), one output after the other
        outs = [self._truth_at(left, 12, k) for k in range(4, 8)]
        self.assertEqual(outs, [[0, 64, 127]] * 4)
        self.assertEqual([self._truth_at(plain, 12, k) for k in range(6, 8)], [[0, 64]] * 2)
        # the squeezed item is held where it went in (never pushed back to 128)
        self.assertEqual([self._truth_at(left, 60, k) for k in range(6, 8)], [[0, 64, 127]] * 2)


class TestBeltLabGodotE2E(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        if not belt_lab.godot_path():
            raise unittest.SkipTest("Godot binary not found")

    def test_all_starter_scenarios_pass_v2(self) -> None:
        paths = sorted(belt_lab.SCENARIOS_DIR.glob("*.json"))
        self.assertGreaterEqual(len(paths), 4)
        for p in paths:
            with self.subTest(scenario=p.stem):
                _comp, _trace, anal = belt_lab.run_single_scenario(p)
                self.assertEqual(anal["status"], "PASS", f"{p.stem} failed: {anal['failures']} / {anal['anomalies'][:5]}")
                m = anal["metrics"]
                self.assertTrue(m["ledger_ok"])
                self.assertEqual(m["sim_rewinds"], 0)
                self.assertEqual(m["drawn_rewinds"], 0)
                self.assertEqual(m["drawn_holes"], 0)
                self.assertEqual(m["phantom_moves"], 0)

    def test_engine_v1_smoke_and_set_and_compare_html(self) -> None:
        # 1. Engine v1 smoke test on straight_packed
        straight_p = belt_lab.resolve_scenario_path("straight_packed")
        _c1, _t1, a1 = belt_lab.run_single_scenario(straight_p, engine_override="v1")
        self.assertEqual(a1["metrics"]["engine"], "v1")
        self.assertGreater(a1["metrics"]["v1_lanes"], 0)

        # 2. Inline --set mutation on splitter_priority_deadend
        dead_p = belt_lab.resolve_scenario_path("splitter_priority_deadend")
        comp_mut, _tm, anal_mut = belt_lab.run_single_scenario(
            dead_p, set_exprs=["splitters.sp1.in_prio=left"]
        )
        sp_lane0 = comp_mut["refs"]["splitters"]["sp1"]["lanes"][0]
        self.assertEqual(int(comp_mut["lanes"][sp_lane0]["extra"]) % 3, 1)
        self.assertGreater(anal_mut["metrics"]["sim_rewinds"] + anal_mut["metrics"]["drawn_rewinds"], 0)

        # 3. --switches "--belt-v2-patch=on": main's older v2 drawing left 8 stale items after the mine; the
        # drawing since C++ wave C (rel/0.3.3) leaves none, so the patch path must draw no rewinds.
        _cp, _tp, anal_patch = belt_lab.run_single_scenario(
            dead_p, extra_switches=["--belt-v2-patch=on"]
        )
        self.assertEqual(anal_patch["metrics"]["drawn_rewinds"], 0)

        # 4. --compare v2 v1 --html <tmp>
        with tempfile.TemporaryDirectory(prefix="belt_lab_test_") as tmp:
            html_out = pathlib.Path(tmp) / "compare.html"
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                _rc = belt_lab.main([
                    "straight_packed",
                    "--ticks",
                    "40",
                    "--compare",
                    "v2",
                    "v1",
                    "--html",
                    str(html_out),
                ])
            self.assertTrue(html_out.exists())
            text = html_out.read_text(encoding="utf-8")
            self.assertIn("const DATA =", text)
            self.assertIn('createElement("canvas")', text)
            self.assertIn('"v2"', text)
            self.assertIn('"v1"', text)


class TestBeltLabBuildRemove(unittest.TestCase):
    """(v2-build-flicker) A belt mined and placed again mid-line on a moving line, drawn as the client draws (the clock
    behind the patch): with --belt-v2-patch-rehome (default) nothing goes missing (but the mined belt's own items, at
    most the lag early) or is drawn where the game has none around either change; =off (before) one side is missing and the placed belt shows the old items."""

    NAMES = ("build_remove_straight", "build_remove_curve", "build_remove_splitter")

    @classmethod
    def setUpClass(cls) -> None:
        if not belt_lab.godot_path():
            raise unittest.SkipTest("Godot binary not found")

    def test_build_and_remove_mid_line(self) -> None:
        for name in self.NAMES:
            path = belt_lab.SCENARIOS_DIR / f"{name}.json"
            with self.subTest(scenario=name):
                _c, trace, anal = belt_lab.run_single_scenario(path)
                m = anal["metrics"]
                self.assertEqual(anal["status"], "PASS", f"{name}: {anal['failures']} / {m['change_windows'][:1]}")
                for w in m["change_windows"]:
                    self.assertEqual(w["missing_item_ticks"], 0, f"{name} @{w['tick']}")
                    self.assertEqual(w["extra_item_ticks"], 0, f"{name} @{w['tick']}")
                self.assertGreaterEqual(int(trace["draw_stats"].get("patch_rehomes", 0)), 2)
                self.assertEqual(int(trace["counters"].get("patch_fallbacks", 0)), 0)

    def test_old_rule_flickers(self) -> None:
        path = belt_lab.SCENARIOS_DIR / "build_remove_straight.json"
        _c, _t, anal = belt_lab.run_single_scenario(path, extra_switches=["--belt-v2-patch-rehome=off"])
        w = anal["metrics"]["change_windows"]
        self.assertEqual(len(w), 2)
        self.assertGreater(w[0]["missing_item_ticks"], 0)  # E1: one side of the mined belt not drawn
        self.assertGreater(w[1]["extra_item_ticks"], 0)  # E2/E3: the placed belt drawn with the old line's items


class TestBeltLabRelabelFrame(unittest.TestCase):
    """(v2-rebuild-frame) The frame drawn between the tick before and the tick after a relabel (the bridge's re-read
    after a belt is built or mined names a line's items again on one tick), sampled from what the GPU path uploads
    (belt_v2_gpu_decode.gd, the shader's twin), at half a tick: with --belt-v2-draw-jump (default 0.5) the items whose
    id moved far are drawn at one tick's place, none in between; =lerp (before) they were drawn halfway between the
    loop's two rows (the window's one-frame misdraw, about 200 missing and 200 extra here)."""

    NAME = "relabel_loop"

    @classmethod
    def setUpClass(cls) -> None:
        if not belt_lab.godot_path():
            raise unittest.SkipTest("Godot binary not found")

    @staticmethod
    def _frame_window(extra: list[str]) -> tuple[list[int], list[int]]:
        path = belt_lab.SCENARIOS_DIR / f"{TestBeltLabRelabelFrame.NAME}.json"
        _c, _t, anal = belt_lab.run_single_scenario(path, extra_switches=extra)
        w = anal["metrics"]["change_windows"]
        assert len(w) == 1, w
        # the draw lag's ticks before the relabel and two after it (the frame straddling it is the lag's last)
        return w[0]["missing_by_tick"][:8], w[0]["extra_by_tick"][:8]

    def test_relabel_frame_not_blended(self) -> None:
        miss, extra = self._frame_window(["--belt-lab-draw=gpu"])
        self.assertEqual(sum(extra), 0, f"extra {extra}")
        self.assertLess(max(miss), 60, f"missing {miss}")

    def test_old_rule_blends(self) -> None:
        miss, extra = self._frame_window(["--belt-lab-draw=gpu", "--belt-v2-draw-jump=lerp"])
        self.assertGreater(max(extra), 150, f"extra {extra}")
        self.assertGreater(max(miss), 150, f"missing {miss}")


class TestBeltLabRerouteStanding(unittest.TestCase):
    """(v2-rebuild-frame) The owner's reroute video: a packed, standing line; a belt mined and placed again, a curve built
    at its dead end, the engine running ahead of the reads as the client's (every capture a partial resync). With
    --belt-v2-rehome-partial (default) the frames drawing ticks before a change keep the line where it was (one tick of
    the build left, at most 48 items); =off (before) the re-home never ran: a whole line drawn on its new layout from its
    old places for the drawn clock's lag (9 ticks of 48 missing after the mine)."""

    NAME = "reroute_standing"

    @classmethod
    def setUpClass(cls) -> None:
        if not belt_lab.godot_path():
            raise unittest.SkipTest("Godot binary not found")

    def _windows(self, extra: list[str]) -> tuple[list[dict], dict]:
        path = belt_lab.SCENARIOS_DIR / f"{self.NAME}.json"
        _c, trace, anal = belt_lab.run_single_scenario(path, extra_switches=extra)
        w = anal["metrics"]["change_windows"]
        self.assertEqual(len(w), 3, w)
        return w, trace["draw_stats"]

    def test_partial_resync_rehomes(self) -> None:
        w, ds = self._windows([])
        self.assertGreater(int(ds.get("resyncs_partial", 0)), 0)
        self.assertEqual(int(ds.get("patch_rehome_skips", -1)), 0)
        for win in w:
            self.assertLessEqual(win["missing_ticks"], 1, f"@{win['tick']}: {win['missing_by_tick'][:20]}")
            self.assertLessEqual(win["missing_item_ticks"], 48, f"@{win['tick']}")
            self.assertLessEqual(win["extra_item_ticks"], 48,  # (--belt-v2-gone-ghost: the mined belt's items stay drawn up to the read's lag late)
                                  f"@{win['tick']}")

    def test_old_rule_loses_the_line(self) -> None:
        w, ds = self._windows(["--belt-v2-rehome-partial=off"])
        self.assertEqual(int(ds.get("patch_rehomes", -1)), 0)
        self.assertGreater(w[0]["missing_ticks"], 5)
        self.assertGreater(w[0]["missing_item_ticks"], 300)


class TestBeltLabUndergroundRelay(unittest.TestCase):
    """(v2-underground-relay) Station R's underground toggle (three belts of a packed line taken away on one tick) and a
    belt turned with R, the engine ahead of the reads as the client's (the patch is captured while the drawn clock is
    still before the change). With --belt-v2-gone-ghost (default) the items on the removed (or turned) belts stay drawn on
    their old geometry until the re-lay (a few ticks late at most); =off (before) the 24 items went on no block and
    vanished the lag early (5 ticks here, 16-18 frames in the window)."""

    @classmethod
    def setUpClass(cls) -> None:
        if not belt_lab.godot_path():
            raise unittest.SkipTest("Godot binary not found")

    @staticmethod
    def _run(name: str, extra: list[str]) -> tuple[dict, dict]:
        path = belt_lab.SCENARIOS_DIR / f"{name}.json"
        _c, trace, anal = belt_lab.run_single_scenario(path, extra_switches=extra)
        w = anal["metrics"]["change_windows"]
        assert len(w) == 1, w
        return w[0], trace["draw_stats"]

    def test_remove_keeps_items_until_the_change(self) -> None:
        w, ds = self._run("remove_standing", [])
        self.assertEqual(w["mined_missing"], 0, f"{w['missing_by_tick'][:12]}")
        self.assertEqual(w["missing_item_ticks"], 0)
        self.assertEqual(int(ds.get("patch_rehome_gone", -1)), 0)
        self.assertGreater(int(ds.get("patch_ghost_blocks", 0)), 0)
        self.assertEqual(int(ds.get("ghost_lines_live", -1)), 0)  # all dropped once the drawn clock is past them
        self.assertLessEqual(w["extra_ticks"], 6, f"{w['extra_by_tick'][:14]}")

    def test_remove_old_rule_vanishes_early(self) -> None:
        w, ds = self._run("remove_standing", ["--belt-v2-gone-ghost=off"])
        self.assertGreaterEqual(w["mined_missing"], 100)  # 24 items, 5 ticks
        self.assertEqual(int(ds.get("patch_rehome_gone", -1)), 24)
        self.assertEqual(int(ds.get("patch_ghost_lines", -1)), 0)

    def test_rotate_keeps_old_direction_until_the_turn(self) -> None:
        w, _ds = self._run("rotate_standing", [])
        self.assertLessEqual(w["missing_item_ticks"], 2, f"{w['missing_by_tick'][:12]}")
        self.assertLessEqual(w["extra_item_ticks"], 2, f"{w['extra_by_tick'][:12]}")

    def test_rotate_old_rule_misdraws(self) -> None:
        w, _ds = self._run("rotate_standing", ["--belt-v2-gone-ghost=off"])
        self.assertGreaterEqual(w["missing_item_ticks"], 10)
        self.assertGreaterEqual(w["extra_item_ticks"], 10)


if __name__ == "__main__":
    unittest.main()
