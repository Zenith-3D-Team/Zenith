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
    def test_frozen_uses_elapsed_interval(self):
        # Four plates at rest on one tile, then moving, then stopped.
        # The drawn positions are held constant over each pair.
        def truth(shift):
            return [(1, 1000 + i, 0.95 - 0.25 * i - shift) for i in range(4)]

        self.ticks = {100: truth(0), 101: truth(0), 102: truth(0.0625), 103: truth(0.0625), 104: truth(0.0625)}
        drawn = world(self.ticks[100], self.lanes)
        for t, expected in [(100.0, None), (101.0, 100.0), (100.5, 100.0), (101.5, 100.0)]:
            frames = [(0, t, None, drawn, 0), (1, t + 1, None, drawn, 16)]
            self.assertEqual(self.run_an(frames).table()[0]["frozen_pct"], expected, t)

    def test_matched_bus_edge_and_clock(self):
        self.rects["packed-straight"] = (2, -1, 8, 1)
        frames = self.frames(lambda f, t, d: [p for p in d if 1.5 < p[0] < 8.5])
        an = self.run_an(frames)
        before = an.table()[0].copy()
        self.assertIsNone(C.matched_bus_diagnostic(an, self.ticks, {}))
        clocks = {f: (None, t) for f, t, *_ in frames}
        clocks[0], clocks[1] = (None, None), (None, 99)
        result = C.matched_bus_diagnostic(an, self.ticks, clocks)
        self.assertEqual(result["frames"], len(an.frames) - 2)
        self.assertGreater(result["outside_item_frames"], 0)
        self.assertGreater(result["view"]["holes_any"], 0)
        self.assertEqual(result["inner"]["holes_any"], 0)
        self.assertEqual(result["inner"], result["draw"])
        self.assertEqual(an.table()[0], before)

    def test_matched_bus_uses_draw_tick(self):
        # A sparse group moves a tile within eight ticks. A full, uniform line would look identical.
        self.ticks = {t: row[:4] for t, row in self.ticks.items()}
        frames = [(f, t + 8, v, d[:4], ms) for f, t, v, d, ms in self.frames()]
        an = self.run_an(frames)
        clocks = {f: (None, t - 8) for f, t, *_ in frames}
        result = C.matched_bus_diagnostic(an, self.ticks, clocks)
        self.assertEqual(result["draw"]["holes_any"], 0)
        self.assertGreater(result["inner"]["holes_any"], 0)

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

    def test_truth_gaps_not_backward(self):
        """(round 10) Items the truth lacks on alternate ticks (a walk's window edge) are drawn exactly: no backward
        steps. Before, their game step was 0, so their drawn motion was paired with the item ahead (BELT_TRUTH_GAME_STEP=zero)."""
        holey = {t: [r for r in rows if not (r[0] >= 6 and t % 2 == 1)] for t, rows in self.ticks.items()}
        saved_ticks, saved_mode = self.ticks, C.GAME_STEP_UNKNOWN
        try:
            self.ticks = holey
            # a frame every 1.1 ticks: 0.1375 tile between two frames, a little over half the 0.25 gap
            frames = [(f, 100 + f * 1.1, [-100, -100, 100, 100], world(game_rows(100 + f * 1.1), self.lanes), f * 18)
                      for f in range(54)]
            row = self.run_an(frames).table()[0]
            self.assertEqual(row["backward"], 0)
            C.GAME_STEP_UNKNOWN = "zero"
            old = self.run_an(frames).table()[0]
        finally:
            self.ticks, C.GAME_STEP_UNKNOWN = saved_ticks, saved_mode
        self.assertGreater(old["backward"], 0)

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

    def test_rewrites_v2_causes(self):
        """The Lines engine's rewrite entries (causes 17 fate, 19 relabel, ...) reach the report by cause and result:
        a relabel alone (result 1) is not a changing rewrite; a fate that changed an untouched lane is."""
        flat = [120, 103 * 8 + 1, 19, 1, 1, 1, 1001, 10, 1002, 10,
                121, 103 * 8 + 1, 17, 0, 1, 1, 1001, 10, 1001, 20,
                122, 103 * 8 + 1, 18, 1, 0, 0]
        rws = C.parse_rewrites(flat)
        self.assertEqual([r["cause"] for r in rws], [19, 17, 18])
        row = self.run_an(self.frames(), rws).table()[0]
        by = row["rewrites_by_cause"]
        self.assertEqual(by.get("v2 relabel / same after"), 1)
        self.assertEqual(by.get("v2 fate / changed"), 1)
        self.assertEqual(by.get("v2 hold / same after"), 1)
        self.assertEqual(row["untouched_rewrites"], 1)

    def test_read_files(self):
        with tempfile.TemporaryDirectory() as d:
            p = pathlib.Path(d)
            with open(p / "t.jsonl", "w") as f:
                f.write(json.dumps({"t": 5, "l": [1, 2, 7, 0, 8, 64], "u": [7, 1, 1, 8, 2, 4]}) + "\n")
                f.write(json.dumps({"done": 5, "names": ["iron-plate", "copper-plate"]}) + "\n")
            ticks, items, names = C.read_truth(p / "t.jsonl")
            self.assertEqual(ticks[5], [(1, 7, 0.0), (1, 8, 0.25)])
            self.assertEqual(items[8], ("copper-plate", 4))
            with open(p / "tc.jsonl", "w") as f:
                f.write(json.dumps({"chains": [[1, 2]]}) + "\n")
                f.write(json.dumps({"t": 5, "d": 1, "l": [1, 1, 7, 64, 2, 1, 8, 32], "u": [7, 1, 1, 8, 2, 4]}) + "\n")
                f.write(json.dumps({"t": 6, "d": 1, "l": [1, -3, 1, 1, -16], "u": []}) + "\n")
                f.write(json.dumps({"done": 6, "names": ["iron-plate", "copper-plate"], "chains": 1}) + "\n")
            for cmp_flag in ((False, True) if C.USE_NP else (False,)):
                t_c, it_c, nm_c = C.read_truth(p / "tc.jsonl", compact=cmp_flag)
                self.assertEqual(nm_c, ["iron-plate", "copper-plate"])
                self.assertEqual(it_c[7], ("iron-plate", 1))
                self.assertEqual(it_c[8], ("copper-plate", 4))
            with open(p / "c.jsonl", "w") as f:
                f.write(json.dumps({"hello": 1}) + "\n")
                f.write(json.dumps({"f": 3, "t": 5.5, "c": 1, "vr": [0, 0, 1, 1], "k": [["iron-plate", 1, 1, [256, 64]], ["copper-plate", 0, 0, [0, 0]]]}) + "\n")
                f.write(json.dumps({"rw": [5, 9, 1, 1, 0, 0], "f": 3}) + "\n")
                f.write(json.dumps({"shot": "x.png", "f": 3}) + "\n")
            frames, rws, shots, sw = C.read_client(p / "c.jsonl")
            self.assertEqual(frames[0][3], [(1.0, 0.25, "iron-plate", 1)])
            self.assertEqual(len(rws), 1)
            self.assertEqual(shots, [(3, "x.png")])
            # (round 14) v2's rewrites in the side file: raw int64 [offset, count]
            import struct
            with open(str(p / "c.jsonl") + ".rw.bin", "wb") as f:
                f.write(struct.pack("<12q", 5, 9, 1, 1, 0, 0, 6, 10, 2, 1, 0, 0))
            with open(p / "c.jsonl", "a") as f:
                f.write(json.dumps({"f": 4, "rwb": [0, 6], "t": 6.0}) + "\n")
                f.write(json.dumps({"f": 5, "rwb": [6, 6], "t": 7.0}) + "\n")
            frames, rws, shots, sw = C.read_client(p / "c.jsonl")
            self.assertEqual(len(rws), 3)
            self.assertEqual(rws[1], C.parse_rewrites([5, 9, 1, 1, 0, 0], 4)[0])
            self.assertEqual(rws[2], C.parse_rewrites([6, 10, 2, 1, 0, 0], 5)[0])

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


class TestFrozenSlack(unittest.TestCase):
    """(v2-bus-holes, --frozen-slack) frz_slack% counts a frozen frame only when the drawn lane stood within the slack
    either side: a stop-go lane drawn 4 ticks late is frozen on its burst frames by frz% but not by frz_slack%;
    one drawn standing throughout is frozen by both."""

    def _an(self, late):
        an = C.Analysis.__new__(C.Analysis)
        an._frz_events = []
        an._frz_dmove = {}
        tl = []
        for t in range(0, 200):
            game_moves = (t % 20) < 4
            if late is None:
                drawn_moves = False
            else:
                drawn_moves = ((t - late) % 20) < 4
            tl.append((float(t), drawn_moves))
            if game_moves:
                an._frz_events.append(("s0", "save", 7, float(t), 10, not drawn_moves))
        an._frz_dmove[("s0", 7)] = tl
        return an

    def test_out_of_step_not_frozen(self):
        old = C.FROZEN_SLACK
        try:
            C.FROZEN_SLACK = 6.0
            an = self._an(4)
            self.assertEqual(an.frozen_slack("s0", "save"), 0.0)
            an = self._an(None)
            self.assertEqual(an.frozen_slack("s0", "save"), 100.0)
            C.FROZEN_SLACK = None
            self.assertIsNone(an.frozen_slack("s0", "save"))
        finally:
            C.FROZEN_SLACK = old


class TestHiddenUndergroundAndGates(unittest.TestCase):
    """Task 1 & Task 3 regression tests: 482-line hidden underground IndexError, big_drops, and --compare gates."""

    def test_hidden_underground_past_end_482(self):
        """bt_save_lanes.json with 482 lines where 481-482 are underground lines 3-4 (skipped by Lanes) must not crash."""
        meta = lanes_meta()
        lines = list(meta["lines"])
        # Pad lines 11..480 as regular transport belts outside x=[0..10], and 481-482 as underground hidden lanes (li=3,4).
        for j in range(N_LINES + 1, 481):
            x0 = 100.0 + float(j)
            pts = [round((x0 + 1.0) * 256), round(0.25 * 256), round(x0 * 256), round(0.25 * 256)]
            lines.append([j, 1000 + j, 1, 1, 1.0, SPEED, "transport-belt", "turbo-transport-belt", pts])
        for j, li in ((481, 3), (482, 4)):
            pts = [round(50.0 * 256), round(0.25 * 256), round(49.0 * 256), round(0.25 * 256)]
            lines.append([j, 2000, li, 1, 1.0, SPEED, "underground-belt", "turbo-underground-belt", pts])
        lanes = C.Lanes({"lines": lines}, ["packed-straight"])
        self.assertEqual(lanes.max_j, 482)
        self.assertEqual(max(lanes.lines), 480)

        ticks = {}
        for t in range(100, 125):
            # Include truth items on visible lines 1..10 AND hidden underground lines 481 & 482!
            rows = list(game_rows(t)) + [(481, 9001, 0.5), (482, 9002, 0.5)]
            ticks[t] = rows
        items = {1000 + n: ("iron-plate", 1) for n in range(N_LINES * 4)}
        items[9001] = ("iron-plate", 1)
        items[9002] = ("iron-plate", 1)
        rects = {"packed-straight": (0, -1, 10, 1)}
        frames = [(f, float(100 + f / 4.0), [-100, -100, 100, 100], world(game_rows(100 + f / 4.0), lanes), f * 4)
                  for f in range(96)]

        saved = C.USE_NP
        try:
            for use_np in ([True, False] if C.np is not None else [False]):
                C.USE_NP = use_np
                an = C.Analysis(lanes, ticks, items, frames, [], rects, ["packed-straight"],
                                packed=["packed-straight"], settle_s=0.0).run()
                row = an.table()[0]
                self.assertEqual(row["verdict"], "PASS (ideal)")
                self.assertAlmostEqual(row["drawn_pct"], 100.0)
            if C.np is not None:
                C.USE_NP = True
                tr = C.TickRows()
                import numpy as np
                for t, row_list in ticks.items():
                    tr.put(t,
                           np.array([r[0] for r in row_list], dtype=np.int32),
                           np.array([r[1] for r in row_list], dtype=np.int64),
                           np.array([r[2] for r in row_list], dtype=np.float32))
                an_c = C.Analysis(lanes, tr, items, frames, [], rects, ["packed-straight"],
                                  packed=["packed-straight"], settle_s=0.0).run()
                self.assertEqual(an_c.table()[0]["verdict"], "PASS (ideal)")
        finally:
            C.USE_NP = saved

    def test_big_drops_gate(self):
        """A changing rewrite dropping >= 3 items to [] triggers big_drops and FAILS the new gate."""
        lanes = C.Lanes(lanes_meta(), ["packed-straight"])
        ticks = {t: game_rows(t) for t in range(100, 125)}
        items = {1000 + n: ("iron-plate", 1) for n in range(N_LINES * 4)}
        rects = {"packed-straight": (0, -1, 10, 1)}
        frames = [(f, float(100 + f / 4.0), [-100, -100, 100, 100], world(game_rows(100 + f / 4.0), lanes), f * 4)
                  for f in range(96)]
        # Wipe of 3 items -> [] on line 3 (key 103*8 + 1)
        flat_wipe = [110, 103 * 8 + 1, 13, 0, 3, 0, 1001, 10, 1002, 74, 1003, 138]
        rws_wipe = C.parse_rewrites(flat_wipe)
        # Small drop of 2 items -> [] does not count as big_drop
        flat_small = [110, 103 * 8 + 1, 13, 0, 2, 0, 1001, 10, 1002, 74]
        rws_small = C.parse_rewrites(flat_small)

        row_wipe = C.Analysis(lanes, ticks, items, frames, rws_wipe, rects, ["packed-straight"],
                              packed=["packed-straight"], settle_s=0.0).run().table()[0]
        self.assertEqual(row_wipe["big_drops"], 1)
        self.assertTrue(row_wipe["verdict"].startswith("FAIL"))
        self.assertIn("big-drop lane wipes", row_wipe["verdict"])
        self.assertIn("bdrop", C.format_table([row_wipe]))

        row_small = C.Analysis(lanes, ticks, items, frames, rws_small, rects, ["packed-straight"],
                               packed=["packed-straight"], settle_s=0.0).run().table()[0]
        self.assertEqual(row_small["big_drops"], 0)

    def test_compare_regression_gate_and_invalid(self):
        """compare_regressions catches Station U rw/s + frz% + PASS->FAIL, big_drops, and refuses INVALID runs."""
        row_a_u = {"segment": "s0", "region": "loader-line", "drawn_pct": 100.0, "frozen_pct": 0.0,
                   "rewrites_s": 12.7, "big_drops": 0, "verdict": "PASS (ideal)", "valid": True}
        row_a_a = {"segment": "s0", "region": "packed-straight", "drawn_pct": 100.0, "frozen_pct": 0.0,
                   "rewrites_s": 0.2, "big_drops": 0, "verdict": "PASS (ideal)", "valid": True}
        row_b_u = {"segment": "s0", "region": "loader-line", "drawn_pct": 98.2, "frozen_pct": 12.4,
                   "rewrites_s": 138.9, "big_drops": 0, "verdict": "FAIL: 12.40% of moving items drawn frozen", "valid": True}
        row_b_a = {"segment": "s0", "region": "packed-straight", "drawn_pct": 100.0, "frozen_pct": 0.0,
                   "rewrites_s": 0.1, "big_drops": 0, "verdict": "PASS (ideal)", "valid": True}

        cmp_u = C.compare_regressions([row_a_a, row_a_u], [row_b_a, row_b_u], valid_a=True, valid_b=True)
        self.assertEqual(cmp_u["status"], "FAIL (REGRESSION)")
        self.assertEqual(cmp_u["exit_code"], 1)
        joined = "\n".join(cmp_u["regressions"])
        self.assertIn("PASS -> FAIL", joined)
        self.assertIn("rw/s 12.7 -> 138.9", joined)
        self.assertIn("frz% 0.0 -> 12.4", joined)
        summary = C.format_compare_summary(cmp_u)
        self.assertIn("COMPARE VERDICT: FAIL (REGRESSION)", summary)

        # Big-drop regression alone fails even if drawn% is 100
        row_b_bd = dict(row_a_a, big_drops=2)
        cmp_bd = C.compare_regressions([row_a_a], [row_b_bd])
        self.assertEqual(cmp_bd["status"], "FAIL (REGRESSION)")
        self.assertEqual(cmp_bd["exit_code"], 1)

        # INVALID run returns exit_code=2, status=INVALID, pass=None, never PASS
        row_b_inv = dict(row_a_a, valid=False, verdict="INVALID: UPS 57.5 < 59", verdict_gates="PASS (ideal)")
        cmp_inv = C.compare_regressions([row_a_a], [row_b_inv], valid_a=True, valid_b=False)
        self.assertEqual(cmp_inv["status"], "INVALID")
        self.assertIsNone(cmp_inv["pass"])
        self.assertEqual(cmp_inv["exit_code"], 2)
        inv_txt = C.format_compare_summary(cmp_inv)
        self.assertIn("COMPARE VERDICT: INVALID", inv_txt)
        self.assertNotIn("COMPARE VERDICT: PASS", inv_txt)

        # Verify belt_truth_run.word / exit_code / invalid_reasons on an invalid run
        import belt_truth_run as R
        res_inv = {"valid": False, "pass": None, "rows": [row_b_inv],
                   "stations": {"A": {"validity": {"why": ["UPS 57.5 < 59"]}}}}
        self.assertEqual(R.word(res_inv), "INVALID")
        self.assertEqual(R.exit_code(res_inv), 2)
        self.assertEqual(R.invalid_reasons(res_inv), ["station A: UPS 57.5 < 59"])

        # Clean valid A -> B improvement passes
        cmp_ok = C.compare_regressions([row_a_a, row_a_u], [row_b_a, dict(row_a_u, rewrites_s=5.0)])
        self.assertEqual(cmp_ok["status"], "PASS")
        self.assertEqual(cmp_ok["exit_code"], 0)

    def test_v2_draw_clock_telemetry_informational(self):
        """draw_clock_offset_stats surfaces (t - t2[0]) median/p95 strictly info-only without altering scoring."""
        import belt_truth_actions as BA
        with tempfile.TemporaryDirectory() as d:
            p = pathlib.Path(d) / "client_draw.jsonl"
            lines = [
                {"f": 1, "t": 105.0, "g": 120.0, "t2": [100.0, 112], "vr": [0, 0, 1, 1], "k": []},
                {"f": 2, "t": 106.0, "g": 121.0, "t2": [100.5, 112], "vr": [0, 0, 1, 1], "k": []},
                {"f": 3, "t": 107.0, "g": 122.0, "t2": [101.0, 112], "vr": [0, 0, 1, 1], "k": []},
            ]
            p.write_text("\n".join(json.dumps(x) for x in lines) + "\n", encoding="utf-8")
            clocks = BA.read_frame_clocks(p)
            frames = [(1, 105.0, [0, 0, 1, 1], [], 10), (2, 106.0, [0, 0, 1, 1], [], 26), (3, 107.0, [0, 0, 1, 1], [], 42)]
            dc = C.draw_clock_offset_stats(frames, clocks)
            self.assertEqual(dc, {"lag_med": 5.5, "lag_p95": 6.0, "n": 3})
            self.assertIsNone(C.draw_clock_offset_stats(frames, {1: (None, None)}))
            # v1/v2 pass/fail gates stay unchanged when informational keys exist on rows.
            fail_row = {"segment": "s0", "region": "sparse", "game_items": 100, "drawn_pct": 0.0, "strict_pct": 0.0,
                        "phantom_pct": 100.0, "lattice_pct": 0.0,
                        "holes": 2, "holes_any": 2, "hole_items_max": 29, "hole_tiles_max": 28.25, "hole_ticks_max": 717,
                        "backward": 0, "setbacks": 0, "spread_max": 0.0, "untouched_rewrites": 0, "big_drops": 0,
                        "lag_median": None, "lag_p95": None, "rewrites_s": 0.0, "rewrites_changed_s": 0.0,
                        "bs_kb_s": None, "ups_avg": 60.0, "ups_min": 59.0, "fps_avg": 60.0, "fps_low1": 59.0,
                        "verdict": "FAIL: drawn 0.00% < 99%", "valid": True,
                        "v2_draw_clock_lag_med": dc["lag_med"], "v2_draw_clock_lag_p95": dc["lag_p95"]}
            pass_row = dict(fail_row, drawn_pct=100.0, strict_pct=100.0, phantom_pct=0.0, holes=0, holes_any=0,
                            verdict="PASS (ideal)")
            self.assertEqual(C.compare_regressions([fail_row], [fail_row])["status"], "FAIL")
            self.assertEqual(C.compare_regressions([pass_row], [pass_row])["status"], "PASS")
            self.assertTrue(C.verdict(fail_row, C.GATES["other"]).startswith("FAIL"))
            self.assertIn("PASS (ideal)", C.format_table([pass_row]))


if __name__ == "__main__":
    unittest.main()
