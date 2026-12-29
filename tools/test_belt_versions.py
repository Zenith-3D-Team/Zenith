"""tools/bench/belt_versions.py without Factorio or a window: the order of the runs, the rule, what refuses a recorded state (also one
with holes), the tries that follow, the lanes' classes, and that a wrong setup ends it in red. (The judge on made-up recordings:
test_belt_judge_gate.py.)"""
import copy
import json
import pathlib
import sys
import tempfile
import types

TOOLS = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS / "bench"))
sys.path.insert(0, str(TOOLS))
import belt_versions as V  # noqa: E402

failures = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + (f": {detail}" if detail and not ok else ""), flush=True)
    if not ok:
        failures.append(name)


def red(f, *args):
    try:
        f(*args)
    except V.Red as e:
        return str(e)
    return ""


sides = [s for s, _ in V.order(5)]
check("old new new old ...", sides == ["old", "new", "new", "old"] * 2 + ["old", "new"], sides)
check("the runs of a version are counted", [n for s, n in V.order(4) if s == "new"] == [1, 2, 3, 4])

four = lambda *v: list(v)
check("better: all below, by more than the margin", V.compare(four(50, 55, 60, 52), four(30, 35, 40, 33), 1.0) == "BETTER")
check("all below but by under 10 % isn't better", V.compare(four(100, 101, 102, 103), four(96, 97, 98, 99), 1.0) == "SAME")
check("overlapping is no answer", V.compare(four(50, 55, 60, 52), four(40, 45, 51, 42), 1.0) == "NO ANSWER")
check("worse", V.compare(four(30, 35, 40, 33), four(50, 55, 60, 52), 1.0) == "WORSE")
check("same: all within a margin", V.compare(four(0, 0.2, 0, 0), four(0.1, 0, 0.3, 0), 1.0) == "SAME")
check("three runs are too few", V.compare(four(50, 55, 60), four(1, 2, 3, 4), 1.0) == "NO ANSWER")
check("state: better", V.state_word(["BETTER", "SAME", "NO ANSWER"], 0, 0) == "BETTER")
check("state: mixed is no answer", V.state_word(["BETTER", "SAME", "WORSE"], 0, 0) == "NO ANSWER")
check("state: a side measure alone isn't better", V.state_word(["NO ANSWER", "BETTER", "SAME"], 0, 0) == "NO ANSWER")
check("state: worse", V.state_word(["NO ANSWER", "WORSE", "SAME"], 0, 0) == "WORSE")
check("state: more refused for the picture is never better", V.state_word(["BETTER", "SAME", "SAME"], 0, 1) == "NO ANSWER")
w = dict.fromkeys(V.STATES, "NO ANSWER")
check("all: walking and two standing", V.overall(dict(w, walk="BETTER", fresh="BETTER", stand="BETTER")) == "BETTER")
check("all: not without walking", V.overall(dict(w, fresh="BETTER", stand="BETTER", level3="BETTER")) == "NO ANSWER")
check("all: one standing is too few", V.overall(dict(w, walk="BETTER", fresh="BETTER")) == "NO ANSWER")
check("all: a worse state spoils it", V.overall(dict(w, walk="BETTER", fresh="BETTER", stand="BETTER", level3="WORSE")) == "NO ANSWER")

check("a lane's seconds count two holes at once once", V._seconds([{"t0": 0, "t1": 59}, {"t0": 30, "t1": 89}, {"t0": 120, "t1": 120}]) == 91 / 60.0)

# A belt going west that ends at a splitter; a belt going north into the side of another; a plain one.
def line(a, b, kind="transport-belt"):
    return {"type": kind, "pts": [a, b]}


lines = {1: line((10.0, 0.5), (5.0, 0.5)), 2: line((5.0, 0.5), (4.3, 0.5), "splitter"), 3: line((0.0, 10.0), (-8.0, 10.0)),
         4: line((-4.0, 14.0), (-4.0, 10.3)), 5: line((0.0, 20.0), (9.0, 20.0))}
lanes = types.SimpleNamespace(src=types.SimpleNamespace(lines=lines), lanes=[{"lines": [j]} for j in (1, 3, 4, 5)])
got = V.lane_classes(lanes)
check("lanes by class", {k: sorted(got.get(k, ())) for k in range(4)} == {0: ["splitter"], 1: ["side-load"], 2: ["side-load"], 3: []}, dict(got))

# --- a kept session: what is refused, and what ends the whole comparison ---
want = {"rev": "x", "bridge": "0.3.3", "sha256": "aa"}
state = {"verdict": "FAIL", "ups": [60.0, 59.0], "fps": [60.0, 59], "full_tiles": 400.0, "frames": 1800, "seconds": 30.0, "went": 60.0, "item_s_min": 12.0,
         "levels": [0]}
good = {"library": {"sha256": "aa"}, "library_at_end": {"sha256": "aa"}, "states": [dict(state, state=s) for s in V.STATES]}
cls = {"lanes": 3, "lanes_with_holes": 1, "hole_s_min": 2.0, "longest_s": 0.5, "longest_tiles": 0.5, "back_min": 1000}
FIG = dict({c: dict(cls) for c, _ in V.CLASSES}, per_lane=[{"at": "1,2", "item": "iron-plate", "class": "plain", "s_min": 2.0}])
LOG = "Native library: loaded\n[profile] packs: Zenith (113), FUE5 (142); add-ons: %s; look: factorio; model choices: 0\n"

with tempfile.TemporaryDirectory() as tmp:
    d = pathlib.Path(tmp) / "old-1.1"
    (d / "start").mkdir(parents=True)

    def read(change=None, log=LOG % "none", bridge="0.3.3", judged=None):
        rel = copy.deepcopy(good)
        if change:
            change(rel)
        (d / "release.json").write_text(json.dumps(rel))
        (d / "bridge.json").write_text(json.dumps({"bridge": bridge}))
        (d / "start" / "godot.log").write_text(log)
        for s in V.STATES:  # (what this judge said of each state when it was recorded)
            (d / s).mkdir(exist_ok=True)
            (d / s / "client_draw.jsonl").write_text("x")
            x = next((e for e in rel["states"] if e["state"] == s), state)
            res = {k: x.get(k) for k in V.KEPT_OF_RESULT}
            res.update((judged or {}).get(s, {}))
            (d / s / "version_figures.json").write_text(json.dumps({"judge": V.judge_id(), "draw": 1, "result": res, "figures": FIG}))
        return V.read_session(d, V.STATES, want)

    def of(name, **kv):
        def change(rel):
            next(x for x in rel["states"] if x["state"] == name).update(kv)
        return change
    got, bad = read()
    check("a good run is read, holes and all", sorted(got) == sorted(V.STATES) and not bad and got["walk"]["fps"] == 60.0, (bad, sorted(got)))
    for name, args, says in (
            ("another library", (lambda r: r["library"].update(sha256="bb"),), "WRONG LIBRARY"),
            ("a library changed meanwhile", (lambda r: r["library_at_end"].update(sha256="bb"),), "WRONG LIBRARY"),
            ("another bridge", (None, LOG % "none", "0.3.4"), "bridge 0.3.4"),
            ("no native library", (None, (LOG % "none").replace("loaded", "missing")), "native library"),
            ("an add-on", (None, LOG % "cozy-shaders 0.7.0"), "add-ons"),
            ("no Zenith pack", (None, (LOG % "none").replace("Zenith (113), ", "")), "Zenith pack")):
        check("red: " + name, says in red(read, *args), red(read, *args))
    for name, state_name, args, says, picture in (
            ("half judged, with holes (FAIL)", "stand", {"judged": {"stand": {"invalid": "only 15.0 of 30.0 recorded seconds were judged"}}}, "15.0 of 30.0", True),
            ("a picture that stood still, with holes", "walk", {"judged": {"walk": {"invalid": "the drawn moment stood still for 3.00 s"}}}, "stood still", True),
            ("59.4 UPS with holes", "stand", {"change": of("stand", ups=[59.4, 50.0])}, "59.4 UPS", True),
            ("45 fps with holes, as under a heavy log", "stand", {"change": of("stand", fps=[45.0, 38])}, "45.0 fps (worst second 38)", True),
            ("one second of 49 fps", "stand", {"change": of("stand", fps=[59.8, 49])}, "worst second 49", True),
            ("no fps", "stand", {"change": of("stand", fps=None)}, "no fps", True),
            ("59.46 UPS, which rounds to 59.5", "stand", {"change": of("stand", ups=[59.5, 58.0], ups_exact=59.46)}, "59.5 UPS", True),
            ("no UPS", "stand", {"change": of("stand", ups=None)}, "no UPS", True),
            ("59.0 UPS without holes", "stand", {"change": of("stand", verdict="INVALID", why="the game ran at 59.0 UPS", ups=[59.0, 58.0])},
             "59.0 UPS", True),
            ("another rate level", "level3", {"change": of("level3", verdict="INVALID", why="the bridge was at rate level 2")}, "rate level 2", False),
            ("not run", "fresh", {"change": of("fresh", verdict="NOT RUN", why="the client went")}, "NOT RUN, the client went", False),
            ("no rows of the game", "fresh", {"change": of("fresh", full_tiles=0.0)}, "no rows", False),
            ("too few frames", "fresh", {"change": of("fresh", frames=200)}, "200 frames", True),
            ("no walk", "walk", {"change": of("walk", went=3.0)}, "went only", False),
            ("a state missing", "level3", {"change": lambda r: r["states"].pop()}, "not recorded", False)):
        got, bad = read(**args)
        check("refused: " + name, state_name not in got and says in bad.get(state_name, ("", None))[0] and bad[state_name][1] == picture
              and len(got) == len(V.STATES) - 1, bad)
    (d / "release.json").unlink()
    got, bad = V.read_session(d, V.STATES, want)
    check("no result: every state refused", not got and len(bad) == 5 and "no complete session" in bad["walk"][0], bad)
    one = read()[0]

# --- the tries ---
calls = []


def record(side, no, attempt, states):
    calls.append((side, no, attempt, len(states)))
    bad = {"junction": ("INVALID: stood still", True)} if (side, no) == ("new", 2) and attempt < 3 else {}
    bad.update({"level3": ("59.0 UPS", False)} if (side, no) == ("old", 1) else {})
    return {s: one[s] for s in states if s not in bad}, {s: bad[s] for s in states if s in bad}


runs, refused, tried = V.collect(V.order(5), record)
check("a refused state is recorded again, up to it", ("new", 2, 2, 3) in calls and ("new", 2, 3, 3) in calls and ("new", 2, 1, 5) in calls, calls)
check("at most three tries, and then no figure", [c[2] for c in calls if c[:2] == ("old", 1)] == [1, 2, 3] and runs["old"][0]["level3"] is None)
check("every refused try is named", len(refused) == 5 and tried == {"old": 27, "new": 27}, (len(refused), tried))
check("a run with nothing in three tries ends it", "not one state" in red(V.collect, V.order(5), lambda *a: ({}, {})))

lines, words = V.report(runs, refused, tried)
text = "\n".join(lines)
check("same figures are the same", words["walk"] == "SAME" and words["all"] == "SAME", words)
check("four runs still answer", words["level3"] == "SAME", words)
check("the share of refused tries, both sides", "Refused, the old version: 3 of 27" in text and "Refused, the new version: 2 of 27" in text, text[:900])
check("n and the range", "2.00 [2.00..2.00] n=5" in text)
check("walking and standing apart", text.index("AT WALKING PACE") < text.index("STANDING STILL"))
check("splitters and side-loading apart", "at a splitter" in text and "in a side-load" in text)
for r in runs["new"]:
    r["walk"] = copy.deepcopy(r["walk"])
    r["walk"]["all"]["hole_s_min"] = 0.1
check("better where all runs are", V.report(runs, refused, tried)[1]["walk"] == "BETTER")

# --- what keeps BETTER from being said ---
def walk(old=None, new=None, refused=()):
    """The report where the new version's holes are far fewer while walking; old, new: per run, what differs besides."""
    both = {}
    for side, more, holes in (("old", old, 2.0), ("new", new, 0.1)):
        both[side] = []
        for i in range(5):
            x = copy.deepcopy(one["walk"])
            x.update(fps=60.0, full_tiles=400.0)
            x["all"].update(hole_s_min=holes, longest_s=0.5, back_min=1000)
            for k, v in (more or {}).items():
                (x["all"] if k in x["all"] else x)[k] = v[i] if isinstance(v, list) else v
            both[side].append({"walk": x})
    lines, words = V.report(both, refused, {"old": 5, "new": 6}, states=("walk",))
    return words["walk"], "\n".join(lines)


check("fewer holes and the rest alike is better", walk()[0] == "BETTER", walk()[1])
for name, kw in (("the longest hole far worse on average, runs overlapping", {"new": {"longest_s": [0.4, 3.0, 3.0, 3.0, 0.4]}}),
                 ("jumps far worse on average, runs overlapping", {"new": {"back_min": [900, 9000, 9000, 9000, 900]}}),
                 ("fewer frames a second", {"new": {"fps": 50.0}}),
                 ("more frames a second", {"old": {"fps": 50.0}}),
                 ("less full lane in view", {"new": {"full_tiles": 340.0}})):
    word, text = walk(**kw)
    check("not better: " + name, word == "NO ANSWER" and "not BETTER: " in text, (word, text[-1500:]))
check("frames 8 % apart don't matter", walk(new={"fps": 55.5})[0] == "BETTER")
why, counts = V.refusal("stand", dict(state, ups=[58.0, 57.0]))
check("a refusal for UPS counts against its version", "58.0 UPS" in why and counts, (why, counts))
word, text = walk(refused=[{"side": "new", "run": 1, "try": 1, "state": "walk", "why": why, "counts": counts}])
check("a version that had to be repeated for its UPS isn't better, and the report says it",
      word == "NO ANSWER" and "1 of them counted against it" in text, (word, text[:1200]))
text = walk()[1]
check("both versions' own figures come first", "seconds with a hole a minute 2.0 / 0.1" in text
      and text.index("THE FIGURES THEMSELVES") < text.index("Refused") < text.index("walk (walking"), text[:600])
check("the rule says the verdict is relative", "BETTER doesn't mean good" in V.RULE)

print("%d failed" % len(failures) if failures else "all passed")
sys.exit(1 if failures else 0)
