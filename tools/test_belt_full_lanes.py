"""belt_full_lanes.py, the belts' release judge: a made-up belt with faults put in on purpose, and the harmless cases it must not
call holes. No Factorio, no Godot."""

import hashlib
import json
import os
import pathlib
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
try:
    import numpy as np
except ImportError:
    print("SKIP: no numpy in this Python (the main checkout's venv has it)")
    sys.exit(0)
import belt_full_lanes as F  # noqa: E402
import belt_truth_release as REL  # noqa: E402

failed = 0


def check(ok, what):
    global failed
    if not ok:
        failed += 1
        print("FAIL: " + what)


# A blue belt of 24 tiles going west along y 0.5 (lane 1 at y 0.27), a splitter's line, and 8 tiles more behind it.
SPEED = 0.09375
TILES = [(x, "transport-belt") for x in range(24)] + [(24, "splitter")] + [(x, "transport-belt") for x in range(25, 33)]


def meta():
    lines = []
    for j, (x, typ) in enumerate(TILES, 1):
        # (Factorio's places run from a line's front, here its west end, back)
        lines.append([j, 1000 + j, 1, 1, 1.0, SPEED, typ, typ, [x * 256, 69, x * 256 + 256, 69]])
    return {"lines": lines}


def truth_line(t, places):
    """The recorder's full format: every line's items, by their place from the front in 1/256."""
    v, uid = [], 1
    for j, (x, _) in enumerate(TILES, 1):
        on = [p for p in places if x <= p < x + 1]
        v += [j, len(on)]
        for p in on:
            v += [uid, int(round((p - x) * 256))]
            uid += 1
    return json.dumps({"t": t, "l": v, "u": []})


def frame(t, xs, y=0.34, vr=(-1.0, -4.0, 34.0, 4.0)):
    pts = []
    for x in xs:
        pts += [int(round(x * 256)), int(round(y * 256))]
    return {"f": int(t), "t": t, "vr": list(vr), "k": [["steel-plate", 0, 1, pts]]}


FULL = [k * 0.25 + 0.05 for k in range(33 * 4)]


def judge(drawn, game=None, ticks=120, rect=(0.0, -3.0, 33.0, 3.0), every=1.0):
    """The game's items at each tick (default: a full, standing belt) against drawn(t)."""
    j = F.Judge(meta(), rect)
    for t in range(ticks):
        j.game.line(truth_line(t, FULL if game is None else game(t)))
    t = 0.0
    while t < ticks:
        j.frame(frame(t, drawn(t)))
        t += every
    j.step(finish=True)
    return j


r = judge(lambda t: FULL).result()
check(r["verdict"] == "PASS" and r["holes"] == 0 and r["full_tiles"] > 25, "a full belt drawn full: PASS (%s)" % r)

# One item missing in one frame of 120: a hole.
r = judge(lambda t: [x for x in FULL if not (t == 60.0 and abs(x - 10.05) < 0.01)]).result()
check(r["verdict"] == "FAIL" and r["holes"] == 1, "one item missing for one frame: FAIL, one hole (%s)" % r)
check(r["lanes"][0]["item"] == "steel-plate" or r["lanes"][0]["item"] == "?", "the lane named by what it carries")

# Four items missing, the hole running down the belt with it: one hole, not one for every tile.
r = judge(lambda t: [x for x in FULL if not 0 <= x - (20.0 - SPEED * t) < 1.0]).result()
check(r["verdict"] == "FAIL" and r["holes"] == 1 and abs(r["largest"] - 1.0) < 0.3, "a hole that runs with the belt is one hole (%s)" % r)
check(r["item_s_min"] > 200, "and its missing item-seconds are counted all the way: 4 items (%s)" % r["item_s_min"])

# A hole behind a splitter, at the start of a lane (nothing drawn between the splitter and the first item).
r = judge(lambda t: [x for x in FULL if not 22.6 <= x < 24.0]).result()
check(r["verdict"] == "FAIL" and r["lanes"][0]["largest"] > 1.0, "a hole right behind a splitter (%s)" % r)

# Harmless: the lane not full in the game at that place; the drawing a few ticks late on a belt that moves; a hole out of view.
gap = [x for x in FULL if not 10.0 <= x < 12.0]
r = judge(lambda t: gap, lambda t: gap).result()
check(r["verdict"] == "PASS", "a gap the game has too is none (%s)" % r)
r = judge(lambda t: [x for x in FULL if not 10.0 <= x < 11.0], lambda t: FULL if t > 60 else gap).result()
check(r["verdict"] == "FAIL", "the same gap once the game's has closed: a hole (%s)" % r)
moving = lambda t: [x - (SPEED * t) % 0.25 for x in FULL + [33.05] if x - (SPEED * t) % 0.25 >= 0]  # noqa: E731
r = judge(lambda t: moving(max(0.0, t - 4.0)), moving).result()
check(r["verdict"] == "PASS", "a full belt that moves, drawn 4 ticks late: none (%s)" % r)
check(r["back_min"] == 0, "and nothing in it goes against the belt (%s)" % r["back_min"])
back = judge(lambda t: moving(t) if t < 60 else moving(59.0 - (t - 60.0)) if t < 62 else moving(t), moving)
check(120 <= back.back <= 140 and back.result()["verdict"] == "PASS", "a frame in which all 132 items step back: counted, not judged (%d)" % back.back)
r = judge(lambda t: [x for x in FULL if not 10.0 <= x < 11.0], rect=(12.0, -3.0, 33.0, 3.0)).result()
check(r["holes"] == 0, "a hole outside the recorded rectangle isn't judged (%s)" % r)

r = judge(lambda t: [x for x in FULL if not 28.0 <= x < 33.0], rect=(0.0, -3.0, 30.0, 3.0)).result()
check(r["verdict"] == "FAIL" and 1.0 < r["largest"] < 2.0, "a hole that goes on past the rectangle's edge is judged up to it (%s)" % r)

# A walk: the game is recorded only near the character; past that its record stands still and nothing is judged.
j = F.Judge(meta(), (0.0, -3.0, 33.0, 3.0), follow=8.0)
for t in range(120):
    j.game.line(truth_line(t, FULL))
for t in range(120):
    d = frame(float(t), [x for x in FULL if not (4.0 <= x < 6.0 or 20.0 <= x < 21.0)])
    d["coverage"] = {"requested": [22.0 - t * 0.02, 0.0, 32]}
    j.frame(d)
j.step(finish=True)
r = j.result()
check(r["verdict"] == "FAIL" and r["holes"] == 1 and r["lanes"][0]["largest_at"][0] > 15, "a walk is judged only where the game is recorded (%s)" % r)
check(2.0 < r["went"] < 3.0, "how far the character went (%s)" % r["went"])

# A reviewed error of the measurement comes out of the count, and says so; nothing else does.
F.MEASUREMENT_ERRORS.append((9.0, 0.0, 12.0, 1.0, "a made-up error", "nobody"))
r = judge(lambda t: [x for x in FULL if not 10.0 <= x < 11.0]).result()
check(r["verdict"] == "PASS" and r["taken_out"] and "TAKEN OUT" in "\n".join(F.text(dict(r, verdict="FAIL"))), "a reviewed error is taken out and listed (%s)" % r)
r = judge(lambda t: [x for x in FULL if not (10.0 <= x < 11.0 or 15.0 <= x < 16.0)]).result()
check(r["verdict"] == "FAIL" and r["holes"] == 1, "a hole elsewhere still counts (%s)" % r)
F.MEASUREMENT_ERRORS.clear()

# What was not compared is never green.
r = judge(lambda t: FULL, rect=(0.0, -3.0, 6.0, 3.0)).result()
check(r["verdict"] == "NOT RUN", "too little full lane in view: NOT RUN (%s)" % r)
r = judge(lambda t: FULL, lambda t: [x for x in FULL if int(x * 4) % 2]).result()
check(r["verdict"] == "NOT RUN", "no lane full in the game: NOT RUN (%s)" % r)
r = judge(lambda t: []).result()
check(r["verdict"] == "FAIL", "nothing drawn at all on a full belt: FAIL (%s)" % r)

# The recorder's delta format: a chain moved on as a whole, items handed over between belts.
j = F.Judge(meta(), (0.0, -3.0, 33.0, 3.0))
j.game.line(json.dumps({"chains": [list(range(1, 25))]}))
j.game.line(truth_line(0, FULL))
n0 = len(j.game.ticks[0])
j.game.line(json.dumps({"t": 1, "d": 1, "l": [1, -3, 1, 23, -16]}))
g = j.game.ticks[1]
check(abs(len(g) - n0) <= 1 and np.diff(g[(g > 1) & (g < 20)]).max() < 0.26, "a chain moved on by the delta format stays full (%d, %d items)" % (n0, len(g)))

# Live: the files grow, the judge stops at the first hole that is certain and not before.
with tempfile.TemporaryDirectory() as d:
    d = pathlib.Path(d)
    (d / "lanes.json").write_text(json.dumps(meta()))
    (d / "draw.jsonl").write_text("")
    w = F.Watch(d / "lanes.json", d / "truth.jsonl", d / "draw.jsonl", (0.0, -3.0, 33.0, 3.0), nth=1)
    w.start()
    for t in range(0, 90, 10):
        with open(d / "truth.jsonl", "a") as f:
            f.write("".join(truth_line(k, FULL) + "\n" for k in range(t, t + 10)))
        with open(d / "draw.jsonl", "a") as f:
            f.write("".join(json.dumps(frame(float(k), FULL if k < 60 else [x for x in FULL if not 5 <= x < 6])) + "\n" for k in range(t, t + 10)))
        time.sleep(0.05)
        if t == 40:
            time.sleep(0.5)
            check(w.hit is None and w.error is None, "live: no hole yet, not stopped (%s, %s)" % (w.hit, w.error))
    w.join(5.0)
    check(w.hit is not None and w.hit["frames"] >= F.SURE_FRAMES and 59 <= w.hit["t0"] <= 61, "live: stopped at the hole (%s, %s)" % (w.hit, w.error))
    w.stop = True

j = judge(lambda t: [x for x in FULL if not 10.0 <= x < 11.0])
p = F.picture(j, j.result()["lanes"][0]["lane"], pathlib.Path(tempfile.gettempdir()) / "belt_full_lanes_test.png")
check(p is not None and p.stat().st_size > 500, "the worst lane's picture is made")

# The whole test's word: one red state is red; green only when every state asked for was green.
v = lambda *w: REL.verdict([{"verdict": x} for x in w], ["a", "b"])  # noqa: E731
check([v("PASS", "PASS"), v("PASS"), v("PASS", "FAIL"), v("FAIL"), v("PASS", "INVALID"), v("PASS", "NOT RUN")]
      == ["PASS", "INVALID", "FAIL", "FAIL", "INVALID", "INVALID"], "the verdict over the states")

# A recording at another rate level than its state asks for is INVALID, whether its belts were good or bad; a right one keeps its word.
UPS60 = {"avg": 60.0, "min": 59.0}


def state_word(state, keep, during, before=None, after=None, live=False):
    want = REL.asked_level(state) or 0
    res = judge(keep).result()
    station = {"rate_levels": [[100 + 60 * i, v] for i, v in enumerate(during)]}
    return REL.settle(res, state, station, want if before is None else before, want if after is None else after, UPS60, live=live)


GOOD, HOLED = (lambda t: FULL), (lambda t: [x for x in FULL if not 10.0 <= x < 11.0])
check([state_word("level3", g, [3] * 5)["verdict"] for g in (GOOD, HOLED)] == ["PASS", "FAIL"], "level 3 all along: the belts decide")
for name, g in (("full", GOOD), ("with a hole", HOLED)):
    r = state_word("level3", g, [0] * 5, before=0, after=0)
    check(r["verdict"] == "INVALID" and "level 0" in r["why"] and "not at 3" in r["why"], "level 3 asked, level 0 recorded, belts %s: %s" % (name, r))
    check(state_word("level3", g, [3, 3, 2, 3, 3])["verdict"] == "INVALID", "one reading at level 2, belts %s" % name)
    check(state_word("level2", g, [2, 2, 2], after=0)["verdict"] == "INVALID", "level 2 lost at the end, belts %s" % name)
    check(state_word("level1", g, [1, None, 1])["verdict"] == "INVALID" and state_word("level1", g, [])["verdict"] == "INVALID", "a level not read, belts %s" % name)
check(state_word("level3", GOOD, [0] * 5, before=0, after=0, live=True)["verdict"] == "INVALID", "a hole seen live at the wrong level")
check(state_word("after_slow", HOLED, [0, 1, 1])["verdict"] == "FAIL" and state_word("after_slow", GOOD, [0, 1, 1])["levels"] == [0, 1],
      "after_slow asks for no level and says which there were")
check("after_slow" not in REL.STATES and "level3" in REL.STATES and v("PASS", "INVALID") == "INVALID", "after_slow is no part of the test")

# A state in which the game or the client was too slow is no pass; a hole in it stays red, and says that its figures don't count.
def slow_word(keep, fps, worst, ups=60.0):
    res = judge(keep).result()
    return REL.settle(res, "fresh", {"rate_levels": []}, 0, 0, {"avg": ups, "min": 40.0}, fps={"avg": fps, "worst_s": worst, "worst_at": 3, "target_ms": 1000.0 / 60})


r = slow_word(GOOD, 60.0, 59)
check(r["verdict"] == "PASS" and not r["invalid"] and r["fps"] == [60.0, 59], "60 fps: a pass (%s)" % r)
for name, how in (("45 fps, as with --belt-draw-events", (45.0, 38)), ("one slow second", (59.8, 49)), ("59.4 UPS", (60.0, 59, 59.4))):
    r, h = slow_word(GOOD, *how), slow_word(HOLED, *how)
    check(r["verdict"] == "INVALID" and r["why"], "%s: no pass (%s)" % (name, r))
    check(h["verdict"] == "FAIL" and h["invalid"] and any("INVALID: " in x for x in F.text(h)), "%s: a hole stays red, its figures don't count (%s)" % (name, h))
check(judge(GOOD).result()["step"]["mean"] == 1.0 and any("frame step: 1.00 ticks" in x for x in F.text(judge(GOOD).result())), "the frame step is named")

# A library older than its C++ sources is refused (a merge brought the sources alone: the run showed the old client).
import subprocess  # noqa: E402
with tempfile.TemporaryDirectory() as td:
    tree = pathlib.Path(td)
    lib, src = tree / "client/native/bin/belt_sim.windows.template_release.x86_64.dll", tree / "client/native/belt_sim/src/a.cpp"

    def put(f, text, *also):
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(text)
        for args in also:
            subprocess.run(["git", "-C", td, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "core.autocrlf=false", *args], check=True, capture_output=True)
    new = (["add", "-A"], ["commit", "-qm", "x"])
    put(src, "1", ["init", "-q"])
    put(lib, "1", *new)
    check(REL.stale_library(td) == "", "library and sources of one commit: fine")
    put(src, "2", *new)
    check("older than its sources" in REL.stale_library(td), "sources committed after the library: refused")
    put(lib, "2", *new)
    check(REL.stale_library(td) == "", "the library committed again: fine")
    put(src, "3")
    os.utime(lib, (1, 1))
    check("unsaved edits" in REL.stale_library(td), "an unsaved edit newer than the library: refused")
    # (which one it was: a made-up file with a PE header linked at 1000000000)
    dll = b"MZ" + bytes(58) + (64).to_bytes(4, "little") + b"PE\0\0" + bytes(4) + (1000000000).to_bytes(4, "little") + bytes(40)
    lib.write_bytes(dll)
    facts = REL.library_facts(td)
    check(facts["linked"] == "2001-09-09 01:46:40" and facts["sha256"] == hashlib.sha256(dll).hexdigest() and not facts["committed"],
          "the library's checksum and link time, built here: %s" % facts)
    check("built here" in REL.library_text(facts, facts) and "ANOTHER" not in REL.library_text(facts, facts), "said in the report")
    lib.write_bytes(dll + b"x")
    check("ANOTHER ONE" in REL.library_text(facts, REL.library_facts(td)), "a library exchanged while the test ran is said")
    lib.unlink()
    check(REL.library_facts(td) is None and REL.library_text(None, None) == "belt library: none", "no library: said")

import belt_truth_fixture as FX  # noqa: E402
import belt_truth_run as R  # noqa: E402
check(FX.parse_walk("x:-100,-40,8") == ("x", -100.0, -40.0, 8.0), "a rising walk range")
try:
    FX.parse_walk("x:-88,-355")
    check(False, "a falling walk range is refused: nobody walks in it")
except SystemExit as e:
    check("-355,-88" in str(e), "the refusal says the right range (%s)" % e)
w = R.word({"valid": False, "pass": None, "rows": [{"verdict": "INVALID: slow", "verdict_gates": "FAIL: 38 holes"}, {"verdict": "INVALID: slow", "verdict_gates": "PASS"}]})
check(w.startswith("INVALID") and "FAIL by its gates: 1 of 2" in w, "a lagging run keeps its red (%s)" % w)
check(R.word({"valid": False, "pass": None, "rows": []}) == "INVALID", "INVALID alone where nothing was red")

print("test_belt_full_lanes: %s" % ("%d failed" % failed if failed else "all passed"))
sys.exit(1 if failed else 0)
