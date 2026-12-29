#!/usr/bin/env python3
"""The belt playback side by side's own arithmetic, no window and no fixture (group belt-playback): the sample file
(tools/belt_playback_make.py), the bridge messages made from one (tools/belt_playback_pb.py), the stretch picked from a recording, the pictures matched by belt tick
(tools/belt_playback_clip.py) and the replay's --no-focus."""

import json
import pathlib
import struct
import sys
import tempfile
import types
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
try:
    import numpy as np
except ImportError:
    print("test_belt_playback: SKIP (no numpy)")
    sys.exit(0)
import belt_playback_clip as P  # noqa: E402
import belt_playback_make as M  # noqa: E402
import belt_playback_pb as B  # noqa: E402
import belt_truth_fixture as F  # noqa: E402
import protocol  # noqa: E402


def truth(places, length=256, kind="transport-belt"):
    """One lane along x from its front at x 10; places: ticks by item, -1 = not on it."""
    place = np.array(places, np.int32)
    lane = [0, 1, 1, 0, length / 256.0, None, kind, None, [2560, 0, 2560 + length, 0]]
    return types.SimpleNamespace(lanes=[lane], length=np.array([length]), place=place,
                                 lane=np.where(place >= 0, 0, -1), ticks=list(range(100, 100 + len(place))))


class Make(unittest.TestCase):
    def test_words(self):
        a = {0: (np.array([5, 6]), np.array([0, 64])), 1: (np.array([7]), np.array([10])), 2: (np.array([8]), np.array([9]))}
        b = {0: (np.array([5, 6]), np.array([-0, 64])), 1: (np.array([7]), np.array([2]))}
        self.assertEqual(M.sample_words(a, b), [1, -1, -8, 2, 0])  # same: left out; moved on alike; emptied
        self.assertEqual(M.sample_words({}, {3: b[1]}), [3, 1, 7, 2])

    def test_path(self):
        links = {1: {2: 1, 3: 1}, 2: {4: 1}, 3: {}, 4: {5: 1}}
        self.assertEqual(M.shortest_path(links, 1, 5), [1, 2, 4, 5])
        self.assertIsNone(M.shortest_path(links, 3, 5))


def line(unit, lane, x, length=1.0, kind="transport-belt"):
    """A lane along x: its front at x, its start at x + length."""
    return [0, unit, lane, 0, length, 0.03125, kind, kind, [int(x * 256), 0, int((x + length) * 256) - 1, 0]]


class Messages(unittest.TestCase):
    def bridge(self, lanes, links=None, cap=900):
        return B.Bridge(lanes, B.next_lanes(lanes, links or {}), {7: (30, 2)}, (0.0, 0.0), cap, 6)

    def test_lines_and_phases(self):
        lanes = [line(1, 1, 0), line(2, 1, 1), line(3, 1, 2, 0.7, "splitter"), line(3, 5, 2, 0.5, "splitter"), line(4, 1, 9)]
        nexts = B.next_lanes(lanes, {2: {3: 5}})
        self.assertEqual(nexts, {1: 0, 3: 1}, "a splitter's input leads nowhere, a gap joins nothing")
        b = self.bridge(lanes)
        b.tick(600, {})
        self.assertEqual({b.phase[0], b.phase[1], b.phase[3]}, {b.phase[0]}, "a joined line, one phase")
        self.assertEqual(len({b.phase[j] for j in (0, 2, 4)}), 3, "the others on the least used")

    def test_listed(self):
        b = self.bridge([line(1, 1, 0)])
        listed = {}
        for t in range(600, 600 + 6 * 24):
            rows = {0: [(7, 200)]} if t < 630 else {0: [(7, 100)]}
            m = b.tick(t, rows)
            self.assertEqual(protocol.problems(m), [])
            if m["l"]:
                listed[(t - 600) // 6] = (m["l"], m["n"])
        self.assertEqual([k for k in listed if k < 10], [0, 1, 5, 6], "its first reading twice, a change twice")
        self.assertTrue({10, 20} <= set(listed), "and every tenth reading: %s" % sorted(listed))
        self.assertEqual(listed[0], ([9, 1, 7, 200], [7, 30, 2]))
        self.assertEqual(listed[1][1], [7, 30, 2], "an item is told twice")
        self.assertEqual(listed[5][1], [], "then only on its turns")

    def test_nearest_belts_only(self):
        b = self.bridge([line(9, 1, 30), line(1, 1, 0), line(1, 2, 0), line(2, 1, 5)], cap=3)
        self.assertEqual(sorted(b.pending), [1, 2, 3])

    def test_walk(self):
        lanes = [line(u, 1, 4 * u) for u in range(1, 11)]  # (belts four tiles apart along x)
        b = self.bridge(lanes, cap=3)
        for t in range(600, 612):
            b.tick(t, {})
        first, gone, still = set(b.phase), [], {}
        for t in range(612, 700):
            b.move((0.0, 0.0) if t < 620 else (24.0, 0.0), t)
            m = b.tick(t, {})
            self.assertEqual(protocol.problems(m), [])
            gone += m["d"]
            still = set(b.phase)
        self.assertEqual(len(first), 3)
        self.assertEqual(len(still), 3)
        self.assertEqual(sorted(gone), sorted(2 * [b.key[j] for j in first - still]), "each lane that left told twice")
        self.assertTrue(first - still, "the set moved")
        self.assertEqual(sum(b.load), 3, "and their room is free again")

    def test_woven_in(self):
        def record(tick, extra=()):
            p = protocol.encode_datagram(list(extra) + [protocol.encode_frame(protocol.KIND_DG, struct.pack("<III", 1, tick, 0))], 8)
            return struct.pack("<IQI", len(p), 5, 6) + p
        frame = [protocol.encode_frame(protocol.KIND_PB, protocol._pb_body({"k": k, "e": 6, "on": 1})) for k in (10, 11, 99)]
        got, left = B.weave(record(10) + record(12), [(12, frame[1]), (10, frame[0]), (99, frame[2])])
        self.assertEqual(left, 1, "one past the end")
        n = struct.unpack_from("<I", got)[0]
        first, second = got[16:16 + n], got[32 + n:]
        self.assertEqual([(m["t"], m["k"]) for m in protocol.split_datagram(first)], [("pb", 10), ("dg", 10)])
        self.assertEqual([(m["t"], m["k"]) for m in protocol.split_datagram(second)], [("pb", 11), ("dg", 12)])


class Pick(unittest.TestCase):
    def test_hop_only_on_a_full_lane_after_standing(self):
        full = [[0, 64, 128, 192]] * 10 + [[-1, 56, 120, 184]]
        got = P.hops(truth(full))
        self.assertEqual(got[:, 0].tolist(), [10, 10, 10])
        self.assertEqual(got[:, 1].tolist(), [10.25, 10.5, 10.75])  # where they stood
        self.assertEqual(len(P.hops(truth([[0, 64, 192]] * 10 + [[-1, 56, 184]]))), 0, "a gap: not full")
        self.assertEqual(len(P.hops(truth(full[7:]))), 0, "stood too short")
        self.assertEqual(len(P.hops(truth([[64 + 192 - 8 * i, 248] for i in range(12)]))), 0, "moving all along")

    def test_stretch(self):
        found = np.array([(t, 3.0, 0.0) for t in range(500, 520)] + [(t, 9.0, 0.0) for t in range(300, 310)]
                         + [(400, 3.0, 50.0)] * 99, np.float64)  # (the last ones out of the view)
        i, x, n, _ = P.pick(found, 1000, 100, (0.0, -8.0, 12.0, 8.0), 4.0, settle=60)
        self.assertEqual(n, 20)
        self.assertTrue(i <= 500 and i + 100 >= 520 and abs(x - 3.0) <= 2.0)
        self.assertGreaterEqual(P.pick(found, 1100, 100, (0.0, -8.0, 12.0, 8.0), 4.0)[0], P.SETTLE)
        with self.assertRaises(SystemExit):
            P.pick(found, 150, 100, (0.0, -8.0, 12.0, 8.0), 4.0)


class Pictures(unittest.TestCase):
    def test_by_tick(self):
        with tempfile.TemporaryDirectory() as d:
            d = pathlib.Path(d)
            lines = [{"log": "on", "f": 1}] + [{"f": f, "t": 0, "presented": 100.0 + (f - 10)} for f in range(10, 20)]
            (d / "log.jsonl").write_text("\n".join(json.dumps(x) for x in lines) + '\n{"f": 20, "presented": 1', "utf-8")
            for i, f in enumerate(range(11, 20)):
                (d / ("burst_%04d_f%d.png" % (i + 1, f))).write_bytes(b"")
            shots = P.shot_ticks(d / "log.jsonl", d)
            self.assertEqual([s[0] for s in shots], [100.0 + i for i in range(9)])  # the frame before's tick
            got, off = P.match(shots, 102, 3)
            self.assertEqual([g.name for g in got], ["burst_%04d_f%d.png" % (i + 1, i + 11) for i in (2, 3, 4)])
            self.assertEqual(off, 0.0)
            self.assertEqual(P.match(shots, 107, 3)[1], 1.0)

    def test_playback_line(self):
        with tempfile.TemporaryDirectory() as d:
            f = pathlib.Path(d) / "client.out"
            f.write_text('[playback] C:/x.zbp\n[playback] { "violations": 0 }\nx\n[playback] { "violations": 2 }\n', "utf-8")
            self.assertEqual(P.playback_stats(f), {"violations": 2})
            f.write_text("nothing\n", "utf-8")
            self.assertIsNone(P.playback_stats(f))


class NoFocus(unittest.TestCase):
    def test_file(self):
        with tempfile.TemporaryDirectory() as d:
            cfg = pathlib.Path(d) / "override.cfg"
            with F.no_focus(False, d):
                self.assertFalse(cfg.exists())
            with self.assertRaises(ValueError):
                with F.no_focus(True, d):
                    self.assertIn("no_focus=true", cfg.read_text("utf-8"))
                    raise ValueError
            self.assertFalse(cfg.exists(), "gone after an error too")
            cfg.write_text("[x]\n", "utf-8")
            with self.assertRaises(SystemExit):
                with F.no_focus(True, d):
                    pass
            self.assertEqual(cfg.read_text("utf-8"), "[x]\n", "another one's file is left alone")


if __name__ == "__main__":
    unittest.main()
