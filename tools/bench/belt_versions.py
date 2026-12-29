"""Two whole versions of Zenith on the same belts: is the newer one better than the older one? Real Factorio, the real client in a
1920x1080 window (muted, the default settings and camera, the Zenith pack, no add-ons), each version with its own bridge and its own
native library. Both are recorded and judged by THIS checkout's tools (belt_full_lanes.py: the game's own rows against what is
drawn); nothing of a version's own tools folder is run.

    python tools/bench/belt_versions.py --plan      what would run, and every check that needs neither Factorio nor a window
    python tools/bench/belt_versions.py --prepare   the two checkouts and their first import (headless)
    python tools/bench/belt_versions.py --trial     each version once, short: does everything work? Its figures count for nothing
    python tools/bench/belt_versions.py             the comparison; the same command goes on after a stop
    python tools/bench/belt_versions.py --report    the verdict from the kept runs
    python tools/bench/belt_versions.py --dry-run --kept-old <folder> ... --kept-new <folder> ...
                                                    the report from kept release-test folders: no game, no window, no comparison

    --save <zip>     the save (a copy is played)          --models <folder>  the folder with Zenith.zip
    --godot <exe>    the Godot build for both             --factorio <exe>   default: the installed one
    --work <folder>  checkouts and runs, on an SSD        --new, --old       revisions (default HEAD and 0.3.3)

Needs numpy. Opens windows: only where nobody uses the PC. A wrong setup ends it in red (exit 1): another library, bridge or pack than
the revision has, an add-on. A recorded state the judge can't stand behind gives no figure: it is named in the report and recorded
again, up to TRIES times. Exit 75: tests are locked, or somebody plays (NOT RUN). See RULE below for the verdict; it is written into
the work folder before the first run and must not change after it. About 7 minutes a run, 10 runs; after the first one it says when
it will be done."""
import argparse
import collections
import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys
import time

HERE = pathlib.Path(__file__).resolve()
TOOLS = HERE.parents[1]
ROOT = TOOLS.parent
sys.path.insert(0, str(TOOLS))

LIBRARY = "client/native/bin/belt_sim.windows.template_release.x86_64.dll"
STATES = ("fresh", "walk", "junction", "stand", "level3")
WHAT = {"fresh": "just joined, standing at the bus", "walk": "walking along the bus and back", "junction": "standing at a junction with splitters",
        "stand": "standing at the bus, minutes after joining", "level3": "standing at the bus, the bridge held at rate level 3 (Hold 60's last)"}
OLD = "e4039c4bc"  # 0.3.3's commit (the tag v0.3.3; a clone of the working repo has the commit, not the tag)
JUNCTION = (-90.0, -18.0)  # (belt_truth_fixture.py's bus-splitters)
UPS_MIN, FRAMES_MIN, FULL_MIN = 59.5, 300, 20.0
FPS_MIN, FPS_WORST = 58.0, 50.0  # frames a second on average, and in every second (belt_truth_run.held)
APART = 0.10  # frames a second or full lane in view further apart than this: no BETTER
RUNS, MIN_N, TRIES = 5, 4, 3
MARGIN = 0.10
# (what a player sees, less is better: key, floor of the margin, how it is called)
MEASURES = (("hole_s_min", 1.0, "seconds with a hole a minute, all lanes added"), ("longest_s", 0.25, "longest hole, seconds"),
            ("back_min", 300.0, "items jumping back a minute"))
CLASSES = (("all", "all lanes"), ("splitter", "lanes that start or end at a splitter"), ("side-load", "lanes in a side-load"),
           ("plain", "the other lanes"))
NEAR_END, NEAR_SIDE = 0.35, 0.45  # tiles: a lane's end at a splitter; a lane's end beside the lane it loads from the side
RULE = """Written down before any figure of this comparison was seen.
Each version is recorded 5 times (order old new new old old new new old old new), 5 states a run, both judged by the same judge.
A state of a run that the judge can't stand behind gives no figure (under 90 % of its seconds judged, the drawn moment still for
over 0.5 s, under 58 frames a second on average or under 50 in any second, under 59.5 UPS, another rate level, too little full lane, a walk that didn't walk, not
recorded), holes or not; it is recorded again, up to 3 tries. Every accepted state counts; none is left out for its figures.
Per state and measure (less is better), over the accepted runs, at least 4 of each version:
  measures: seconds with a hole a judged minute (all lanes added; the MAIN one), the longest hole in seconds, items jumping back a minute.
  margin: 10 % of the old version's mean, at least 1 s / 0.25 s / 300 jumps.
  BETTER: every new run is below every old run and the means differ by more than the margin.  WORSE: the reverse.
  SAME: all runs of both lie within one margin of each other.  Otherwise NO ANSWER: the difference is within the spread.
A state is BETTER when the main measure is BETTER and none is WORSE; WORSE when one is WORSE and none BETTER; SAME when all are SAME;
otherwise NO ANSWER. A state is not called BETTER when the new version's mean longest hole or mean jumps are worse than the old one's
by more than the margin (overlapping runs or not); when it had more of its tries refused for its picture (not judged, stood still, too
few frames) or its UPS than the old one; or when the two versions' mean frames a second, or mean full lane in view, are over 10 % apart.
The verdict is relative: if both versions are full of holes, BETTER doesn't mean good.
All together: BETTER when walking is BETTER, at least two of the four standing states are BETTER and no state is WORSE; WORSE when a
state is WORSE and none BETTER; SAME when every state is SAME; otherwise NO ANSWER.
The lanes are also shown apart (at a splitter, in a side-load, the others); those lines decide nothing. The inside of a splitter,
a loader or a tunnel is not judged. The runs of one PC on one save say nothing about other bases or slower PCs."""


class Red(Exception):
    """A mistake: the comparison ends."""


def git(tree, *args):
    p = subprocess.run(["git", "-C", str(tree), *args], capture_output=True, text=True, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    if p.returncode:
        raise Red("git %s in %s: %s" % (" ".join(args), tree, p.stderr.strip()[:200]))
    return p.stdout.strip()


def order(runs):
    """old new new old old new new old ...: [("old", 1), ("new", 1), ...], `runs` of each."""
    out, n = [], {"old": 0, "new": 0}
    for pair in range(runs):
        for side in ("old", "new") if pair % 2 == 0 else ("new", "old"):
            n[side] += 1
            out.append((side, n[side]))
    return out


# --- the two checkouts -------------------------------------------------------------------------------------------------------

def facts(rev):
    """What the revision itself says it is: commit, library blob, the client's and the bridge's version."""
    c = git(ROOT, "rev-parse", "--verify", rev + "^{commit}")
    client = re.search(r'config/version="([^"]+)"', git(ROOT, "show", c + ":client/project.godot"))
    return {"rev": rev, "commit": c, "library": git(ROOT, "rev-parse", "%s:%s" % (c, LIBRARY)), "client": client[1] if client else "?",
            "bridge": json.loads(git(ROOT, "show", c + ":mod/factorio-3d-bridge/info.json"))["version"]}


def check_tree(tree, want):
    """The checkout is the revision, unchanged, with its own library; the library's SHA-256."""
    if git(tree, "rev-parse", "HEAD") != want["commit"]:
        raise Red("%s is at %s, not at %s (%s)" % (tree, git(tree, "rev-parse", "--short", "HEAD"), want["commit"][:9], want["rev"]))
    dirty = git(tree, "status", "--porcelain", "--untracked-files=no")
    if dirty:
        raise Red("%s has changes: %s" % (tree, dirty.splitlines()[0]))
    dll = pathlib.Path(tree) / LIBRARY
    if not dll.is_file():
        raise Red("no library in %s" % tree)
    if git(tree, "hash-object", LIBRARY) != want["library"]:
        raise Red("WRONG LIBRARY in %s: not the one %s was committed with" % (tree, want["rev"]))
    return hashlib.sha256(dll.read_bytes()).hexdigest()


def trees(a, want):
    out = {}
    for side in ("old", "new"):
        t = a.work / ("tree-" + side)
        if not t.exists():
            git(ROOT, "worktree", "add", "--detach", str(t), want[side]["commit"])
        out[side] = t
    return out


# --- one session, in its own process ------------------------------------------------------------------------------------------

def child(argv):
    """--child <old|new> <out> <states> <seconds> <bridge version> -- <belt_truth.py's options>: the release test's session with this
    comparison's states."""
    _side, out, states, _secs, bridge = argv[:5]
    import belt_full_lanes as F
    import belt_truth_release as L
    import belt_truth_run as R
    L.EXTRA = tuple(L.EXTRA) + ("junction", "stand")
    L.other_reds = lambda *a: None

    class Release(L.Release):
        def __init__(self, run, a, base, judge_mod):
            super().__init__(run, a, base, judge_mod)
            said = run.rc("/sc rcon.print('bridge '..tostring(script.active_mods['factorio-3d-bridge']))") or ""
            m = re.search(r"bridge (\S+)", said)
            self.version = m[1] if m else "?"
            (pathlib.Path(base) / "bridge.json").write_text(json.dumps({"bridge": self.version, "profile": run.info.get("profile")}))
            if self.version != bridge:
                raise SystemExit("the game runs bridge %s, not %s" % (self.version, bridge))

        def _one(self, k, state):
            a, at = self.a, self.a.at_xy
            if state == "junction":
                a.at_xy = JUNCTION
            try:
                res = super()._one(k, state)
            finally:
                a.at_xy = at
            folder = self.base / state
            judge = seen.get(folder.resolve())
            if judge is not None:  # (the figures from the judge that judged it, so nothing is judged twice)
                save_figures(folder, judge, judge.result())
            return res
    seen, judge_run = {}, F.judge_run

    def keep(folder, *args, **kw):
        seen[pathlib.Path(folder).resolve()] = judge = judge_run(folder, *args, **kw)
        return judge
    F.judge_run = keep
    L.Release = Release
    return R.main(argv[argv.index("--") + 1:] + ["--release", "--all-numbers", "--states", states, "--out", out])


# --- the figures of one recorded state (this checkout's judge, whatever version recorded it) ----------------------------------

def judge_id():
    """Which judge made a figure: the judge's files and this one."""
    h = hashlib.sha256()
    for f in (TOOLS / "belt_full_lanes.py", TOOLS / "belt_truth_compare.py", HERE):
        h.update(f.read_bytes().replace(b"\r\n", b"\n"))
    return h.hexdigest()[:16]


def _from_segment(p, a, b):
    dx, dy = b[0] - a[0], b[1] - a[1]
    n = dx * dx + dy * dy
    f = 0.0 if n <= 0 else max(0.0, min(1.0, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / n))
    return ((p[0] - a[0] - f * dx) ** 2 + (p[1] - a[1] - f * dy) ** 2) ** 0.5


def _unit(a, b):
    d = ((b[0] - a[0]) ** 2 + (b[1] - a[1]) ** 2) ** 0.5 or 1.0
    return (b[0] - a[0]) / d, (b[1] - a[1]) / d


def lane_classes(lanes):
    """{lane: {"splitter", "side-load"}} of the judge's lanes: a lane that starts or ends at a splitter; a lane that ends at the side of
    another, and that other one."""
    lines = lanes.src.lines
    at_splitter = [p for l in lines.values() if l["type"] in ("splitter", "lane-splitter") for p in (l["pts"][0], l["pts"][-1])]
    near = lambda p: any((p[0] - q[0]) ** 2 + (p[1] - q[1]) ** 2 <= NEAR_END ** 2 for q in at_splitter)
    paths = [[p for j in lane["lines"] for p in lines[j]["pts"]] for lane in lanes.lanes]
    out, cells = collections.defaultdict(set), collections.defaultdict(list)
    for k, path in enumerate(paths):
        for a, b in zip(path, path[1:]):
            if a != b:
                for x in range(int(min(a[0], b[0]) // 1), int(max(a[0], b[0]) // 1) + 1):
                    for y in range(int(min(a[1], b[1]) // 1), int(max(a[1], b[1]) // 1) + 1):
                        cells[(x, y)].append((k, a, b))
    for k, path in enumerate(paths):
        start, end = path[0], path[-1]
        if near(start) or near(end):
            out[k].add("splitter")
        if near(end):
            continue
        way = _unit(path[-2], end)
        for x in range(int(end[0] // 1) - 1, int(end[0] // 1) + 2):
            for y in range(int(end[1] // 1) - 1, int(end[1] // 1) + 2):
                for other, a, b in cells.get((x, y), ()):
                    u = _unit(a, b)
                    if (other != k and abs(way[0] * u[0] + way[1] * u[1]) < 0.5 and _from_segment(end, a, b) <= NEAR_SIDE
                            and _from_segment(end, paths[other][0], paths[other][0]) > 0.6):
                        out[k].add("side-load")
                        out[other].add("side-load")
    return out


def _seconds(holes):
    """Seconds in which a lane had a hole: its holes' times, counted once."""
    total, end = 0.0, None
    for a, b in sorted((h["t0"], h["t1"] + 1.0) for h in holes):
        total += max(0.0, b - (a if end is None else max(a, end)))
        end = b if end is None else max(end, b)
    return total / 60.0


def figures(judge, res):
    """What a player sees, by class of lane, and lane by lane."""
    classes = lane_classes(judge.lanes)
    mins = max(res["seconds"] / 60.0, 1e-9)
    by = collections.defaultdict(list)
    for h in judge.holes:
        by[h["lane"]].append(h)
    names = {r["lane"]: r["item"] for r in res["lanes"]}
    out = {}
    for cls, _ in CLASSES:
        mine = lambda k: cls == "all" or (not classes.get(k) if cls == "plain" else cls in classes.get(k, ()))
        holes = {k: v for k, v in by.items() if mine(k)}
        longest = max((h for v in holes.values() for h in v), key=lambda h: h["t1"] - h["t0"], default=None)
        out[cls] = {"lanes": sum(mine(k) for k in range(len(judge.lanes.lanes))), "lanes_with_holes": len(holes),
                    "hole_s_min": round(sum(_seconds(v) for v in holes.values()) / mins, 2),
                    "longest_s": round((longest["t1"] - longest["t0"] + 1.0) / 60.0, 2) if longest else 0.0,
                    "longest_tiles": round(max([h["most"] for v in holes.values() for h in v] or [0.0]), 2),
                    "back_min": round(sum(n for k, n in judge.back_by.items() if mine(k)) / mins)}
    per = []
    for k, v in by.items():
        x, y = judge.lanes.world(k * F_WIDE)
        per.append({"at": "%.0f,%.0f" % (x, y), "item": names.get(k, "?"), "class": "+".join(sorted(classes.get(k, ()))) or "plain",
                    "s_min": round(_seconds(v) / mins, 2)})
    out["per_lane"] = sorted(per, key=lambda r: -r["s_min"])
    return out


F_WIDE = 4096.0  # (belt_full_lanes.WIDE: a lane's place is its number * WIDE + tiles along it)
KEPT_OF_RESULT = ("verdict", "invalid", "why", "frames", "seconds", "full_tiles", "went", "item_s_min", "holes", "holes_min", "largest", "judged")


def save_figures(folder, judge, res):
    draw = pathlib.Path(folder) / "client_draw.jsonl"
    got = {"judge": judge_id(), "draw": draw.stat().st_size if draw.is_file() else 0, "result": {k: res.get(k) for k in KEPT_OF_RESULT},
           "figures": figures(judge, res)}
    (pathlib.Path(folder) / "version_figures.json").write_text(json.dumps(got, indent=1), encoding="utf-8")
    return got


def judged(folder):
    """The state's figures by THIS judge: what was kept when it was recorded, if it is this judge's and of this recording; else judged now
    (nothing is written)."""
    import belt_full_lanes as F
    folder = pathlib.Path(folder)
    draw = folder / "client_draw.jsonl"
    try:
        kept = json.loads((folder / "version_figures.json").read_text(encoding="utf-8"))
        if kept["judge"] == judge_id() and kept["draw"] == draw.stat().st_size:
            return kept
    except (OSError, ValueError, KeyError):
        pass
    judge = F.judge_run(folder)
    res = judge.result()
    return {"result": {k: res.get(k) for k in KEPT_OF_RESULT}, "figures": figures(judge, res)}


def refusal(state, x, trial=False):
    """(why this state gives no figure or "", whether it counts against the version: its picture or its UPS). x: the release test's
    entry with this judge's result over it."""
    frames = 60 if trial else FRAMES_MIN
    slow = not x.get("ups") or (x.get("ups_exact") or x["ups"][0]) < UPS_MIN  # (59.46 reads 59.5)
    if x["verdict"] in ("NOT RUN", "INVALID"):
        return "%s, %s" % (x["verdict"], x.get("why") or x.get("invalid") or "too little in view"), bool(x.get("invalid")) or (slow and x["verdict"] == "INVALID")
    if x.get("invalid"):  # (a state with holes says FAIL whatever else went wrong)
        return "INVALID: %s" % x["invalid"], True
    if x.get("why"):
        return "INVALID: %s" % x["why"], slow
    if x.get("stopped"):
        return "stopped at its first hole", False
    if slow:
        return "INVALID, %s UPS" % ("no" if not x.get("ups") else "%.1f" % x["ups"][0]), True
    fps, worst = x.get("fps") or [(x.get("judged") or {}).get("fps"), None]  # (a run kept from before says its average alone)
    if fps is None or fps < FPS_MIN or worst is not None and worst < FPS_WORST:
        return "INVALID, %s fps%s" % ("no" if fps is None else "%.1f" % fps, "" if worst is None else " (worst second %d)" % worst), True
    if (x.get("full_tiles") or 0.0) < FULL_MIN:
        return "no rows of the game to judge by (%.1f tiles of full lane in view)" % (x.get("full_tiles") or 0.0), False
    if x["frames"] < frames:
        return "only %d frames compared" % x["frames"], True
    if state == "walk" and x["went"] < 30.0:
        return "the character went only %.1f tiles" % x["went"], False
    return "", False


def read_state(folder, entry, trial=False):
    """(figures, "", False) of a recorded state, or (None, why, whether it counts against the version)."""
    try:
        new = judged(pathlib.Path(folder) / entry["state"])
    except (OSError, ValueError, KeyError) as e:
        return None, "not judged: %s" % e, False
    x = dict(entry, **{k: v for k, v in new["result"].items() if k not in ("verdict", "why")})
    if entry.get("verdict") not in ("NOT RUN", "INVALID"):  # (what the session found against it stays)
        x.update(verdict=new["result"]["verdict"], why=new["result"]["why"])
    why, picture = refusal(entry["state"], x, trial)
    if why:
        return None, why, picture
    n = x.get("judged") or {}
    return dict(new["figures"], ups=x.get("ups"), fps=round(x["frames"] / max(x["seconds"], 1e-9), 1), full_tiles=x["full_tiles"],
                item_s_min=x["item_s_min"], judged_s=n.get("judged_s"), recorded_s=n.get("recorded_s"), stall_s=n.get("stall_s"),
                levels=x.get("levels") or []), "", False


def read_session(folder, states, want, trial=False):
    """A kept session: ({state: figures}, {state: (why it gives none, it counts against the version)}). Red when it isn't the version or the
    setup that was asked for."""
    folder = pathlib.Path(folder)
    try:
        rel = json.loads((folder / "release.json").read_text(encoding="utf-8"))
        bridge = json.loads((folder / "bridge.json").read_text(encoding="utf-8"))["bridge"]
        log = (folder / "start" / "godot.log").read_text(encoding="utf-8", errors="replace")
    except (OSError, ValueError, KeyError) as e:
        return {}, {s: ("no complete session (%s)" % e, False) for s in states}
    if bridge != want["bridge"]:
        raise Red("%s: bridge %s in the game, not %s" % (folder.name, bridge, want["bridge"]))
    if "Native library: loaded" not in log:
        raise Red("%s: the client's log doesn't say that its native library was loaded" % folder.name)
    prof = [l for l in log.splitlines() if l.startswith("[profile]")]
    if not prof or not re.search(r"packs: .*\bZenith \(", prof[-1]) or not re.search(r"; add-ons: none(;|$)", prof[-1]):
        raise Red("%s: not the Zenith pack without add-ons: %s" % (folder.name, prof[-1][:160] if prof else "no [profile] line"))
    lib = [rel.get(k) and rel[k]["sha256"] for k in ("library", "library_at_end")]
    if not lib[0] or lib[0] != lib[1] or want.get("sha256") not in (None, lib[0]):
        raise Red("%s: WRONG LIBRARY: %s at the start, %s at the end, %s expected" % (folder.name, lib[0], lib[1], want.get("sha256")))
    entries = {x["state"]: x for x in rel["states"]}
    got, bad = {}, {}
    for s in states:
        if s not in entries:
            bad[s] = ("not recorded", False)
            continue
        fig, why, picture = read_state(folder, entries[s], trial)
        if fig is None:
            bad[s] = (why, picture)
        else:
            got[s] = fig
    return got, bad


def collect(todo, record, states=STATES):
    """Every run of the order, its refused states recorded again up to TRIES times. record(side, no, try, states) -> read_session's
    pair. ({side: [{state: figures or None}, ...]}, [refused tries], {side: tries looked at})."""
    runs, refused, tried = {"old": [], "new": []}, [], {"old": 0, "new": 0}
    for i, (side, no) in enumerate(todo):
        have = {}
        for attempt in range(1, TRIES + 1):
            missing = [s for s in states if s not in have]
            if not missing:
                break
            # (the states before a missing one are recorded again too: each state stays as long after the join as it was)
            got, bad = record(side, no, attempt, states[:states.index(missing[-1]) + 1])
            for s in missing:
                tried[side] += 1
                if s in got:
                    have[s] = got[s]
                else:
                    why, picture = bad.get(s, ("not recorded", False))
                    refused.append({"side": side, "run": no, "try": attempt, "state": s, "why": why, "counts": picture})
                    print("    refused: %s run %d try %d, %s: %s" % (side, no, attempt, s, why), flush=True)
        if not have:
            raise Red("%s run %d: not one state in %d tries (%s)" % (side, no, TRIES, refused[-1]["why"]))
        runs[side].append({s: have.get(s) for s in states})
    return runs, refused, tried


# --- the verdict (pure) --------------------------------------------------------------------------------------------------------

def compare(old, new, floor):
    """BETTER, WORSE, SAME or NO ANSWER by RULE; old, new: a measure's value in each accepted run."""
    if len(old) < MIN_N or len(new) < MIN_N:
        return "NO ANSWER"
    a, b = sum(old) / len(old), sum(new) / len(new)
    margin = max(MARGIN * a, floor)
    if max(new) < min(old) and a - b > margin:
        return "BETTER"
    if min(new) > max(old) and b - a > margin:
        return "WORSE"
    return "SAME" if max(old + new) - min(old + new) <= margin else "NO ANSWER"


def state_word(words, refused_old, refused_new):
    """words: the three measures' (the main one first); refused_*: tries of this state that count against the version."""
    if "WORSE" in words:
        return "NO ANSWER" if "BETTER" in words else "WORSE"
    if words[0] == "BETTER":
        return "NO ANSWER" if refused_new > refused_old else "BETTER"
    return "SAME" if all(w == "SAME" for w in words) else "NO ANSWER"


def not_better(side, refused_old, refused_new):
    """Why a state can't be called BETTER by RULE, whatever the runs' ranges say ([]: nothing)."""
    mean = lambda v: sum(v) / len(v)
    why = []
    for key, floor, what in MEASURES[1:]:
        o, n = (mean([x["all"][key] for x in side[k]]) for k in ("old", "new"))
        if n - o > max(MARGIN * o, floor):
            why.append("%s, mean %.2f against %.2f, worse by more than the margin" % (what, n, o))
    if refused_new > refused_old:
        why.append("more tries refused for its picture or UPS (%d against %d)" % (refused_new, refused_old))
    for key, what in (("fps", "frames a second"), ("full_tiles", "full lane in view, tiles")):
        o, n = (mean([x[key] for x in side[k]]) for k in ("old", "new"))
        if abs(o - n) > APART * max(o, n):
            why.append("%s: %.0f old, %.0f new, over %.0f %% apart" % (what, o, n, 100 * APART))
    return why


def absolute(runs, states):
    """Both versions' own figures, before any word about which is better."""
    out = ["THE FIGURES THEMSELVES (all lanes, mean of the accepted runs). The verdict is relative: if both are full of holes, BETTER doesn't mean good."]
    for s in states:
        side = {k: [r[s] for r in runs[k] if r.get(s)] for k in ("old", "new")}
        said = []
        for key, what, f in (("hole_s_min", "seconds with a hole a minute", "%.1f"), ("longest_s", "longest hole s", "%.2f"),
                             ("back_min", "jumps back a minute", "%.0f"), ("lanes_with_holes", "lanes with a hole", "%.0f")):
            v = [f % (sum(x["all"][key] for x in side[k]) / len(side[k])) if side[k] else "-" for k in ("old", "new")]
            said.append("%s %s / %s" % (what, *v))
        out.append("  %s, old / new: %s" % (s, "; ".join(said)))
    return out


def overall(words):
    standing = [w for s, w in words.items() if s != "walk"]
    if "WORSE" in words.values():
        return "NO ANSWER" if "BETTER" in words.values() else "WORSE"
    if words.get("walk") == "BETTER" and standing.count("BETTER") >= 2:
        return "BETTER"
    return "SAME" if words and all(w == "SAME" for w in words.values()) else "NO ANSWER"


def spread(values, f):
    if not values:
        return "n=0"
    return "%s [%s..%s] n=%d" % (f % (sum(values) / len(values)), f % min(values), f % max(values), len(values))


def report(runs, refused=(), tried=None, states=STATES, names=("the old version", "the new version")):
    """runs: {"old": [{state: figures or None}, ...], "new": [...]}. The lines, and {state: word} with the word over all under "all"."""
    lines, words = [], {}
    if not runs["old"] or not runs["new"]:
        raise Red("%d runs of the old version, %d of the new" % (len(runs["old"]), len(runs["new"])))
    lines.append("old = %s, new = %s. n = accepted runs; mean [lowest..highest]. Less is better everywhere." % names)
    lines += [""] + absolute(runs, states) + [""]
    for side, name in zip(("old", "new"), names):
        mine = [r for r in refused if r["side"] == side]
        n = (tried or {}).get(side) or sum(1 for r in runs[side] for s in states if r.get(s))
        lines.append("Refused, %s: %d of %d tries of a state (%.0f %%), %d of them counted against it (picture or UPS)%s" % (
            name, len(mine), n, 100.0 * len(mine) / max(1, n), sum(bool(r.get("counts")) for r in mine), ":" if mine else "."))
        lines += ["    run %d try %d, %s: %s" % (r["run"], r["try"], r["state"], r["why"]) for r in mine]
    for head, which in (("AT WALKING PACE", [s for s in states if s == "walk"]), ("STANDING STILL", [s for s in states if s != "walk"])):
        if which:
            lines += ["", head]
        for s in which:
            side = {k: [r[s] for r in runs[k] if r.get(s)] for k in ("old", "new")}
            out, main = [], []
            for cls, label in CLASSES:
                out.append("  %s (%s lanes)" % (label, "/".join(sorted({str(x[cls]["lanes"]) for v in side.values() for x in v})) or "?"))
                for key, floor, what in MEASURES:
                    o, n = ([x[cls][key] for x in side[k]] for k in ("old", "new"))
                    word = compare(o, n, floor)
                    if cls == "all":
                        main.append(word)
                    f = "%.0f" if key == "back_min" else "%.2f"
                    out.append("      %-46s old %-30s new %-30s %s" % (what, spread(o, f), spread(n, f), word))
                o, n = ([x[cls]["lanes_with_holes"] for x in side[k]] for k in ("old", "new"))
                out.append("      %-46s old %-30s new %s" % ("lanes with a hole", spread(o, "%.0f"), spread(n, "%.0f")))
            pic = [sum(1 for r in refused if r["side"] == k and r["state"] == s and r.get("counts")) for k in ("old", "new")]
            words[s] = state_word(main, *pic) if side["old"] and side["new"] else "NO ANSWER"
            stop = not_better(side, *pic) if side["old"] and side["new"] and main[0] == "BETTER" else []
            if stop and words[s] == "BETTER":
                words[s] = "NO ANSWER"
            lines.append("%s (%s): %s" % (s, WHAT[s], words[s]))
            lines += ["  not BETTER: %s" % w for w in stop]
            lines += out
            seconds = collections.defaultdict(lambda: {"old": 0.0, "new": 0.0})
            for k, v in side.items():
                for x in v:
                    for r in x["per_lane"]:
                        seconds[(r["at"], r["item"], r["class"])][k] += r["s_min"] / len(v)
            for key, v in sorted(seconds.items(), key=lambda kv: -max(kv[1].values()))[:5]:
                lines.append("      lane from (%s), %s, %s: seconds with a hole a minute old %.1f, new %.1f" % (*key, v["old"], v["new"]))
            o, n = ([x["item_s_min"] for x in side[k]] for k in ("old", "new"))
            lines.append("      %-46s old %-30s new %s" % ("missing item-seconds a minute", spread(o, "%.1f"), spread(n, "%.1f")))
            o, n = ([x["fps"] for x in side[k]] for k in ("old", "new"))
            lines.append("      %-46s old %-30s new %s" % ("frames a second", spread(o, "%.0f"), spread(n, "%.0f")))
            seen = [sorted({v for x in side[k] for v in x.get("levels", [])}) for k in ("old", "new")]
            if s != "level3" and any(max(v, default=0) for v in seen):
                lines.append("      rate levels the bridge took by itself: old %s, new %s" % tuple(seen))
            o, n = ([x["full_tiles"] for x in side[k]] for k in ("old", "new"))
            lines.append("      %-46s old %-30s new %s" % ("full lane in view, tiles", spread(o, "%.0f"), spread(n, "%.0f")))
    words["all"] = overall(words)
    lines += ["", "ALL TOGETHER: %s%s" % (words["all"], {"BETTER": ": %s is better than %s" % (names[1], names[0]),
                                                     "WORSE": ": %s is worse than %s" % (names[1], names[0])}.get(words["all"], ""))]
    return lines, words


def dry_run(old, new):
    """The report from kept release-test folders: shows that the tool reads and judges them; no comparison (no setup checks, any builds)."""
    folders = {"old": old, "new": new}
    entries = {k: [(pathlib.Path(f), {x["state"]: x for x in json.loads((pathlib.Path(f) / "release.json").read_text(encoding="utf-8"))["states"]})
                   for f in v] for k, v in folders.items()}
    have = [s for s in STATES if all(s in e for v in entries.values() for _, e in v)]
    if not have:
        raise Red("no state is in every one of these folders")
    runs, refused, tried = {"old": [], "new": []}, [], {"old": 0, "new": 0}
    for side, v in entries.items():
        for no, (folder, e) in enumerate(v, 1):
            run = {}
            for s in have:
                tried[side] += 1
                run[s], why, picture = read_state(folder, e[s])
                if why:
                    refused.append({"side": side, "run": no, "try": 1, "state": s, "why": why, "counts": picture})
                print("read %s %d, %s%s" % (side, no, s, ": refused" if why else ""), flush=True)
            runs[side].append(run)
    names = tuple(" + ".join(pathlib.Path(f).name for f in folders[k]) for k in ("old", "new"))
    return report(runs, refused, tried, tuple(have), names)


# --- the whole ----------------------------------------------------------------------------------------------------------------

def child_env(a):
    empty = a.work / "no-addons"
    empty.mkdir(parents=True, exist_ok=True)
    e = dict(os.environ, ZENITH_MODELS_DIR=str(a.models), ZENITH_PACK_CACHE=str(a.work / "pack-cache"), ZENITH_ADDON_DIRS=str(empty),
             ZENITH_ADDON_ONLY_ENV="1")
    if a.factorio:
        e["FACTORIO_BIN"] = str(a.factorio)
    return e


def session(a, side, no, states, secs, tree, want, out, trial=False):
    """One start of the game and the client; its figures."""
    want["sha256"] = check_tree(tree, want)
    if (out / "release.json").is_file() and (a.work / "done" / out.name).is_file():
        print("%s: there already" % out.name)
        return read_session(out, states, want, trial)  # (made before a stop)
    if out.exists():
        out.rename(out.with_name("%s-stopped-%s" % (out.name, time.strftime("%H%M%S"))))  # (a stopped one: kept, never counted)
    out.parent.mkdir(parents=True, exist_ok=True)
    cmd = [sys.executable, str(HERE), "--child", side, str(out), ",".join(states), str(secs), want["bridge"], "--", "--tree", str(tree),
           "--save", str(a.save), "--record-s=%g" % secs, "--shot-every=1000"] + (["--godot", str(a.godot)] if a.godot else [])
    # (--shot-every: one screenshot a state; saving one costs the two versions' clients differently)
    t0, text = time.time(), a.work / (out.name + ".txt")
    with open(text, "w", encoding="utf-8", errors="replace") as f:
        rc = subprocess.run(cmd, cwd=str(ROOT), env=child_env(a), stdout=f, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0)).returncode
    if rc == 75:
        print("NOT RUN: tests are locked here, or somebody plays (%s)" % text)
        raise SystemExit(75)
    if not (out / "release.json").is_file():
        tail = text.read_text(encoding="utf-8", errors="replace").strip().splitlines()[-4:]
        print("%s ended with exit code %d and without a result:\n  %s\n  (%s)" % (out.name, rc, "\n  ".join(tail), text), flush=True)
    check_tree(tree, want)
    got, bad = read_session(out, states, want, trial)
    (a.work / "done").mkdir(exist_ok=True)
    (a.work / "done" / out.name).write_text("")
    print("%s run %d (%s): %.1f minutes; %s" % (side, no, want["client"], (time.time() - t0) / 60.0, "; ".join(
        "%s %.0f fps, %d lanes with holes" % (s, x["fps"], x["all"]["lanes_with_holes"]) for s, x in got.items())), flush=True)
    return got, bad


def main(argv):
    if argv[:1] == ["--child"]:
        return child(argv[1:])
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    path = lambda v: pathlib.Path(v).resolve()
    p.add_argument("--work", type=path)
    p.add_argument("--save", type=path)
    p.add_argument("--models", type=path)
    p.add_argument("--godot", type=path)
    p.add_argument("--factorio", type=path)
    p.add_argument("--old", default=OLD)
    p.add_argument("--new", default="HEAD")
    p.add_argument("--runs", type=int, default=RUNS)
    p.add_argument("--dry-run", action="store_true")
    p.add_argument("--kept-old", type=path, nargs="+", default=[])
    p.add_argument("--kept-new", type=path, nargs="+", default=[])
    p.add_argument("--record-s", type=float, default=30.0)
    for mode in ("plan", "prepare", "trial", "report"):
        p.add_argument("--" + mode, action="store_true")
    a = p.parse_args(argv)
    try:
        import numpy  # noqa: F401
    except ImportError:
        raise Red("this Python has no numpy")
    if a.dry_run:
        if not a.kept_old or not a.kept_new:
            raise Red("--dry-run needs --kept-old and --kept-new")
        print("DRY RUN on kept recordings: no comparison, its words count for nothing")
        print("\n".join(dry_run(a.kept_old, a.kept_new)[0]))
        return 0
    if a.work is None:
        raise Red("--work is needed")
    if a.runs < RUNS:
        raise Red("--runs: at least %d (RULE)" % RUNS)
    want = {"old": facts(a.old), "new": facts(a.new)}
    for side in ("old", "new"):
        print("%s: %s = %s, client %s, bridge %s, library %s" % (side, want[side]["rev"], want[side]["commit"][:9], want[side]["client"],
                                                               want[side]["bridge"], want[side]["library"][:9]))
    import belt_truth_release as L
    for side in ("old", "new"):  # (the release test would say NOT RUN at every state)
        stale = L.stale_library(ROOT, want[side]["commit"])
        if stale:
            raise Red("%s: %s" % (want[side]["rev"], stale))
    if want["old"]["library"] == want["new"]["library"]:
        raise Red("both revisions have the same library")
    names = tuple("%s (%s)" % (want[s]["client"], want[s]["commit"][:9]) for s in ("old", "new"))
    a.work.mkdir(parents=True, exist_ok=True)
    rule, runs_dir = a.work / "RULE.txt", a.work / "runs"
    todo = order(a.runs)
    # What was begun goes on with the same revisions, rule and lengths, or not at all.
    plan = {"old": want["old"]["commit"], "new": want["new"]["commit"], "runs": a.runs, "record_s": a.record_s, "states": list(STATES), "rule": RULE,
            "tools": git(ROOT, "rev-parse", "HEAD"), "judge": judge_id()}
    kept = a.work / "plan.json"
    if kept.is_file() and json.loads(kept.read_text(encoding="utf-8")) != plan:
        raise Red("%s was begun with other revisions, tools, lengths or another rule: take a new --work folder" % a.work)
    if a.report:
        if not kept.is_file():
            raise Red("nothing was begun in %s" % a.work)

        def record(side, no, attempt, states):
            out = runs_dir / ("%s-%d.%d" % (side, no, attempt))
            if not (a.work / "done" / out.name).is_file():
                raise Red("%s isn't recorded yet: run the same command without --report" % out.name)
            return read_session(out, states, want[side])
        print("\n".join(report(*collect(todo, record), names=names)[0]))
        return 0
    for name in ("save", "models"):
        if getattr(a, name) is None:
            raise Red("--%s is needed" % name)
    for f in (a.save, a.models / "Zenith.zip") + ((a.godot,) if a.godot else ()) + ((a.factorio,) if a.factorio else ()):
        if not f.is_file():
            raise Red("not there: %s" % f)
    if git(ROOT, "status", "--porcelain", "--untracked-files=no", "--", "tools"):
        raise Red("this checkout's tools have changes: the same judge for every run")
    print("order: %s; %d states of %g s each, %s" % (" ".join(s for s, _ in todo), len(STATES), a.record_s, ", ".join(STATES)))
    print(RULE)
    if a.plan:
        print("PLAN ONLY: nothing was started")
        return 0
    where = trees(a, want)
    for side in ("old", "new"):
        want[side]["sha256"] = check_tree(where[side], want[side])
    if a.prepare:
        import belt_truth_run as R
        for side in ("old", "new"):
            R.ensure_import(R.godot_path(str(a.godot) if a.godot else ""), where[side] / "client")
            if not (where[side] / "client" / ".godot" / "imported").is_dir():
                raise Red("the import of %s made nothing" % where[side])
            check_tree(where[side], want[side])
        print("PREPARED: both checkouts are imported")
        return 0
    if a.trial:
        for side in ("old", "new"):
            out = a.work / "trial" / ("trial-" + side)
            if out.exists():
                out.rename(out.with_name("%s-before-%s" % (out.name, time.strftime("%H%M%S"))))
            (a.work / "done" / out.name).unlink(missing_ok=True)
            _, bad = session(a, side, 0, ("fresh", "level3"), 10.0, where[side], want[side], out, trial=True)
            if bad:
                raise Red("the trial of the %s version: %s" % (side, "; ".join("%s: %s" % (s, w) for s, (w, _) in bad.items())))
        print("TRIAL OK: both versions start, are recorded and judged. Its figures count for nothing.")
        return 0
    if not kept.is_file():
        rule.write_text("%s\n%s\n" % (time.strftime("%Y-%m-%d %H:%M:%S"), RULE), encoding="utf-8")
        kept.write_text(json.dumps(plan, indent=1), encoding="utf-8")
    begun, made = time.time(), []

    def record(side, no, attempt, states):
        out = runs_dir / ("%s-%d.%d" % (side, no, attempt))
        fresh = not (a.work / "done" / out.name).is_file()
        got = session(a, side, no, states, a.record_s, where[side], want[side], out)
        if fresh:
            made.append(out.name)
            left = len(todo) - todo.index((side, no)) - 1
            print("    %.0f minutes so far, about %.0f to go without further tries" % (
                (time.time() - begun) / 60.0, (time.time() - begun) / 60.0 / len(made) * left), flush=True)
        return got
    got, refused, tried = collect(todo, record)
    lines, _ = report(got, refused, tried, names=names)
    (a.work / "REPORT.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")
    (a.work / "figures.json").write_text(json.dumps({"runs": got, "refused": refused, "tried": tried}, indent=1), encoding="utf-8")
    print("\n".join(lines))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Red as e:
        print("RED: %s" % e, flush=True)
        sys.exit(1)
