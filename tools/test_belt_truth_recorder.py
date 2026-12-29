#!/usr/bin/env python3
"""Unit tests for the belt truth test's game-side recorder (belt_truth_track.RECORD_LUA): the Lua itself run in
Lua 5.2 (lupa) against a small fake of Factorio's transport lines, no game, no window.

The fake: lanes of straight belts, each lane one internal line of 1-tile entity lines (place 0 at a line's front end,
item 1 the front, as the game's), items 0.25 tile apart at least, moved front first each tick at the belt's speed
(an item never past the one ahead of it), fed at the back, emptied at the front, with a sink that stops and starts,
an item taken from the middle and one put into the middle. The lean recorder (--recorder-mode lean) and the full one
read the same ticks side by side; the truth read back (belt_truth_compare.read_truth) must be equal item for item,
every tick, with the lean one reading far fewer lines.
"""
import json
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import belt_truth_compare as C  # noqa: E402
import belt_truth_track as T  # noqa: E402

try:
    from lupa import lua52
except ImportError:  # pragma: no cover
    lua52 = None

FAKE = r"""
game = {tick = 1000}
helpers = {}
rcon = {print = function(s) py_print(tostring(s)) end}
helpers.write_file = function(name, data, append) py_write(name, data, append) end
helpers.table_to_json = function(t) return py_json(t) end

-- W.lanes[k] = {speed = <1/256 a tick>, belts = n, items = {{uid, x}, ...} front first (x in 1/256 from the lane's
-- front end), stop = function(tick) -> true while the front is held, feed = true}
W = {lanes = {}, uid = 5000, ents = {}}

local function line_obj(lane, m)
  local L = {}
  local len256 = math.floor((lane.line_len or 1) * 256 + 0.5)
  local function mine()
    local out = {}
    for _, it in ipairs(lane.items) do
      local loc = it[2] - m * len256
      if loc >= 0 and loc < len256 then out[#out + 1] = {it[1], loc} end
    end
    return out
  end
  L.valid = true
  L.line_length = lane.line_len or 1
  L.output_lines = {}
  L.lane = lane
  L.get_line_item_position = function(p) return {x = lane.x0 + m * (lane.line_len or 1) + p, y = lane.y} end
  L.get_detailed_contents = function()
    W.reads = W.reads + 1
    local r = {}
    for _, it in ipairs(mine()) do r[#r + 1] = {unique_id = it[1], position = it[2] / 256, stack = {name = lane.item, count = 1}} end
    return r
  end
  L.get_item_position = function(i)
    W.gips = W.gips + 1
    local it = mine()[i]
    return it[2] / 256, {x = 0, y = 0}
  end
  L.line_equals = function(o) return o.lane == lane end
  setmetatable(L, {__len = function() return #mine() end})
  return L
end

function W.add_lane(speed, belts, x0, y, item, stop, feed, fill, line_len)
  local llen = line_len or 1
  local len256 = math.floor(llen * 256 + 0.5)
  local lane = {speed = speed, belts = belts, items = {}, x0 = x0, y = y, item = item, stop = stop, feed = feed, line_len = llen, len256 = len256}
  for k = 0, fill - 1 do
    W.uid = W.uid + 1
    lane.items[#lane.items + 1] = {W.uid, 10 + 64 * k}
  end
  W.lanes[#W.lanes + 1] = lane
  for m = 0, belts - 1 do
    local l = line_obj(lane, m)
    local e = {unit_number = 100 * #W.lanes + m, type = "transport-belt", name = "fake-belt",
      prototype = {belt_speed = speed / 256}, valid = true}
    e.get_max_transport_line_index = function() return 1 end
    e.get_transport_line = function(i) return l end
    l.owner = e
    W.ents[#W.ents + 1] = e
  end
end

-- one game tick: every lane moves front first, the front item held while the sink stops, then the back fed
function W.step(t)
  for _, lane in ipairs(W.lanes) do
    local held = lane.stop and lane.stop(t)
    local keep, ahead = {}, nil
    for i, it in ipairs(lane.items) do
      local x = it[2] - lane.speed
      if ahead == nil then
        if held and x < 2 then x = math.max(math.min(it[2], 2), x) end
      elseif x < ahead + 64 then x = math.max(ahead + 64, math.min(it[2], ahead + 64)) end
      if x < 0 then
        ahead = nil
      else
        it[2] = x
        keep[#keep + 1] = it
        ahead = x
      end
    end
    lane.items = keep
    local back = lane.items[#lane.items]
    local room = lane.belts * lane.len256 - 1
    if lane.feed and (back == nil or back[2] + 64 <= room) then
      W.uid = W.uid + 1
      lane.items[#lane.items + 1] = {W.uid, back and math.max(back[2] + 64, room - lane.speed) or room}
    end
  end
end

-- an item taken from the middle of lane k / one put into its first gap of 0.5 tile or more / mid-belt uid change
function W.take(k, i) table.remove(W.lanes[k].items, i) end
function W.relabel_mid(k, m)
  local lane = W.lanes[k]
  local in_m = {}
  for idx, it in ipairs(lane.items) do
    local loc = it[2] - m * lane.len256
    if loc >= 0 and loc < lane.len256 then in_m[#in_m + 1] = idx end
  end
  if #in_m >= 3 then
    W.uid = W.uid + 1
    lane.items[in_m[2]][1] = W.uid
    return true
  end
  return false
end
function W.put(k)
  local items = W.lanes[k].items
  for i = 1, #items - 1 do
    if items[i + 1][2] - items[i][2] >= 128 then
      W.uid = W.uid + 1
      table.insert(items, i + 1, {W.uid, items[i][2] + 64})
      return
    end
  end
end

BT = {s = {find_entities_filtered = function(f) return W.ents end}}
W.reads, W.gips = 0, 0
"""


class Fake:
    def __init__(self):
        self.lua = lua52.LuaRuntime(unpack_returned_tuples=True)
        self.files = {}
        self.writes = []
        self.printed = []
        g = self.lua.globals()
        g.py_print = self.printed.append
        g.py_write = self._write
        g.py_json = lambda t: json.dumps(self._py(t))
        self.lua.execute(FAKE)

    def _write(self, name, data, append):
        if append:
            self.writes.append((name, len(data)))
        self.files[name] = (self.files.get(name, "") if append else "") + data

    def _py(self, t):
        if lua52.lua_type(t) != "table":
            return t
        keys = list(t.keys())
        if keys and all(isinstance(k, int) for k in keys) and sorted(keys) == list(range(1, len(keys) + 1)):
            return [self._py(t[k]) for k in range(1, len(keys) + 1)]
        return {str(k): self._py(t[k]) for k in keys} if keys else []

    def run(self, lua):
        self.lua.execute(lua)

    def recorder(self, name, lean, ticks, verify=30, follow=0.0, flush=60, flush_bytes=65536):
        lua = T.RECORD_LUA % {"rects": "{-100, -100, 100, 100}", "name": name, "ticks": ticks, "delta": 1, "flush": flush,
                              "lead": 1, "every": 1, "follow": follow, "lean": lean, "verify": verify,
                              "flush_bytes": flush_bytes}
        return lua


def world(fake):
    # (speeds 8, 16, 24, 32: yellow to turbo; a lane full and standing, one flowing, one stopping and starting, one
    # sparse, one held from the start)
    fake.run("""
    W.add_lane(8, 6, 0, 0.25, "iron-plate", nil, true, 20)
    W.add_lane(24, 8, 0, 1.25, "copper-plate", function(t) return t % 200 < 90 end, true, 30)
    W.add_lane(16, 5, 0, 2.25, "iron-gear-wheel", function(t) return true end, true, 20)
    W.add_lane(32, 7, 0, 3.25, "electronic-circuit", nil, false, 12)
    W.add_lane(24, 4, 0, 4.25, "steel-plate", function(t) return t % 50 < 25 end, false, 9)
    """)


@unittest.skipIf(lua52 is None, "needs lupa (Lua 5.2)")
class TestLeanRecorder(unittest.TestCase):
    def _side_by_side(self, ticks=700, verify=30, events=True):
        fake = Fake()
        world(fake)
        # both recorders installed on the same tick, read on the same ticks: the full one first, then the lean one
        fake.run("do " + fake.recorder("full", 0, ticks, verify) + " end F1 = BT.rec W.full_reads = 0")
        fake.run("do " + fake.recorder("lean", 1, ticks, verify) + " end F2 = BT.rec")
        g = fake.lua.globals()
        reads = {"full": 0, "lean": 0}
        for t in range(1001, 1001 + ticks + 3):
            g.game.tick = t
            fake.lua.execute("W.step(%d)" % t)
            if events and t == 1200:
                fake.lua.execute("W.take(3, 7)")  # (an item taken from the middle of the standing lane)
            if events and t == 1350:
                fake.lua.execute("W.put(4)")  # (and one put into a gap of the sparse one)
            r0 = g.W.reads
            fake.lua.execute("if F1 then F1(%d) end" % t)
            r1 = g.W.reads
            fake.lua.execute("if F2 then F2(%d) end" % t)
            reads["full"] += r1 - r0
            reads["lean"] += g.W.reads - r1
        return fake, reads

    def _truths(self, fake):
        d = pathlib.Path(tempfile.mkdtemp())
        out = {}
        for n in ("full", "lean"):
            p = d / (n + ".jsonl")
            p.write_text(fake.files[n + "_truth.jsonl"])
            out[n] = C.read_truth(p)
            out[n + "_done"] = json.loads(fake.files[n + "_truth.jsonl"].strip().splitlines()[-1])
        return out

    def test_same_truth_fewer_reads(self):
        fake, reads = self._side_by_side()
        tr = self._truths(fake)
        full, _, _ = tr["full"]
        lean, _, _ = tr["lean"]
        self.assertEqual(sorted(full), sorted(lean))
        self.assertGreater(len(full), 600)
        moved = 0
        for t in full:
            self.assertEqual(sorted(full[t]), sorted(lean[t]), "tick %d" % t)
            moved += len(full[t])
        self.assertGreater(moved, 10000)
        done = tr["lean_done"]
        self.assertEqual(done.get("lean"), 1)
        self.assertEqual(done.get("miss"), 0)
        self.assertGreater(done.get("chain", 0), 0, "standing chains taken on one look")
        self.assertGreater(done.get("chains", 0), 0)
        # (the full recorder reads every line every tick; the lean one a fraction)
        self.assertEqual(tr["full_done"].get("lean"), 0)
        self.assertLess(reads["lean"], reads["full"] * 0.4, reads)
        self.assertGreater(reads["full"], 0)

    def test_verify_every_tick_reads_everything(self):
        fake, reads = self._side_by_side(ticks=120, verify=1, events=False)
        tr = self._truths(fake)
        for t in tr["full"][0]:
            self.assertEqual(sorted(tr["full"][0][t]), sorted(tr["lean"][0][t]))
        self.assertGreaterEqual(reads["lean"], reads["full"])

    def test_template_defaults_full(self):
        # (callers that leave the keys out get the recorder as before; the run passes them)
        lua = T.RECORD_LUA % {"rects": "{0, 0, 1, 1}", "name": "x", "ticks": 10, "delta": 1, "flush": 60, "follow": 0,
                              "lead": 120, "every": 1}
        self.assertIn("local LEAN = 0", lua)
        self.assertIn("local VERIFY = %d" % T.LEAN_VERIFY, lua)
        c = T.record_command("A", 60, "x", None, 1, 60, 0.0, 1, 1, 45)
        self.assertIn("local LEAN = 1", c)
        self.assertIn("local VERIFY = 45", c)
        self.assertIn("local LEAN = 0", T.record_command("A", 60, "x", None, 0, 60, 0.0, 1, 1, 45))  # (full format: never lean)

    def test_run_switch(self):
        import belt_truth_run as R
        a = R.parse(["--out", tempfile.mkdtemp()])
        r = R.Run(a, pathlib.Path(a.out), [], [])
        self.assertEqual((a.recorder_mode, r.lean(), r.verify()), ("lean", 1, T.LEAN_VERIFY))
        a = R.parse(["--out", tempfile.mkdtemp(), "--recorder-mode", "full"])
        self.assertEqual(R.Run(a, pathlib.Path(a.out), [], []).lean(), 0)
        a = R.parse(["--out", tempfile.mkdtemp(), "--truth-format", "full"])
        self.assertEqual(R.Run(a, pathlib.Path(a.out), [], []).lean(), 0)

    def test_moving_chain_packed_and_walk_bit_exact(self):
        fake = Fake()
        fake.run("""
        W.add_lane(8, 10, 0, 0.25, "iron-plate", nil, true, 38)
        W.add_lane(16, 10, 0, 1.25, "copper-plate", nil, true, 38)
        W.add_lane(24, 10, 0, 2.25, "iron-gear-wheel", nil, true, 38)
        W.add_lane(32, 10, 0, 3.25, "electronic-circuit", nil, true, 38)
        BT.walk = {x = 2.0, y = 1.5, fx = 3.5, fy = 2.0}
        """)
        ticks, verify = 300, 30
        fake.run("do " + fake.recorder("full", 0, ticks, verify, follow=3.5) + " end F1 = BT.rec")
        fake.run("do " + fake.recorder("lean", 1, ticks, verify, follow=3.5) + " end F2 = BT.rec")
        g = fake.lua.globals()
        reads = {"full": 0, "lean": 0}
        for t in range(1001, 1001 + ticks + 3):
            g.game.tick = t
            walk_x = 5.0 + 3.5 * ((t % 80) / 40.0 if (t % 80) < 40 else (80 - (t % 80)) / 40.0)
            fake.lua.execute("BT.walk.x = %f; W.step(%d)" % (walk_x, t))
            if t == 1120:
                fake.lua.execute("W.take(2, 5)")
            if t == 1180:
                fake.lua.execute("W.put(3)")
            r0 = g.W.reads
            fake.lua.execute("if F1 then F1(%d) end" % t)
            r1 = g.W.reads
            fake.lua.execute("if F2 then F2(%d) end" % t)
            reads["full"] += r1 - r0
            reads["lean"] += g.W.reads - r1
        tr = self._truths(fake)
        full, _, _ = tr["full"]
        lean, _, _ = tr["lean"]
        self.assertEqual(sorted(full), sorted(lean))
        for t in full:
            self.assertEqual(sorted(full[t]), sorted(lean[t]), "tick %d" % t)
        done = tr["lean_done"]
        self.assertEqual(done.get("miss"), 0, done)
        self.assertGreater(done.get("chain", 0), 0, done)
        self.assertLess(reads["lean"], reads["full"] * 0.20, reads)
        self.assertIn('"chains":', fake.files["lean_truth.jsonl"])
        self.assertIn(",-3,", fake.files["lean_truth.jsonl"])
        if C.USE_NP:
            d_cmp = pathlib.Path(tempfile.mkdtemp())
            (d_cmp / "lean.jsonl").write_text(fake.files["lean_truth.jsonl"])
            c_ticks, _, _ = C.read_truth(d_cmp / "lean.jsonl", compact=True)
            for t in full:
                self.assertEqual(sorted(full[t]), sorted(c_ticks.get(t)), "compact tick %d" % t)

    def test_chunked_flush_caps_write_size(self):
        fake = Fake()
        fake.run("""
        W.add_lane(24, 10, 0, 0.25, "iron-plate", nil, true, 38)
        W.add_lane(32, 10, 0, 1.25, "copper-plate", nil, true, 38)
        """)
        ticks = 120
        fake.run("do " + fake.recorder("full", 0, ticks, verify=30, flush=60, flush_bytes=4096) + " end F1 = BT.rec")
        fake.run("do " + fake.recorder("lean", 1, ticks, verify=30, flush=60, flush_bytes=2048) + " end F2 = BT.rec")
        g = fake.lua.globals()
        for t in range(1001, 1001 + ticks + 3):
            g.game.tick = t
            fake.lua.execute("W.step(%d); if F1 then F1(%d) end; if F2 then F2(%d) end" % (t, t, t))
        lean_lines = fake.files["lean_truth.jsonl"].splitlines()
        max_line_len = max(len(x) + 1 for x in lean_lines) if lean_lines else 0
        lean_appends = [sz for nm, sz in fake.writes if nm == "lean_truth.jsonl" and sz > 0]
        # Multiple smaller appends occurred before done line, none ballooning to 60 ticks (~10x threshold).
        self.assertGreater(len(lean_appends), 3)
        non_final = [sz for sz in lean_appends[:-1]]
        self.assertTrue(all(sz <= 2048 + max_line_len for sz in non_final), (non_final, max_line_len))
        tr = self._truths(fake)
        self.assertEqual(sorted(tr["full"][0]), sorted(tr["lean"][0]))
        for t in tr["full"][0]:
            self.assertEqual(sorted(tr["full"][0][t]), sorted(tr["lean"][0][t]), "tick %d" % t)

    def test_moving_chain_verify_mismatch_recovers(self):
        fake = Fake()
        fake.run("""
        W.add_lane(16, 8, 0, 0.25, "iron-plate", nil, true, 30)
        """)
        ticks, verify = 120, 12
        fake.run("do " + fake.recorder("full", 0, ticks, verify) + " end F1 = BT.rec")
        fake.run("do " + fake.recorder("lean", 1, ticks, verify) + " end F2 = BT.rec")
        g = fake.lua.globals()
        relabeled_at = None
        for t in range(1001, 1001 + ticks + 3):
            g.game.tick = t
            fake.lua.execute("W.step(%d)" % t)
            # Inject an invisible-to-endpoints mid-belt UID swap after pre_pred is established.
            if t == 1040:
                ok = fake.lua.eval("W.relabel_mid(1, 2)")
                if ok:
                    relabeled_at = t
            fake.lua.execute("if F1 then F1(%d) end; if F2 then F2(%d) end" % (t, t))
        self.assertIsNotNone(relabeled_at)
        tr = self._truths(fake)
        done = tr["lean_done"]
        self.assertGreater(done.get("miss", 0), 0, done)
        full, lean = tr["full"][0], tr["lean"][0]
        # Staggered verify on line j catches the miss within `verify` ticks and resets prev[j] to real Factorio truth.
        recovered_from = relabeled_at + verify
        for t in sorted(full):
            if t >= recovered_from:
                self.assertEqual(sorted(full[t]), sorted(lean[t]), "tick %d not recovered after verify" % t)

    def test_moving_chain_non_exact_length_fallback(self):
        fake = Fake()
        fake.run("""
        W.add_lane(24, 6, 0, 0.25, "iron-plate", nil, true, 30, 1.45)
        W.add_lane(16, 6, 0, 1.25, "copper-plate", nil, true, 24)
        """)
        ticks = 120
        fake.run("do " + fake.recorder("full", 0, ticks, verify=30) + " end F1 = BT.rec")
        fake.run("do " + fake.recorder("lean", 1, ticks, verify=30) + " end F2 = BT.rec")
        g = fake.lua.globals()
        for t in range(1001, 1001 + ticks + 3):
            g.game.tick = t
            fake.lua.execute("W.step(%d); if F1 then F1(%d) end; if F2 then F2(%d) end" % (t, t, t))
        tr = self._truths(fake)
        self.assertEqual(tr["lean_done"].get("miss"), 0, tr["lean_done"])
        self.assertEqual(sorted(tr["full"][0]), sorted(tr["lean"][0]))
        for t in tr["full"][0]:
            self.assertEqual(sorted(tr["full"][0][t]), sorted(tr["lean"][0][t]), "tick %d" % t)


@unittest.skipIf(lua52 is None, "needs lupa (Lua 5.2)")
class TestWalker(unittest.TestCase):
    """--walk: TICK_LUA finds the character where it stands and moves it along the axis, there and back."""

    def _walk(self, axis, a0, a1, other, start, stands):
        fake = Fake()
        fake.run("""
        CHAR = {valid = true, teleport = function(p) CHAR.x, CHAR.y = p[1], p[2] end}
        BT = {feeds = {}, stop_go = {}, s = {find_entities_filtered = function(f)
          local dx, dy = f.position[1] - CHAR.x, f.position[2] - CHAR.y
          return f.type == "character" and dx * dx + dy * dy <= f.radius * f.radius and {CHAR} or {}
        end}}
        script = {on_nth_tick = function(n, f) TICK = f end}
        """)
        fake.lua.execute("CHAR.x, CHAR.y = %g, %g" % stands)
        for c in (T.sc(T.TICK_LUA), T.walk_save_command(axis, a0, a1, other, 60.0, start)):
            fake.run(c[len("/sc "):])
        char, seen = fake.lua.globals().CHAR, []
        for t in range(1, 41):
            fake.lua.execute("TICK({tick = %d})" % t)
            seen.append((char.x, char.y))
        return seen

    def test_along_x(self):
        seen = self._walk("x", 100, 110, -26, 103, (103.4, -25.5))
        self.assertEqual(seen[:8], [(103 + i, -26) for i in range(1, 8)] + [(109, -26)])
        self.assertEqual({p[0] for p in seen}, set(range(100, 111)))

    def test_along_y(self):
        # (It looked at (y, x), so a walk along y found no character unless the two were nearly the same.)
        seen = self._walk("y", 100, 110, -26, 103, (-25.5, 103.4))
        self.assertEqual(seen[:8], [(-26, 103 + i) for i in range(1, 8)] + [(-26, 109)])
        self.assertEqual({p[1] for p in seen}, set(range(100, 111)))


if __name__ == "__main__":
    unittest.main()
