#!/usr/bin/env python3
"""Unit tests for tools/belt_truth_compare.py (the belt truth test's comparison), pure Python, no game.

A synthetic straight lane (10 one-tile lines along x at y 0.25, items 0.25 apart moving 0.125 a tick) and the
client's frames made from it: drawn exactly, with a 4-item hole, a phantom, a section stepped backwards, a far
lag; plus the rewrite log's parse and the untouched-lane rule, and the gates' verdicts.
"""
import json
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import belt_truth_compare as C  # noqa: E402

SPEED = 0.125
N_LINES = 10


def lanes_meta():
    lines = []
    for j in range(1, N_LINES + 1):
        x0 = float(j - 1)
        pts = []
        for k in range(17):  # (as the game lists them: from the line's front, where items leave, back)
            pts += [round((x0 + 1.0 - k / 16.0) * 256), round(0.25 * 256)]
        lines.append([j, 100 + j, 1, 1, 1.0, SPEED, "transport-belt", "turbo-transport-belt", pts])
    return {"lines": lines}


def game_rows(t):
    """Items 0.25 apart over the 10 lines, ids rising backwards, moving SPEED a tick (wrapping at the end)."""
    rows = []
    total = N_LINES * 1.0
    for n in range(N_LINES * 4):
        s = (n * 0.25 + t * SPEED) % total
        j = int(s) + 1
        rows.append((j, 1000 + n, 1.0 - (s - int(s))))  # (the game's place: from the line's front)
    return rows


def world(rows, lanes, lane_offset=-0.07):
    out = []
    for j, uid, p in rows:
        x, y, tx, ty = lanes.at(j, 1.0 - p)
        out.append((x, y + lane_offset, "iron-plate", 0))
    return out


class Base(unittest.TestCase):
    def setUp(self):
        self.lanes = C.Lanes(lanes_meta(), ["packed-straight"])
        self.ticks = {t: game_rows(t) for t in range(100, 161)}
        self.items = {1000 + n: ("iron-plate", 1) for n in range(N_LINES * 4)}
        self.rects = {"packed-straight": (0, -1, 10, 1)}

    def frames(self, edit=None):
        out = []
        for f in range(240):  # four frames a tick, as a window at about 240 fps
            t = 100 + f / 4.0
            d = world(game_rows(t), self.lanes)
            if edit:
                d = edit(f, t, d)
            out.append((f, float(t), [-100, -100, 100, 100], d, f * 4))
        return out

    def run_an(self, frames, rewrites=()):
        return C.Analysis(self.lanes, self.ticks, self.items, frames, list(rewrites), self.rects, ["packed-straight"],
                          packed=["packed-straight"], settle_s=0.0).run()


class TestCompare(Base):
    def test_chains(self):
        self.assertEqual(len(set(self.lanes.chain.values())), 1)
        self.assertAlmostEqual(self.lanes.offset[5], 4.0)

    def test_perfect(self):
        an = self.run_an(self.frames())
        row = an.table()[0]
        self.assertAlmostEqual(row["drawn_pct"], 100.0)
        self.assertAlmostEqual(row["strict_pct"], 100.0)
        self.assertEqual(row["holes_any"], 0)
        self.assertEqual(row["group_vanish"], 0)
        self.assertEqual(row["group_vanish_item_ticks"], 0.0)
        self.assertEqual(row["backward"], 0)
        self.assertEqual(row["split_motion"], 0)
        self.assertEqual(row["split_motion_item_ticks"], 0.0)
        self.assertEqual(row["phantom_pct"], 0.0)
        self.assertEqual(row["verdict"], "PASS (ideal)")
        self.assertLess(abs(row["lag_median"]), 1e-6)
        tbl = C.format_table([row])
        self.assertIn("gvan", tbl)
        self.assertIn("splt", tbl)

    def test_one_tile_hole(self):
        """The owner's bug: a 4-item hole in the middle of a packed lane for 20 frames, then healed."""
        def edit(f, t, d):
            if 40 <= f < 120:
                return [p for p in d if not (4.0 <= p[0] < 5.0)]
            return d
        an = self.run_an(self.frames(edit))
        row = an.table()[0]
        self.assertGreaterEqual(row["holes"], 1)
        self.assertGreaterEqual(row["hole_items_max"], 4)
        self.assertGreaterEqual(row["hole_tiles_max"], 0.9)
        self.assertGreaterEqual(row["hole_ticks_max"], 15)
        self.assertLess(row["drawn_pct"], 100.0)
        self.assertTrue(row["verdict"].startswith("FAIL"))
        self.assertIn("holes", row["verdict"])
        self.assertIsNotNone(an.worst)

    def test_single_missing_is_no_hole(self):
        def edit(f, t, d):
            return d[1:]
        row = self.run_an(self.frames(edit)).table()[0]
        self.assertEqual(row["holes_any"], 0)
        self.assertLess(row["drawn_pct"], 100.0)

    def test_phantom(self):
        def edit(f, t, d):
            return d + [(3.1, 0.18, "copper-plate", 0)]
        row = self.run_an(self.frames(edit)).table()[0]
        self.assertGreater(row["phantom_pct"], 0.0)
        self.assertAlmostEqual(row["drawn_pct"], 100.0)

    def test_wrong_item_is_not_drawn(self):
        def edit(f, t, d):
            return [(p[0], p[1], "copper-plate", 0) if 2.0 <= p[0] < 3.0 else p for p in d]
        row = self.run_an(self.frames(edit)).table()[0]
        self.assertLess(row["drawn_pct"], 95.0)

    def test_stretch_back(self):
        """A stretch drawn 0.1 tile back for one frame on the turbo lane (the "replaying" motion)."""
        def edit(f, t, d):
            if f == 80:
                return [((p[0] - 0.1, p[1], p[2], p[3]) if 5.0 <= p[0] < 7.0 else p) for p in d]
            return d
        row = self.run_an(self.frames(edit)).table()[0]
        self.assertGreater(row["backward"] + row["setbacks"], 0)

    def test_backward_step(self):
        """On a slow lane (yellow, 1/32 a tick) the same stretch moves against the belt: a backward step."""
        global SPEED
        old = SPEED
        SPEED = 0.03125
        try:
            self.setUp()

            def edit(f, t, d):
                if f == 80:
                    return [((p[0] - 0.1, p[1], p[2], p[3]) if 5.0 <= p[0] < 7.0 else p) for p in d]
                return d
            row = self.run_an(self.frames(edit)).table()[0]
        finally:
            SPEED = old
        self.assertGreater(row["backward"], 0)
        self.assertIn("backward", row["verdict"])

    def test_gap_keeps_chain(self):
        """(gem-fix) A frame with no game data (ticks 120-121 missing) doesn't break the frame-to-frame chain by
        default (as before G0): a stretch drawn back right after the gap is a backward step; --gap-reset breaks it."""
        global SPEED
        old = SPEED
        SPEED = 1.0 / 64.0
        rows = {}
        try:
            for reset in (False, True):
                self.setUp()
                del self.ticks[120]
                del self.ticks[121]

                def edit(f, t, d):
                    if f == 84:
                        return [((p[0] - 0.1, p[1], p[2], p[3]) if 5.0 <= p[0] < 7.0 else p) for p in d]
                    return d
                C.GAP_RESET = reset
                rows[reset] = self.run_an(self.frames(edit)).table()[0]
        finally:
            SPEED = old
            C.GAP_RESET = False
        self.assertGreater(rows[False]["backward"], 0)
        self.assertEqual(rows[True]["backward"], 0)

    def test_speed_spread(self):
        """Half the lane drawn standing still (two sections at different rates)."""
        frozen = {}

        def edit(f, t, d):
            out = []
            for p in d:
                if 6.0 <= p[0] < 9.0:
                    continue
                out.append(p)
            base = world(game_rows(100), self.lanes)
            out += [p for p in base if 6.0 <= p[0] < 9.0]
            return out
        row = self.run_an(self.frames(edit)).table()[0]
        self.assertIsNotNone(row["spread_max"])

    def test_frozen_lattice(self):
        """A full lane drawn standing while the game moves it: every game item still has a drawn one within 0.25
        tile (slots every 0.25), so only the frozen share catches it."""
        base = world(game_rows(100), self.lanes)

        def edit(f, t, d):
            return [(round(p[0] * 4) / 4.0, p[1], p[2], p[3]) for p in base]
        row = self.run_an(self.frames(edit)).table()[0]
        self.assertGreater(row["drawn_pct"], 95.0)
        self.assertGreater(row["frozen_pct"], 90.0)
        self.assertIn("frozen", row["verdict"])
        ok = self.run_an(self.frames()).table()[0]
        self.assertEqual(ok["frozen_pct"], 0.0)

    def test_lag(self):
        """Drawn 0.6 tick behind the game: lag about 0.6 (on a packed lane only modulo one gap's ticks: ids are
        not drawn, so 2 ticks behind on this turbo lane would read as 0)."""
        def edit(f, t, d):
            return world(game_rows(t - 0.6), self.lanes)
        row = self.run_an(self.frames(edit)).table()[0]
        self.assertAlmostEqual(row["lag_median"], 0.6, delta=0.05)
        self.assertGreater(row["drawn_pct"], 98.0)  # (the synthetic lane wraps at its end)
        self.assertLess(row["strict_pct"], 50.0)

    def test_view_rect(self):
        """Game items outside the shaders' view rect aren't counted (nothing is drawn there by design)."""
        frames = [(f, t, [-100, -100, 5.0, 100], [p for p in d if p[0] <= 5.0], ms) for f, t, vr, d, ms in self.frames()]
        row = self.run_an(frames).table()[0]
        self.assertAlmostEqual(row["drawn_pct"], 100.0)

    def test_rewrites(self):
        flat = [120, 103 * 8 + 1, 1, 0, 1, 1, 1001, 10, 1001, 20,
                121, 103 * 8 + 1, 1, 2, 0, 0,
                122, 999 * 8 + 1, 2, 0, 0, 0]
        rws = C.parse_rewrites(flat)
        self.assertEqual(len(rws), 3)
        self.assertEqual(rws[0]["before"], [(1001, 10)])
        self.assertEqual(rws[1]["result"], 2)
        # (line 3 holds 4 items, a full one-tile line: the changing rewrite is of an untouched lane)
        row = self.run_an(self.frames(), rws).table()[0]
        self.assertEqual(row["untouched_rewrites"], 1)
        self.assertIn("rewrites changed untouched", row["verdict"])

    def test_read_files(self):
        with tempfile.TemporaryDirectory() as d:
            p = pathlib.Path(d)
            with open(p / "t.jsonl", "w") as f:
                f.write(json.dumps({"t": 5, "l": [1, 2, 7, 0, 8, 64], "u": [7, 1, 1, 8, 2, 4]}) + "\n")
                f.write(json.dumps({"done": 5, "names": ["iron-plate", "copper-plate"]}) + "\n")
            ticks, items, names = C.read_truth(p / "t.jsonl")
            self.assertEqual(ticks[5], [(1, 7, 0.0), (1, 8, 0.25)])
            self.assertEqual(items[8], ("copper-plate", 4))
            with open(p / "c.jsonl", "w") as f:
                f.write(json.dumps({"hello": 1}) + "\n")
                f.write(json.dumps({"f": 3, "t": 5.5, "c": 1, "vr": [0, 0, 1, 1], "k": [["iron-plate", 1, 1, [256, 64]], ["copper-plate", 0, 0, [0, 0]]]}) + "\n")
                f.write(json.dumps({"rw": [5, 9, 1, 1, 0, 0], "f": 3}) + "\n")
                f.write(json.dumps({"shot": "x.png", "f": 3}) + "\n")
            frames, rws, shots, sw = C.read_client(p / "c.jsonl")
            self.assertEqual(frames[0][3], [(1.0, 0.25, "iron-plate", 1)])
            self.assertEqual(len(rws), 1)
            self.assertEqual(shots, [(3, "x.png")])

    def test_game_at_interpolates(self):
        g = C.game_at(self.ticks, 120.5)
        a = dict((u, p) for j, u, p in self.ticks[120])
        b = dict((u, p) for j, u, p in g)
        self.assertAlmostEqual(a[1000] - b[1000], SPEED / 2, places=6)  # (the game's places shrink as items move)

    def test_drawn_only(self):
        frames = self.frames(lambda f, t, d: [p for p in d if not (4.0 <= p[0] < 5.0)])
        out = C.drawn_only(frames, self.rects)
        self.assertGreater(out["packed-straight"]["gaps"], 0)

    def test_group_vanish(self):
        """4 consecutive items missing for 10 ticks -> 1 qualifying group-vanish event."""
        def edit(f, t, d):
            if 40 <= f < 80:
                return [p for p in d if not (4.0 <= p[0] < 5.0)]
            return d
        an = self.run_an(self.frames(edit))
        row = an.table()[0]
        self.assertEqual(row["group_vanish"], 1)
        self.assertEqual(len(an.group_vanish), 1)
        self.assertGreaterEqual(row["group_vanish_items_max"], 4)
        self.assertGreaterEqual(row["group_vanish_tiles_max"], 0.9)
        self.assertGreaterEqual(row["group_vanish_ticks_max"], 9)
        self.assertGreater(row["group_vanish_item_ticks"], 0)

    def test_lone_vanish(self):
        """A lone item (uid 1010) with nothing drawn near it for 15 ticks after it was drawn: one vanish, back; 5 ticks:
        none (LONE_REGIONS, the Z-drop loop's gate)."""
        self.items[1010] = ("copper-plate", 1)  # (the lone one: the only item of its kind)

        def drop(f0=0, f1=0):
            def edit(f, t, d):
                k = [i for i, r in enumerate(game_rows(t)) if r[1] == 1010][0]
                d = list(d)
                d[k] = (d[k][0], d[k][1], "copper-plate", 0)
                if f0 <= f < f1:
                    del d[k]
                return d
            return edit
        old = set(C.LONE_REGIONS)
        C.LONE_REGIONS.add("packed-straight")
        try:
            row = self.run_an(self.frames(drop(40, 100))).table()[0]
            self.assertEqual(row["vanish"], 1)
            self.assertEqual(row["vanish_back"], 1)
            self.assertGreaterEqual(row["vanish_ticks_max"], 14)
            row = self.run_an(self.frames(drop(40, 60))).table()[0]
            self.assertEqual(row["vanish"], 0)
            row = self.run_an(self.frames(drop())).table()[0]
            self.assertEqual(row["vanish"], 0)
            self.assertEqual(row["first_late"], 0)
        finally:
            C.LONE_REGIONS.clear()
            C.LONE_REGIONS.update(old)

    def test_motion_gate(self):
        """The coherent-motion gate (--gate new): a split-motion event or a group vanish FAILS a full-lane region;
        --gate old leaves them reported only."""
        row = dict(self.run_an(self.frames()).table()[0], split_motion=2, group_vanish=1)
        mode = C.GATE_MODE
        try:
            C.GATE_MODE = "new"
            G = C.gate_for("packed", "packed-straight", {"packed-straight"})
            v = C.verdict(row, G)
            self.assertTrue(v.startswith("FAIL"), v)
            self.assertIn("split-motion", v)
            self.assertIn("group vanish", v)
            self.assertEqual(C.gate_for("other", "save", ())["frozen_pct"], C.MOTION_FROZEN_PCT)
            self.assertNotIn("split_motion", C.gate_for("other", "side-load", ()))
            C.GATE_MODE = "old"
            self.assertTrue(C.verdict(row, C.gate_for("packed", "packed-straight", {"packed-straight"})).startswith("PASS"))
        finally:
            C.GATE_MODE = mode

    def test_group_vanish_below_threshold(self):
        """2 items missing or < 6 ticks -> group_vanish == 0."""
        def edit_two_items(f, t, d):
            if 40 <= f < 80:
                return [p for p in d if not (4.0 <= p[0] < 4.5)]
            return d
        row_small = self.run_an(self.frames(edit_two_items)).table()[0]
        self.assertEqual(row_small["group_vanish"], 0)

        def edit_short(f, t, d):
            if 40 <= f < 56:  # 16 frames = 3.75 ticks (< 6)
                return [p for p in d if not (4.0 <= p[0] < 5.0)]
            return d
        row_short = self.run_an(self.frames(edit_short)).table()[0]
        self.assertEqual(row_short["group_vanish"], 0)

    def test_group_vanish_per_frame_item_ticks_and_settle(self):
        """group_vanish_item_ticks integrates n * dt across frames rather than max_items * duration, and respects settle_s."""
        def edit(f, t, d):
            if 40 <= f < 56:  # ~4 items missing for 4 ticks
                return [p for p in d if not (4.0 <= p[0] < 5.0)]
            if 56 <= f < 72:  # ~8 items missing for 4 ticks
                return [p for p in d if not (4.0 <= p[0] < 6.0)]
            return d
        an = self.run_an(self.frames(edit))
        row = an.table()[0]
        self.assertEqual(row["group_vanish"], 1)
        self.assertGreaterEqual(row["group_vanish_items_max"], 8)
        # True integral ~ 4*4 + 8*3.75 = 46, strictly less than max_items * ticks (~8 * 7.75 = 62)
        self.assertLess(row["group_vanish_item_ticks"], row["group_vanish_items_max"] * row["group_vanish_ticks_max"])
        # With settle_s=20 (past f=72 -> t=118), the event falls inside settle and is not counted
        an_settled = C.Analysis(self.lanes, self.ticks, self.items, self.frames(edit), [], self.rects,
                                ["packed-straight"], packed=["packed-straight"], settle_s=20.0).run()
        self.assertEqual(an_settled.table()[0]["group_vanish"], 0)

    def test_split_motion_stand(self):
        """Lanes 1-5 moving while lanes 6-10 stand still for 10 ticks -> split_motion_stand >= 1."""
        frozen_tail = [p for p in world(game_rows(110.0), self.lanes) if p[0] >= 5.0]

        def edit(f, t, d):
            if 40 <= f < 80:
                return [p for p in d if p[0] < 5.0] + frozen_tail
            return d
        an = self.run_an(self.frames(edit))
        row = an.table()[0]
        self.assertGreaterEqual(row["split_motion"], 1)
        self.assertGreaterEqual(row["split_motion_stand"], 1)
        self.assertEqual(row["split_motion_ahead"], 0)
        self.assertGreater(row["split_motion_item_ticks"], 0)

    def _ahead_case(self):
        def split_rows(t):
            rows = []
            for n in range(20):
                s = (n * 0.25 + t * SPEED) % 5.0
                j = int(s) + 1
                rows.append((j, 1000 + n, 1.0 - (s - int(s))))
            for n in range(20):
                s = 5.0 + n * 0.25
                j = int(s) + 1
                rows.append((j, 2000 + n, 1.0 - (s - int(s))))
            return rows

        ticks = {t: split_rows(t) for t in range(100, 161)}
        items = {1000 + n: ("iron-plate", 1) for n in range(20)}
        items.update({2000 + n: ("iron-plate", 1) for n in range(20)})
        frames = []
        for f in range(240):
            t = 100 + f / 4.0
            d = [p for p in world(split_rows(t), self.lanes) if p[0] < 5.0]
            shift = ((t - 110.0) * SPEED) if (40 <= f < 80) else 0.0
            for n in range(20):
                s = 5.0 + (n * 0.25 + shift) % 5.0
                j = int(s) + 1
                x, y, _, _ = self.lanes.at(j, s - int(s))
                d.append((x, y - 0.07, "iron-plate", 0))
            frames.append((f, float(t), [-100, -100, 100, 100], d, f * 4))
        return ticks, items, frames

    def test_split_motion_ahead(self):
        """Lanes 1-5 moving while lanes 6-10 have game standing and drawn moving -> split_motion_ahead >= 1."""
        ticks, items, frames = self._ahead_case()
        an = C.Analysis(self.lanes, ticks, items, frames, [], self.rects, ["packed-straight"],
                        packed=["packed-straight"], settle_s=0.0).run()
        row = an.table()[0]
        self.assertGreaterEqual(row["split_motion"], 1)
        self.assertGreaterEqual(row["split_motion_ahead"], 1)
        self.assertGreater(row["split_motion_item_ticks"], 0)

    def test_repeatability(self):
        """Running Analysis 3 times on identical inputs produces 0 spread."""
        def edit(f, t, d):
            if 40 <= f < 80:
                return [p for p in d if not (4.0 <= p[0] < 5.0)]
            return d
        frames = self.frames(edit)
        rows = [self.run_an(frames).table()[0] for _ in range(3)]
        for r in rows[1:]:
            self.assertEqual(r, rows[0])

    def test_format_table_legacy_row(self):
        """format_table handles legacy row dicts missing group_vanish and split_motion."""
        legacy_row = {
            "segment": "save",
            "region": "save",
            "drawn_pct": 99.85,
            "strict_pct": 99.1,
            "phantom_pct": 0.05,
            "lattice_pct": 0.0,
            "holes": 0,
            "holes_any": 0,
            "hole_items_max": 0,
            "hole_tiles_max": 0.0,
            "hole_ticks_max": 0,
            "backward": 0,
            "setbacks": 0,
            "spread_max": 0.02,
            "frozen_pct": 0.0,
            "lag_median": 0.1,
            "lag_p95": 0.3,
            "rewrites_s": 0.5,
            "rewrites_changed_s": 0.1,
            "untouched_rewrites": 0,
            "verdict": "PASS",
        }
        table = C.format_table([legacy_row])
        self.assertIn("gvan", table)
        self.assertIn("splt", table)
        self.assertIn("PASS", table)
        row_line = [ln for ln in table.splitlines() if ln.startswith("save ")][0]
        self.assertIn(" - ", row_line)


class TestParity(Base):
    """Explicit NumPy vs pure-Python parity on group-vanish and split-motion metrics."""

    @unittest.skipUnless(C.np is not None, "numpy not installed")
    def test_np_vs_pure_parity(self):
        keys = ("group_vanish", "group_vanish_items_max", "group_vanish_tiles_max",
                "group_vanish_ticks_max", "group_vanish_item_ticks",
                "split_motion", "split_motion_stand", "split_motion_ahead", "split_motion_item_ticks")

        def run_both(ticks, items, frames):
            saved = C.USE_NP
            try:
                C.USE_NP = True
                r_np = C.Analysis(self.lanes, ticks, items, frames, [], self.rects, ["packed-straight"],
                                  packed=["packed-straight"], settle_s=0.0).run().table()[0]
                C.USE_NP = False
                r_py = C.Analysis(self.lanes, ticks, items, frames, [], self.rects, ["packed-straight"],
                                  packed=["packed-straight"], settle_s=0.0).run().table()[0]
                return r_np, r_py
            finally:
                C.USE_NP = saved

        # 1. Group vanish + split-motion stand
        frozen_tail = [p for p in world(game_rows(110.0), self.lanes) if p[0] >= 5.0]
        frames_gv_stand = []
        for f, t, vr, d, ms in self.frames():
            if 40 <= f < 80:
                d = [p for p in d if p[0] < 5.0 and not (1.0 <= p[0] < 2.0)] + frozen_tail
            frames_gv_stand.append((f, t, vr, d, ms))
        r_np, r_py = run_both(self.ticks, self.items, frames_gv_stand)
        self.assertGreaterEqual(r_np["group_vanish"], 1)
        self.assertGreaterEqual(r_np["split_motion_stand"], 1)
        for k in keys:
            self.assertAlmostEqual(r_np[k], r_py[k], places=6, msg=k)

        # 2. Split-motion ahead
        ticks_a, items_a, frames_a = TestCompare._ahead_case(self)
        r_np, r_py = run_both(ticks_a, items_a, frames_a)
        self.assertGreaterEqual(r_np["split_motion_ahead"], 1)
        for k in keys:
            self.assertAlmostEqual(r_np[k], r_py[k], places=6, msg=k)


class TestComparePure(TestCompare):
    """The same cases on the pure-Python path (the numpy path is the default where numpy is installed)."""

    def setUp(self):
        super().setUp()
        if not hasattr(self, "_np"):
            self._np = C.USE_NP
        C.USE_NP = False

    def tearDown(self):
        C.USE_NP = self._np


if __name__ == "__main__":
    unittest.main()
