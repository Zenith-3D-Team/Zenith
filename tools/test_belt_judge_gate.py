"""The belt judges give no verdict on a run that did not show the belts: made-up recordings of a full standing belt, drawn
soundly, stopped after 0.2 s, in a single frame, in jumps and frozen, judged by belt_full_lanes.py (the release test) and by
belt_truth_run.py's analyze; an area the game had nothing for (NO DATA); belt_view_check.py's INVALID. No Factorio, no Godot."""

import json
import pathlib
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
try:
    import numpy  # noqa: F401
except ImportError:
    print("SKIP: no numpy in this Python (the main checkout's venv has it)")
    sys.exit(0)
import belt_full_lanes as F  # noqa: E402
import belt_truth_run as R  # noqa: E402
import belt_view_check as V  # noqa: E402
import frame_cap  # noqa: E402

failed = 0
SECS = 10
TICKS = SECS * 60
RECT = [0.0, -3.0, 33.0, 3.0]
TILES = list(range(33))  # a yellow belt going west along y 0.5, full and standing
PLACES = [k * 0.25 + 0.05 for k in range(33 * 4)]


def check(ok, what):
    global failed
    if not ok:
        failed += 1
        print("FAIL: " + what)


def recording(folder, shown, vr=(-1.0, -4.0, 34.0, 4.0), holed=False):
    """A kept run folder. shown: [(frame number at 60 a second, the tick that frame draws)]."""
    folder = pathlib.Path(folder)
    lines = [[j, 1000 + j, 1, 1, 1.0, 0.03125, "transport-belt", "transport-belt", [x * 256, 69, x * 256 + 256, 69]]
             for j, x in enumerate(TILES, 1)]
    (folder / "bt_save_lanes.json").write_text(json.dumps({"lines": lines}))
    v, uid = [], 1
    for j, x in enumerate(TILES, 1):
        on = [p for p in PLACES if x <= p < x + 1]
        v += [j, len(on)]
        for p in on:
            v += [uid, int(round((p - x) * 256))]
            uid += 1
    with open(folder / "bt_save_truth.jsonl", "w") as f:
        for t in range(TICKS + 1):
            f.write(json.dumps({"t": t, "l": v, "u": [c for u in range(1, uid) for c in (u, 1, 1)] if t == 0 else []}) + "\n")
        f.write(json.dumps({"done": True, "names": ["iron-plate"]}) + "\n")
    pts = [c for x in PLACES if not (holed and 10.0 < x < 13.0) for c in (int(round(x * 256)), 69)]
    with open(folder / "client_draw.jsonl", "w") as f:
        for n, t in shown:
            f.write(json.dumps({"f": n, "ms": 5000 + n * 1000.0 / 60, "t": t, "g": n, "vr": list(vr),
                                "k": [["iron-plate", 0, 1, pts]]}) + "\n")
    (folder / "run.json").write_text(json.dumps({
        "rects": {"save": RECT}, "fps_cap": 60, "segments": [["all", -1]],
        "stations": {"save": {"at": [16.0, 0.0], "record_s": SECS, "ups_samples": [[s, s * 60] for s in range(SECS + 1)]}}}))
    return folder


SOUND = [(n, float(n)) for n in range(TICKS + 1)]
RUNS = {
    "sound": SOUND,
    "stopped after 0.2 s": SOUND[:19],
    "a single frame": [(300, 300.0)],
    "in jumps of a second": [(n, float(n - n % 60)) for n in range(TICKS + 1)],
    "one jump of 0.7 s": [(n, 300.0 if 300 <= n < 342 else float(n)) for n in range(TICKS + 1)],
    "frozen from second 7": [(n, float(min(n, 420))) for n in range(TICKS + 1)],
}
with tempfile.TemporaryDirectory() as d:
    for k, (name, shown) in enumerate(RUNS.items()):
        folder = pathlib.Path(d) / str(k)
        folder.mkdir()
        recording(folder, shown)
        want = "PASS" if name == "sound" else "INVALID"
        res = F.judge_run(folder).result()
        text = "\n".join(F.text(res, name))
        check(res["verdict"] == want, "release judge, %s: %s, not %s\n%s" % (name, res["verdict"], want, text))
        check(all(w in text for w in ("seconds recorded 10.0", "judged ", "without a new drawn moment", "frames judged", "UPS 60.0", "fps ")),
              "release judge, %s: the numbers beside the verdict\n%s" % (name, text))
        got = R.analyze(folder, quiet=True)
        check(R.word(got).split()[0] == want and R.exit_code(got) == (0 if want == "PASS" else 2),
              "belt_truth, %s: %s, exit %d, not %s (%s)" % (name, R.word(got), R.exit_code(got), want, R.invalid_reasons(got)))

    folder = pathlib.Path(d) / "nodata"
    folder.mkdir()
    recording(folder, SOUND, vr=(100.0, 100.0, 120.0, 110.0))
    got = R.analyze(folder, quiet=True)
    check(R.exit_code(got) == 2 and any("no data" in w for w in R.invalid_reasons(got)),
          "an area with NO DATA: the run is INVALID (%s, %s)" % (R.word(got), R.invalid_reasons(got)))

# The version comparison (bench/belt_versions.py): a run with holes is FAIL to the judge; stopped or half judged it still gives no figure.
sys.path.insert(0, str(ROOT / "tools" / "bench"))
import belt_versions as BV  # noqa: E402

with tempfile.TemporaryDirectory() as d:
    for name, shown, ok in (("whole", SOUND, True), ("stopped after 0.2 s", SOUND[:19], False), ("half judged", SOUND[:TICKS // 2], False)):
        session = pathlib.Path(d) / name
        (session / "stand").mkdir(parents=True)
        recording(session / "stand", shown, holed=True)
        entry = {"state": "stand", "verdict": "FAIL", "ups": [60.0, 60.0]}  # (as a judge without the gate would have left it)
        check(F.judge_run(session / "stand").result()["verdict"] == "FAIL", "%s: holes, so FAIL to the release judge" % name)
        fig, why, picture = BV.read_state(session, entry, trial=True)
        check((fig is not None) == ok and (ok or picture and "recorded seconds were judged" in why),
              "version comparison, %s: %s" % (name, why or "accepted"))
        if fig:
            check(fig["all"]["lanes_with_holes"] == 1 and fig["all"]["hole_s_min"] > 50.0, "its holes are counted: %s" % fig["all"])

# belt_view_check.py: a lagging run is neither PASS nor FAIL.
lanes = {"lanes": [[1, "transport-belt", "transport-belt", "straight", 12, 1, 256, [512, 0], [640, 0], [768, 0], 8, 1, {}]]}
view = {"tick": 10, "lanes": [9], "game": {"1": [9, 100]}, "sim": {"1": [9, 100]}}
drawn = {"drawn": {}, "dc": [1, 0, 0]}
cap = frame_cap.choose("belts")
why = V.invalid_why(cap, str(ROOT / "no-such.log"), 40.0)
check(any("UPS 40.0" in w for w in why), "a slow game is said (%s)" % why)
check(any("UPS not measured" in w for w in V.invalid_why(cap, str(ROOT / "no-such.log"), None)), "an unmeasured UPS too")
good = V.analyze(lanes, [view], drawn, (0.0, 0.0))
late = V.analyze(lanes, [view], drawn, (0.0, 0.0), {"invalid": why})
check(good["pass"] is True and V.exit_code(good) == 0, "belt_view_check, a sound run: PASS (%s)" % good["reasons"])
check(late["pass"] is None and V.exit_code(late) == 2 and "6. INVALID: " in V.format_report(dict(late, run={})),
      "belt_view_check, a lagging run: INVALID, exit 2 (%s, %d)" % (late["pass"], V.exit_code(late)))

# The replay of recorded real belts (check.py's belt_v2_fixture_test) has an accuracy limit: without one it only counts items.
import check as C  # noqa: E402
entry = next(t for t in C.TESTS if t.name == "belt_v2_fixture_test track")
limit = [float(a.split("=")[1]) for a in entry.args if a.startswith("--min-same=")]
check(len(limit) == 1 and limit[0] >= 90.0, "the belt fixture test has a lowest score (%s)" % (entry.args,))

print("test_belt_judge_gate: %s" % ("%d failed" % failed if failed else "all passed"))
sys.exit(1 if failed else 0)
