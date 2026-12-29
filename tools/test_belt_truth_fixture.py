#!/usr/bin/env python3
"""Unit tests for the belt truth test's fixtures (tools/belt_truth_fixture.py) and the truth formats they use
(tools/belt_truth_compare.py: the delta format, the compact TickRows): pure Python, no game, no window.

- the recording's side files (.frames, .sends.jsonl) and the stream read back; a fixture folder's checks;
- the delta truth read back as the full one, tick for tick (unchanged lines left out, a line moved as one `j, -1, s`,
  a line emptied), compact or not; the comparison's table equal with the compact truth (a fixture's) and without;
- the spread over repeats, the replay against the live table, the request counts, the warnings (a bridge mod that
  differs from the recording's), the walk and view rectangles, the standard save's fallback.
"""
import collections
import contextlib
import gzip
import io
import json
import pathlib
import struct
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import belt_truth_compare as C  # noqa: E402
import belt_truth_fixture as F  # noqa: E402
import belt_truth_track as T  # noqa: E402
import test_belt_truth_compare as TC  # noqa: E402


def write_stream(path, datagrams):
    with open(path, "wb") as f:
        for i, d in enumerate(datagrams):
            f.write(struct.pack("<IqI", len(d), 1000 * i, i))
            f.write(d)


def write_frames(path, rows):
    with open(path, "wb") as f:
        f.write(b"F3DF" + struct.pack("<I", 1))
        for fr, dt, n in rows:
            f.write(struct.pack("<IdI", fr, dt, n))


def full_lines(ticks):
    """{tick: {line: [(uid, place 1/256)]}} -> full-format jsonl lines."""
    out = []
    for t in sorted(ticks):
        l = []
        for j in sorted(ticks[t]):
            items = ticks[t][j]
            if items:
                l += [j, len(items)]
                for u, p in items:
                    l += [u, p]
        out.append(json.dumps({"t": t, "l": l, "u": []}))
    return out


def delta_lines(ticks):
    """The recorder's delta format (belt_truth_track.RECORD_LUA, DELTA 1) made from the same ticks."""
    out, prev = [], {}
    for t in sorted(ticks):
        l = []
        lines = set(ticks[t]) | set(prev)
        for j in sorted(lines):
            cur = ticks[t].get(j, [])
            old = prev.get(j, [])
            if cur == old:
                continue
            if cur and len(cur) == len(old) and [u for u, _ in cur] == [u for u, _ in old]:
                shifts = {p - q for (_, p), (_, q) in zip(cur, old)}
                if len(shifts) == 1:
                    l += [j, -1, shifts.pop()]
                    prev[j] = cur
                    continue
            l += [j, len(cur)]
            for u, p in cur:
                l += [u, p]
            prev[j] = cur
        out.append(json.dumps({"t": t, "d": 1, "l": l, "u": []}))
    return out


def sample_ticks():
    """Three lines over 6 ticks: line 1 flows (all items move 32), line 2 stands, line 3 gains an item, then empties."""
    ticks = {}
    for k, t in enumerate(range(500, 506)):
        rows = {1: [(10, 64 + 32 * k), (11, 128 + 32 * k)], 2: [(20, 100), (21, 164)]}
        if k < 3:
            rows[3] = [(30, 10 + k)] if k < 2 else [(30, 12), (31, 200)]
        elif k == 4:
            rows[3] = [(32, 5)]
        ticks[t] = rows
    return ticks


class TestFormats(unittest.TestCase):
    def test_frames_and_stream(self):
        with tempfile.TemporaryDirectory() as d:
            d = pathlib.Path(d)
            write_stream(d / "stream.bin", [b"abc", b"defgh"])
            write_frames(d / "stream.bin.frames", [(7, 1 / 60, 0), (8, 0.02, 2)])
            self.assertEqual(F.stream_count(d / "stream.bin"), (2, 8))
            fr = F.read_frames(d / "stream.bin.frames")
            self.assertEqual([(f, n) for f, _, n in fr], [(7, 0), (8, 2)])
            self.assertAlmostEqual(fr[1][1], 0.02)
            (d / "bad.frames").write_bytes(b"nope")
            with self.assertRaises(ValueError):
                F.read_frames(d / "bad.frames")

    def test_sends_and_requests(self):
        with tempfile.TemporaryDirectory() as d:
            p = pathlib.Path(d) / "s.jsonl"
            p.write_text("\n".join([json.dumps({"f": 3, "s": {"hello": 1, "bre": 2}}), json.dumps({"f": 9, "s": {"bre": 1}}),
                                    json.dumps({"done": 10, "datagrams": 5})]) + "\n")
            sends, done = F.read_sends(p)
            self.assertEqual(done["done"], 10)
            self.assertEqual(sends[3]["bre"], 2)
        live = {3: collections.Counter({"bre": 2}), 50: collections.Counter({"bre": 7})}
        rep = {3: collections.Counter({"bre": 3, "gre": 1})}
        tab = F.request_table(live, rep, 0, 10)
        self.assertEqual(tab, {"bre": (2, 3), "gre": (0, 1)})  # (live's frame 50 lies past the replay's)
        text = F.format_requests(tab)
        self.assertIn("2 requests more than the live client made went unanswered", text)
        self.assertIn("belt re-read", text)

    def test_delta_reads_as_full(self):
        ticks = sample_ticks()
        with tempfile.TemporaryDirectory() as d:
            d = pathlib.Path(d)
            (d / "full.jsonl").write_text("\n".join(full_lines(ticks)) + "\n" + json.dumps({"done": 505, "names": []}) + "\n")
            dl = delta_lines(ticks)
            self.assertIn('"d": 1', dl[1])
            self.assertIn("-1, 32", dl[1])  # (line 1 moved as one)
            self.assertNotIn("[2, 2", dl[1])  # (line 2 unchanged: left out)
            with gzip.open(d / "delta.jsonl.gz", "wt") as f:
                f.write("\n".join(dl) + "\n" + json.dumps({"done": 505, "names": []}) + "\n")
            a, _, _ = C.read_truth(d / "full.jsonl")
            b, _, _ = C.read_truth(C.existing(d / "delta.jsonl"))
            self.assertEqual(sorted(a), sorted(b))
            for t in a:
                self.assertEqual(sorted(a[t]), sorted(b[t]), t)
            self.assertEqual(sorted(j for j, _, _ in b[505]), [1, 1, 2, 2])  # (line 3 emptied)
            if C.USE_NP:
                c, _, _ = C.read_truth(C.existing(d / "delta.jsonl"), compact=True)
                self.assertIsInstance(c, C.TickRows)
                for t in a:
                    self.assertEqual(sorted(a[t]), sorted(c.get(t)), t)
                f2, _, _ = C.read_truth(d / "full.jsonl", compact=True)
                for t in a:
                    self.assertEqual(sorted(a[t]), sorted(f2[t]), t)

    def test_record_lua_has_delta(self):
        lua = T.RECORD_LUA % {"rects": "{0, 0, 1, 1}", "name": "x", "ticks": 10, "delta": 1, "flush": 60, "follow": 23.2, "lead": 120, "every": 1}
        self.assertIn("local DELTA = 1", lua)
        self.assertIn("local FOLLOW = 23.2", lua)
        self.assertIn('"d":1', lua)
        self.assertIn("row_out[rn] = -1", lua)


@unittest.skipUnless(C.USE_NP, "the compact truth needs numpy")
class TestCompactAnalysis(TC.Base):
    """The comparison gives the same table with a fixture's compact truth as with the dict (a hole and a phantom in)."""

    def test_same_table(self):
        def edit(f, t, d):
            out = [p for p in d if not (3.0 <= p[0] <= 4.0)]
            return out + [(7.6, 0.5, "iron-plate", 0)]
        frames = self.frames(edit)
        a = self.run_an(frames).table()
        tr = C.TickRows()
        import numpy as np
        for t, row in self.ticks.items():
            tr.put(t, np.array([r[0] for r in row], np.int32), np.array([r[1] for r in row], np.int64),
                   np.array([r[2] for r in row], np.float32))
        b = C.Analysis(self.lanes, tr, self.items, frames, [], self.rects, ["packed-straight"],
                       packed=["packed-straight"], settle_s=0.0).run().table()
        for k in ("drawn_pct", "phantom_pct", "holes", "holes_any", "hole_items_max", "backward", "setbacks", "frozen_pct"):
            self.assertEqual(a[0][k] if not isinstance(a[0][k], float) else round(a[0][k], 6),
                             b[0][k] if not isinstance(b[0][k], float) else round(b[0][k], 6), k)
        self.assertGreater(a[0]["holes_any"], 0)
        # the frames as a fixture reads them (DrawnPts arrays) give the same table too
        cf = [(f, t, vr, C.DrawnPts([[nm, lat, 1, [v for x, y, n2, l2 in d if n2 == nm and l2 == lat
                                                  for v in (round(x * 256), round(y * 256))]]
                                     for nm, lat in sorted({(p[2], p[3]) for p in d})]), ms)
              for f, t, vr, d, ms in frames]
        c = C.Analysis(self.lanes, tr, self.items, cf, [], self.rects, ["packed-straight"],
                       packed=["packed-straight"], settle_s=0.0).run().table()
        for k in ("drawn_pct", "holes", "holes_any", "backward", "setbacks"):
            self.assertAlmostEqual(a[0][k], c[0][k], places=3, msg=k)

    def test_read_client_compact(self):
        with tempfile.TemporaryDirectory() as d:
            p = pathlib.Path(d) / "log.jsonl"
            p.write_text("\n".join(json.dumps({"f": i, "t": 100.0 + i, "vr": [0, 0, 1, 1], "ms": i,
                                               "k": [["iron-plate", 0, 1, [256 * i, 64, 300, -12]], ["gear", 1, 0, [1, 2]]]})
                                   for i in range(3)) + "\n")
            a = C.read_client(p)[0]
            b = C.read_client(p, compact=True)[0]
            self.assertIsInstance(b[0][3], C.DrawnPts)
            for fa, fb in zip(a, b):
                self.assertEqual(fa[3], list(fb[3]))  # (the hidden kind left out both ways)


class TestReports(unittest.TestCase):
    def rows(self, holes, drawn):
        return {"rows": [{"segment": "s0 (start)", "region": "save", "holes": holes, "holes_any": holes, "drawn_pct": drawn,
                          "backward": 0, "lag_median": None}]}

    def test_spread(self):
        sp = F.spread([self.rows(2, 99.5), self.rows(5, 99.1), self.rows(2, 99.5)])
        d = sp[("", "s0 (start)", "save")]
        self.assertEqual(d["holes"], (2, 5))
        self.assertEqual(d["drawn_pct"], (99.1, 99.5))
        self.assertNotIn("lag_median", d)
        text = F.format_spread(sp, 3)
        self.assertIn("holes 2..5", text)
        self.assertIn("backward 0", text)

    def test_vs_live(self):
        cmp = F.compare_live(self.rows(4, 98.0)["rows"], [self.rows(2, 99.0), self.rows(4, 99.0)])
        self.assertEqual(cmp[("", "s0 (start)", "save")]["holes"], (4, 3.0))
        self.assertIn("holes 4.00 -> 3.00", F.format_vs_live(cmp))


class TestAsks(unittest.TestCase):
    HELLO = {"t": "hello", "v": 1, "sid": "a", "w": 0, "bs": 1, "sxp": 1}

    def write(self, path, cmds):
        with open(path, "w", encoding="utf-8") as f:
            for i, c in enumerate(cmds):
                f.write(json.dumps({"f": i, "s": {c["t"]: 1}, "c": [c]}) + "\n")
            f.write(json.dumps({"done": len(cmds)}) + "\n")

    def test_same_stream_asked(self):
        with tempfile.TemporaryDirectory() as d:
            live, rep = pathlib.Path(d) / "l.jsonl", pathlib.Path(d) / "r.jsonl"
            self.write(live, [self.HELLO, dict(self.HELLO, w=1), {"t": "bfar", "r": 440, "n": 128, "m": 6000}])
            # (another session id, welcomed or not, the frame-time governor's cap m: the same stream asked for)
            self.write(rep, [dict(self.HELLO, sid="b"), {"t": "bfar", "r": 440, "n": 128, "m": 3072}])
            self.assertEqual(F.ask_differences(F.read_asks(live), F.read_asks(rep)), [])

    def test_new_capability_or_square(self):
        with tempfile.TemporaryDirectory() as d:
            live, rep = pathlib.Path(d) / "l.jsonl", pathlib.Path(d) / "r.jsonl"
            self.write(live, [self.HELLO, {"t": "bfar", "r": 440, "n": 128, "m": 6000}])
            self.write(rep, [dict(self.HELLO, fs=1), {"t": "bfar", "r": 640, "n": 128, "m": 6000}])
            diff = F.ask_differences(F.read_asks(live), F.read_asks(rep))
            self.assertTrue(any("hello" in x and '"fs": 1' in x for x in diff))
            self.assertTrue(any("bfar" in x and '"r": 640' in x for x in diff))
            self.assertTrue(any("recorded client sent a bfar" in x for x in diff))

    def test_old_log_not_compared(self):
        with tempfile.TemporaryDirectory() as d:
            old = pathlib.Path(d) / "o.jsonl"
            old.write_text(json.dumps({"f": 0, "s": {"hello": 1}}) + "\n")
            self.assertIsNone(F.read_asks(old))
            self.assertIsNone(F.read_asks(pathlib.Path(d) / "missing.jsonl"))
            self.assertEqual(F.ask_differences(None, {"hello": {"x"}}), [])

    def test_new_belt_requests(self):
        tab = {"bre": (10, 14), "bfar": (3, 3), "sub": (1, 9), "bfr": (2, 1), "gre": (336, 338)}
        self.assertEqual(F.new_belt_requests(tab), {"bre": 4})  # (gre +2: an unchanged replay's own wobble)


class TestSides(unittest.TestCase):
    def rows(self, holes, backs):
        return {"rows": [{"segment": "s0 (start)", "region": "save", "holes": holes, "backward": backs, "drawn_pct": 99.0}]}

    def test_compare_sides(self):
        a = [self.rows(10, 100), self.rows(14, 120)]
        b = [self.rows(12, 300), self.rows(13, 320)]
        cmp = F.compare_sides(a, b)
        d = cmp[("", "s0 (start)", "save")]
        self.assertFalse(d["holes"][2])  # (12..13 lies within 10..14: noise)
        self.assertTrue(d["backward"][2])  # (300..320 past 100..120: a real difference)
        text = F.format_sides(cmp, 2, 2)
        self.assertIn("holes 10..14 -> 12..13,", text)
        self.assertIn("backward 100..120 -> 300..320 *", text)


class TestPathsAndPorts(unittest.TestCase):
    def test_fixture_path(self):
        self.assertEqual(F.fixture_path("bus-stand"), F.fixtures_dir() / "bus-stand")
        p = pathlib.Path(tempfile.gettempdir()) / "fx"
        self.assertEqual(F.fixture_path(str(p)), p)
        self.assertEqual(F.fixture_path("sub/fx"), pathlib.Path("sub/fx"))

    def test_ports_and_lock(self):
        import belt_truth_run as R
        try:
            a = R.parse(["--record", "x"])
            self.assertEqual((R.PORTS, R.CLIENT_PORT, a.lock_id), ((37600, 37601, 37602), 37602, "belt-fixture"))
            a = R.parse(["--fixture", "x", "--port-base", "37700"])
            self.assertEqual(R.PORTS[0], 37700)
            self.assertIsNone(a.fps_cap)  # (a replay picks its own cap)
            a = R.parse([])
            self.assertEqual((R.PORTS[0], a.lock_id, a.fps_cap, a.fps_auto), (36900, R.BRANCH, 150, True))  # (every tier, until the game has told its belts)
        finally:
            R.set_ports(36900)

    def test_lockstep(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertFalse(F.lockstep(d, []))
            (pathlib.Path(d) / "stream.bin.jobs").write_text("0 1 2.0\n")
            self.assertTrue(F.lockstep(d, []))
            self.assertFalse(F.lockstep(d, ["--belt-replay-lockstep=off"]))


class TestSampledTruth(unittest.TestCase):
    def full(self):
        # line 1: two items moving 0.03 a tick; item 9 leaves line 1 for line 2 at tick 5; item 7 appears at tick 3
        out = {}
        for t in range(9):
            row = [(1, 5, 1.0 + 0.03 * t), (1, 6, 1.5 + 0.03 * t)]
            row.append((1, 9, 0.9 + 0.03 * t) if t < 5 else (2, 9, 0.03 * (t - 5)))
            if t >= 3:
                row.append((3, 7, 0.2))
            out[t] = sorted(row)
        return out

    def test_fill_plain(self):
        full = self.full()
        sampled = {t: list(r) for t, r in full.items() if t % 4 == 0}
        C.fill_ticks(sampled)
        self.assertEqual(sorted(sampled), list(range(9)))
        for t in range(9):
            got = {u: (j, p) for j, u, p in sampled[t]}
            want = {u: (j, p) for j, u, p in full[t]}
            for u in (5, 6):
                self.assertAlmostEqual(got[u][1], want[u][1], places=6)  # (uniform motion: exact)
            self.assertLessEqual(abs(len(got) - len(want)), 1)  # (an item appearing: within half the interval)

    def test_fill_compact(self):
        if not C.USE_NP:
            self.skipTest("numpy")
        import numpy as np
        full = self.full()
        rows = C.TickRows()
        for t, r in full.items():
            if t % 2 == 0:
                rows.put(t, np.array([x[0] for x in r], np.int32), np.array([x[1] for x in r], np.int64),
                         np.array([x[2] for x in r], np.float32))
        C.fill_ticks(rows, compact=True)
        self.assertIn(1, rows)
        got = {u: (j, p) for j, u, p in rows.get(1)}
        self.assertAlmostEqual(got[5][1], 1.03, places=5)
        self.assertAlmostEqual(got[6][1], 1.53, places=5)

    def test_every_tick_unchanged(self):
        full = self.full()
        copy = {t: list(r) for t, r in full.items()}
        C.fill_ticks(copy)
        self.assertEqual(copy, full)

    def test_record_lua_every(self):
        lua = T.RECORD_LUA % {"rects": "{0, 0, 1, 1}", "name": "x", "ticks": 10, "delta": 1, "flush": 30,
                              "follow": 0, "lead": 120, "every": 2}
        self.assertIn("(t - from) % 2 ~= 0", lua)


class TestValidityGate(unittest.TestCase):
    def test_ups(self):
        import belt_truth_run as R
        self.assertIsNone(R.ups_stats([[0.0, 100]]))
        u = R.ups_stats([[0.0, 0], [1.0, 60], [2.0, 120], [3.0, 150], [4.0, 210]])
        self.assertEqual((u["avg"], u["min"]), (52.5, 30.0))
        self.assertEqual(R.validity(u, {"slow_pct": 0.0, "target_ms": 16.7}), ["UPS 52.50 on average < 59.5 (its worst second 30.0)"])
        near = R.ups_stats([[0.0, 0], [10.0, 5946 // 10], [100.0, 5946]])  # (59.46: 59.5 only when rounded)
        self.assertEqual((near["avg"], len(R.held(near, {"target_ms": 1000.0 / 60}))), (59.5, 1))

    def test_fps_held(self):
        """58 fps on average and 50 in every second, of 60; a heavy log shows there and nowhere else."""
        import belt_truth_run as R
        ups = {"avg": 60.0, "min": 59.0}

        def run(per_second, cap=60):
            ms = [0.0]
            for n in per_second:
                ms += [ms[-1] + 1000.0 * (i + 1) / n for i in range(n)]
            return R.fps_stats(ms, cap)
        good, one_bad, logged = run([60] * 30), run([60] * 12 + [49] + [60] * 17), run([45] * 30)
        self.assertEqual((good["avg"], good["worst_s"], R.held(ups, good)), (60.0, 60, []))
        self.assertEqual(R.held(ups, one_bad), ["49 fps in the worst second (no. 13) < 50"])
        self.assertEqual(len(R.held(ups, logged)), 2)
        self.assertIn("45.0 fps on average < 58", R.held(ups, logged))
        self.assertTrue(any("on average" in w for w in R.validity(ups, logged)))
        self.assertEqual(R.held(ups, run([57] * 30))[0], "57.0 fps on average < 58")
        self.assertEqual(R.held(ups, run([50] + [60] * 29)), [])
        self.assertEqual(R.held(ups, run([90] * 10, 0)), [])  # (no cap: held to 60)
        for cap in (75, 120, 150):  # (the same figures whatever the cap)
            self.assertEqual(R.held(ups, run([60] * 10, cap)), [])
            self.assertEqual(R.held(ups, run([90] * 9 + [49], cap)), ["49 fps in the worst second (no. 10) < 50"])
        self.assertEqual(R.held(ups, run([30] * 10, 30)), ["a cap of 30 frames a second: belts are judged at 60 or more"])
        self.assertTrue(R.validity(ups, run([30] * 10, 30)))
        self.assertEqual(R.held(None, None), ["UPS unmeasured", "fps unmeasured"])

    def test_fps(self):
        import belt_truth_run as R
        ms, t = [], 0.0
        for i in range(1000):
            t += 50.0 if i % 50 == 49 else 1000.0 / 60  # (one long frame in 50: 2%)
            ms.append(t)
        f = R.fps_stats(ms, 60)
        self.assertAlmostEqual(f["slow_pct"], 2.0, delta=0.15)
        self.assertEqual(f["over2x"], 20)
        self.assertTrue(any("under the cap" in w for w in R.validity({"avg": 60.0}, f)))
        steady = R.fps_stats([i * 1000.0 / 60 for i in range(600)], 60)
        self.assertEqual((steady["slow_pct"], steady["over2x"]), (0.0, 0))
        self.assertEqual(R.validity({"avg": 59.6}, steady), [])
        self.assertIsNone(R.fps_stats([0, 16], 60))

    def test_station_validity_and_words(self):
        import belt_truth_run as R
        info = {"stations": {"A": {"ups_samples": [[0.0, 1000], [1.0, 1060], [2.0, 1120]]}}}
        frames = [(i, 1000 + i, None, None, i * 1000.0 / 60) for i in range(120)]
        v = R.station_validity(info, "A", frames, 60)
        self.assertEqual(v["why"], [])
        self.assertIn("VALID", R.validity_text(v))
        info["recorded_validity"] = {"A": {"ups": None, "fps": None, "why": ["UPS 40 < 59"]}}
        self.assertTrue(R.station_validity(info, "A", [], 60)["replay"])
        self.assertEqual(R.word({"pass": None, "rows": [{"verdict": "OK"}]}), "INVALID")
        red = R.word({"pass": None, "rows": [{"verdict": "FAIL: holes"}, {"verdict": "OK"}]})
        self.assertEqual(red, "INVALID (and FAIL by its gates: 1 of 2 regions red)")
        self.assertEqual(R.exit_code({"pass": None}), 2)
        self.assertEqual((R.word({"pass": True, "rows": [1]}), R.exit_code({"pass": False})), ("PASS", 1))

    def test_defaults(self):
        import belt_truth_run as R
        try:
            a = R.parse([])
            self.assertEqual((a.priority, a.fps_cap, a.recorder, a.client_log), ("normal", 150, "on", "full"))
        finally:
            R.set_ports(36900)


    def test_a_low_cap_is_refused(self):
        import belt_truth_run as R
        try:
            with mock.patch("belt_truth_fixture.standard_save", return_value=pathlib.Path("standard.zip")):  # (not every PC has it)
                self.assertEqual(R.parse(["--release", "--fps-cap", "60"]).fps_cap, 60)
                with self.assertRaises(SystemExit) as e, contextlib.redirect_stdout(io.StringIO()) as said:
                    R.parse(["--release", "--fps-cap", "30"])
            self.assertEqual(e.exception.code, 2)
            self.assertIn("a cap of 30", said.getvalue())
        finally:
            R.set_ports(36900)


class TestFixtureFolder(unittest.TestCase):
    def make(self, d):
        d = pathlib.Path(d)
        write_stream(d / "stream.bin", [b"x" * 10, b"y" * 3])
        write_frames(d / "stream.bin.frames", [(1, 1 / 60, 0), (2, 1 / 60, 2)])
        (d / "bt_save_lanes.json").write_text("{}")
        with gzip.open(d / "bt_save_truth.jsonl.gz", "wt") as f:
            f.write("")
        meta = {"format": F.FORMAT, "name": "t", "run": {"stations": {"save": {}}}, "mod": {"hash": "0" * 40, "commit": "abc"}}
        (d / "fixture.json").write_text(json.dumps(meta))
        return meta

    def test_check(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(F.check_fixture(d), ["no fixture.json"])
            self.make(d)
            self.assertEqual(F.check_fixture(d), [])
            write_frames(pathlib.Path(d) / "stream.bin.frames", [(1, 1 / 60, 5)])
            self.assertEqual(F.check_fixture(d), [])  # (a few datagrams the killed client never flushed: tolerated)
            write_frames(pathlib.Path(d) / "stream.bin.frames", [(1, 1 / 60, 60)])
            self.assertTrue(any("route 60 datagrams" in b for b in F.check_fixture(d)))
            (pathlib.Path(d) / "bt_save_truth.jsonl.gz").unlink()
            self.assertTrue(any("bt_save_truth" in b for b in F.check_fixture(d)))

    def test_old_format_refused(self):
        with tempfile.TemporaryDirectory() as d:
            meta = self.make(d)
            meta["format"] = 0
            (pathlib.Path(d) / "fixture.json").write_text(json.dumps(meta))
            self.assertTrue(any("record it again" in b for b in F.check_fixture(d)))

    def test_warnings(self):
        with tempfile.TemporaryDirectory() as d:
            meta = self.make(d)
            w = F.warnings_for(meta)
            self.assertTrue(any("bridge mod differs" in x for x in w))
            meta["mod"]["hash"] = F.mod_hash()
            meta["slow"], meta["ups"] = True, {"save": 41.0}
            w = F.warnings_for(meta)
            self.assertFalse(any("bridge mod differs" in x for x in w))
            self.assertTrue(any("UPS" in x for x in w))

    def test_mod_hash_changes(self):
        with tempfile.TemporaryDirectory() as d:
            m = pathlib.Path(d) / "mod" / "factorio-3d-bridge"
            m.mkdir(parents=True)
            (m / "control.lua").write_bytes(b"a\r\nb\n")
            h1 = F.mod_hash(d)
            (m / "control.lua").write_bytes(b"a\nb\n")
            self.assertEqual(h1, F.mod_hash(d))  # (line endings don't count)
            (m / "control.lua").write_bytes(b"a\nc\n")
            self.assertNotEqual(h1, F.mod_hash(d))


class TestOptions(unittest.TestCase):
    def test_walk(self):
        self.assertEqual(F.parse_walk("x:-100,-40,8"), ("x", -100.0, -40.0, 8.0))
        self.assertEqual(F.parse_walk("y:1,2"), ("y", 1.0, 2.0, 8.0))
        with self.assertRaises(SystemExit):
            F.parse_walk("z:1,2")

    def test_walk_starts_at_the_character(self):
        c = T.walk_save_command("x", -100, -40, -26, 8.0, -62)
        self.assertIn("x = -62,", c)  # (the walk finds the character within 6 tiles of where it starts)
        self.assertIn("x = -40,", T.walk_save_command("x", -100, -40, -26, 8.0, 10))
        self.assertIn('ax = "x"', c)

    def test_view_rect(self):
        x0, y0, x1, y1 = T.view_rect((-62, -26), 16.0)
        self.assertAlmostEqual(x1 - x0, 2 * (16 * 16 / 9 / 2 + 3))
        self.assertAlmostEqual(y1 - y0, 20.0)
        w = T.view_rect((-62, -26), 16.0, ("x", -100, -40))
        self.assertLess(w[0], -100 - 14)
        self.assertGreater(w[2], -40 + 14)
        self.assertEqual((w[1], w[3]), (y0, y1))

    def test_standard_save(self):
        with tempfile.TemporaryDirectory() as a, tempfile.TemporaryDirectory() as b:
            for r in (a, b):
                (pathlib.Path(r) / "server" / "saves").mkdir(parents=True)
            (pathlib.Path(b) / "server" / "saves" / F.OLD_SAVE).write_bytes(b"old")
            got = F.standard_save(a, b, here=False)
            self.assertEqual(got.name, F.OLD_SAVE)  # (the old name when the new file is missing)
            (pathlib.Path(b) / "server" / "saves" / F.STANDARD_SAVE).write_bytes(b"new")
            self.assertEqual(F.standard_save(a, b, here=False).name, F.STANDARD_SAVE)

    def test_frame_rates(self):
        self.assertEqual(C.ALL_TIERS_FPS, 120)  # (turbo: 0.125 tile a tick needs 120 frames a game second)
        um = C.unmeasured([0.03125, 0.0625, 0.09375, 0.125], 60)
        self.assertEqual(um["motion"], ["blue", "turbo"])
        self.assertEqual(um["frozen"], [])
        self.assertFalse(um["all_motion"])
        um = C.unmeasured([0.125, 0.09375], 30)
        self.assertTrue(um["all_motion"])
        self.assertEqual(um["frozen"], ["turbo"])
        self.assertEqual(C.unmeasured([0.125], 120)["motion"], [])
        self.assertEqual(F.replay_cap(None, 9000), 30)
        self.assertEqual(F.replay_cap(None, 30000), 63)  # (raised to stay under 8 minutes)
        self.assertEqual(F.replay_cap(0, 30000), 0)
        import belt_truth_run as R
        # --replay-pace: fast only with the job lockstep, else recorded with a reason
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            ns = R.parse(["--fixture", "x"])
            self.assertEqual(ns.replay_pace, "fast")
            self.assertEqual(F.replay_pace(ns, d, [])[0], "recorded")  # (no stream.bin.jobs)
            pathlib.Path(d, "stream.bin.jobs").write_text("0 0 1")
            self.assertEqual(F.replay_pace(ns, d, []), ("fast", ""))
            self.assertEqual(F.replay_pace(ns, d, ["--belt-replay-lockstep=off"])[0], "recorded")
            self.assertEqual(F.replay_pace(R.parse(["--fixture", "x", "--replay-pace", "recorded"]), d, []), ("recorded", ""))
        # a replay's KB/s is per recorded game second, whatever its wall clock
        with tempfile.TemporaryDirectory() as d:
            u = pathlib.Path(d, "udp.jsonl")
            u.write_text(json.dumps({"us": 1500000, "b": 61440, "m": {"bs": 1}}))
            fr = [(0, 0, None, None, 1000), (1, 60, None, None, 2000), (2, 120, None, None, 3000)]
            self.assertEqual(R.bs_rates(u, fr, [["s0", -1]], 0, 120, per_tick=True), {"s0": 30.0})

    def test_presets(self):
        for name in ("bus-stand", "bus-walk", "bus-splitters", "track"):
            self.assertIn(name, F.PRESETS)
        self.assertEqual(F.PRESETS["bus-splitters"]["at"], "-90,-18")

    def test_lean_walk_helpers_and_flags(self):
        import belt_truth_run as R
        self.assertEqual(T.tight_follow_box(30.0, "1280x720", 2.0), T.TIGHT_WALK_RADIUS)
        self.assertEqual(T.tight_follow_box(10.0, "1280x720", 1.0), (9.9, 6.0))
        self.assertEqual(T.tight_walk_rect((-70.0, -26.0), ("x", -110.0, -30.0, 8.0), 12.0, 8.0),
                         (-122.0, -34.0, -18.0, -18.0))
        self.assertEqual(T.tight_walk_rect((-70.0, -26.0), ("y", -50.0, -10.0, 8.0), 12.0, 8.0),
                         (-82.0, -58.0, -58.0, -2.0))
        c_plain = T.walk_save_command("x", -100, -40, -26, 8.0, -62)
        self.assertNotIn("fx =", c_plain)
        c_tight = T.walk_save_command("x", -100, -40, -26, 8.0, -62, fx=12.0, fy=8.0)
        self.assertIn("fx = 12, fy = 8", c_tight)
        lua = T.RECORD_LUA % {"rects": "{0, 0, 1, 1}", "name": "x", "ticks": 10, "delta": 1, "flush": 60,
                              "follow": 12.0, "lead": 120, "every": 1}
        self.assertIn("follow_box_now", lua)
        self.assertIn("sp[4] < wy - fy or sp[2] > wy + fy", lua)
        self.assertIn("active_max", lua)
        # 2D view_cut vs 1D view_cut
        cut = [-120.0, -40.0, -20.0, -10.0]
        vr = [-96.0, -41.0, -44.0, -11.0]
        self.assertEqual(R.view_cut(vr, cut, [12.0, 8.0]), [-80.5, -32.5, -59.5, -19.5])
        self.assertEqual(R.view_cut(vr, cut, 20.0), [-88.5, -39.0, -51.5, -11.0])
        try:
            a_def = R.parse(["--save", "x.zip", "--at=-70,-26", "--size", "30", "--walk", "x:-110,-30,8.9"])
            r_def = R.Run(a_def, pathlib.Path(tempfile.gettempdir()), [], [])
            self.assertIsNone(r_def.follow_box("save"))
            self.assertEqual(r_def.follow("save"), 28.7)
            self.assertEqual(r_def.rects()["save"], (-85.0, -41.0, -55.0, -11.0))

            a_tight = R.parse(["--save", "x.zip", "--at=-70,-26", "--size", "30", "--walk", "x:-110,-30,8.9",
                               "--walk-tight", "--walk-max-lanes", "600"])
            r_tight = R.Run(a_tight, pathlib.Path(tempfile.gettempdir()), [], [])
            self.assertEqual(r_tight.follow_box("save"), (12.0, 8.0))
            self.assertEqual(r_tight.rects()["save"], (-122.0, -34.0, -18.0, -18.0))
            self.assertEqual(a_tight.walk_max_lanes, 600)

            a_rad = R.parse(["--save", "x.zip", "--at=-70,-26", "--size", "30", "--walk", "x:-110,-30,8.9",
                             "--walk-follow-radius", "10"])
            r_rad = R.Run(a_rad, pathlib.Path(tempfile.gettempdir()), [], [])
            self.assertEqual(r_rad.follow_box("save"), (10.0, 10.0))
            self.assertEqual(r_rad.follow("save"), 10.0)
            self.assertEqual(r_rad.rects()["save"], (-120.0, -36.0, -20.0, -16.0))
        finally:
            R.set_ports(36900)

    def test_with_spike_log_args_and_cli(self):
        import belt_truth_run as R
        with tempfile.TemporaryDirectory() as td:
            out = pathlib.Path(td)
            want_path = "--spike-log-path=%s" % (out.resolve() / "spikes.log").as_posix()
            self.assertEqual(R.with_spike_log_args([], out, "on"), ["--spike-log", want_path])
            self.assertEqual(R.with_spike_log_args([], out, "off"), [])
            self.assertEqual(R.with_spike_log_args([], out, "20"), ["--spike-log=20", want_path])
            # Caller threshold preserved even when spike_opt is off; path still added if omitted
            self.assertEqual(R.with_spike_log_args(["--spike-log=15"], out, "off"), ["--spike-log=15", want_path])
            # Caller explicit path preserved
            custom = ["--spike-log=15", "--spike-log-path=/custom/spikes.log"]
            self.assertEqual(R.with_spike_log_args(custom, out, "on"), custom)
        try:
            self.assertEqual(R.parse([]).spike_log, "on")
            self.assertEqual(R.parse(["--spike-log", "off"]).spike_log, "off")
            self.assertEqual(R.parse(["--spike-log", "25"]).spike_log, "25")
        finally:
            R.set_ports(36900)


if __name__ == "__main__":
    unittest.main()
