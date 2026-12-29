"""The belts' release test: `python tools/belt_truth.py --release`. Red means no release.

Real Factorio and the real client in a 16:9 window, the client's default settings and camera, on the owner's bus. What is judged is
belt_full_lanes.py's one question: is there a hole in the drawing on a lane that is full in Factorio? One hole in one state is
FAIL, however many frames a second the PC drew. A state without a hole counts only if the game held its speed and enough full
lane was in view; else the test is INVALID, which is no pass either. A state in which the game or the client was too slow
(belt_truth_run.held: 59.5 UPS, 58 fps on average, 50 in every second, whatever the cap) can't pass, and its figures are no figures to compare: a hole in
it stays red, "INVALID" beside it. --fps-cap <n> caps the client (V-Sync off; under 60 it is refused); without it, a player's settings: no cap, V-Sync.

The states, in one session (one server, one client), the quick ones first:
  fresh    right after joining, standing (first: what Hold 60 does later stays for minutes)
  level3   the bridge held at rate level 3 (`/f3d-rate 3 hold`), standing; level2 and level1 the same at 2 and 1. The level is read
           about every second: one reading that isn't the asked one makes the state INVALID, whatever the belts looked like
  rejoin   after leaving and joining again
  surface  after some time on another surface
  walk     walking along the bus and back
  aged     20 minutes or more after the first join, standing

Only when named (--states after_slow):
  after_slow  after 45 s of a game slowed to 45 UPS, at 60 UPS again, at whatever level Hold 60's own steps left (it says which)

A state is stopped at the first hole that is certain (--all-numbers: recorded to its end, and the states after it too). Each
state's folder keeps the run (`belt_truth.py --judge <folder>` judges it again), a picture of the worst lane over its last
seconds, and the window as it was at that moment.

--tree <checkout>: the client and the bridge under test (default: this checkout), so today's judge can be shown an older version.
"""

import hashlib
import json
import pathlib
import re
import struct
import subprocess
import time

STATES = ("fresh", "level3", "level2", "level1", "rejoin", "surface", "walk", "aged")
EXTRA = ("after_slow",)   # not part of the test, only when named
AT, WALK, SURFACE = "-62,-26", "x:-100,-40,8", "nauvis"
HALF = (28.0, 16.0)       # tiles recorded round the character: the default camera's view of a 16:9 window
AGED_S = 1200.0
SLOW = (0.75, 45.0)       # the game's speed, and for how many seconds, in the state `after_slow`
AWAY_S = 20.0
UPS = (59.5, 60.5)        # the game's mean speed in a state that passes
WENT_MIN = 30.0           # tiles the view must have gone in the state `walk`
RATE = "package.loaded['__factorio-3d-bridge__/scripts/rate.lua']"


def defaults(a):
    """The options a release run fixes: a player's settings, nothing lowered for the test."""
    cap = getattr(a, "cap_asked", None) or 0  # (of --fps-cap)
    import belt_truth_run as R
    if 0 < cap < R.CAP_MIN:
        print("INVALID: " + R.CAP_LOW % cap)
        raise SystemExit(2)
    a.profile, a.window, a.fps_cap, a.fps_auto, a.vsync, a.camera, a.settle_mode = "shipped", "1920x1080", cap, False, "off" if cap else "on", "own", "loaded"
    a.clip_s, a.quiet_max, a.toggles, a.preset = 0, 0, [], ""
    a.surface = a.surface or SURFACE
    a.at_xy = tuple(float(v) for v in (a.at if a.at != "0,0" else AT).split(","))
    a.states = [s for s in (a.states or ",".join(STATES)).split(",") if s]
    for s in a.states:
        if s not in STATES + EXTRA:
            raise SystemExit("--states: no state %r (%s)" % (s, ", ".join(STATES + EXTRA)))


def asked_level(state):
    """The rate level a state is a test of, or None."""
    m = re.fullmatch(r"level(\d)", state)
    return int(m[1]) if m else None


def wrong_level(state, levels):
    """Why a recording isn't one of the level its state asks for, or ""; levels: the readings before, during and after it."""
    want = asked_level(state)
    if want is None or len(levels) >= 3 and all(v == want for v in levels):
        return ""
    if len(levels) < 3:
        return "the rate level wasn't read during the recording, level %d was asked" % want
    off = [v for v in levels if v != want]
    return "the bridge was at rate level %s in %d of %d readings, not at %d" % (
        ", ".join(sorted({"unknown" if v is None else str(v) for v in off})), len(off), len(levels), want)


def settle(res, state, station, before, after, u, why=None, live=False, fps=None):
    """The judge's result `res` as the state's: what the level, the walk and the game's speed make of it. station: the recording's
    entry in run.json; before, after: the levels read around it; u: its UPS; live: a hole was seen while it was recorded; fps: its frames (belt_truth_run.fps_stats), None: not looked at."""
    import belt_truth_run as R
    levels = [before] + [v for _, v in station.get("rate_levels") or []] + [after]
    res.update(state=state, level=[before, after], levels=sorted({v for v in levels if v is not None}), ups=u and [u["avg"], u["min"]], ups_exact=u and u.get("exact"), why=why)
    if fps is not None:
        slow = "; ".join(R.held(u, fps))
        res.update(fps=[fps["avg"], fps.get("worst_s")], invalid="; ".join(x for x in (res.get("invalid"), slow) if x))
        if slow and res["verdict"] == "PASS":
            res["verdict"], why = "INVALID", why or slow
            res["why"] = why
    if res["verdict"] == "INVALID" and not why:
        res["why"] = res.get("invalid")
    if live and res["verdict"] != "FAIL":
        res.update(verdict="FAIL", holes=1)  # (seen live in several frames: the kept files end too soon after it to count it again)
    off = wrong_level(state, levels)
    if off:  # (another level's belts, good or bad, say nothing about this one's)
        res.update(verdict="INVALID", why=off)
    elif res["verdict"] == "PASS":
        if state == "walk" and res["went"] < WENT_MIN:
            res["verdict"], res["why"] = "NOT RUN", "the character went only %.1f tiles" % res["went"]
        elif why:
            res["verdict"] = "INVALID"
        elif not u or not UPS[0] <= u["avg"] <= UPS[1]:
            res["verdict"], res["why"] = "INVALID", "the game ran at %s UPS" % (u and "%.1f" % u["avg"])
    return res


def best_shot(judge, out):
    """The screenshot at whose moment the largest hole was open, and what it shows (a person looks there): ([path], text)."""
    shots, ticks = [], {}
    try:
        with open(out / "client_draw.jsonl", encoding="utf-8") as f:
            for line in f:
                head = line[:400]
                if '"shot"' in head and '"k"' not in head:
                    d = json.loads(line)
                    shots.append((int(d["f"]), d["shot"]))
                else:
                    m, t = re.search(r'"f":(\d+)', line), re.search(r'"t":([\d.]+)', line)
                    if m and t:
                        ticks[int(m[1])] = float(t[1])
    except (OSError, ValueError, KeyError):
        pass
    best = None
    for f, path in shots:
        t = ticks.get(f) or ticks.get(f - 1)
        for h in judge.holes if t else ():
            if h["t0"] <= t <= h["t1"] and (best is None or h["most"] > best[0]):
                best = (h["most"], out / "shots" / pathlib.Path(path).name, h)
    if best is None:
        return [str(p) for p in sorted((out / "shots").glob("*.png"))[-1:]], ""
    kind = judge.kinds[best[2]["lane"]].most_common(1)
    x, y = judge.lanes.world(best[2]["am"])
    return [str(best[1])], "%s, %.1f tiles at (%.1f, %.1f)" % (kind[0][0] if kind else "a lane", best[0], x, y)


def hold_steps(folder):
    """Hold 60's steps as the client said them: [(seconds, step, text)]."""
    try:
        text = (pathlib.Path(folder) / "godot.log").read_text(encoding="utf-8", errors="replace")
    except OSError:
        return []
    return [(float(m[1]), int(m[2]), m[0][:160]) for m in re.finditer(r"\[governor\] ([\d.]+) s: step \d+ -> (\d+) of.*", text)]


class Release:
    def __init__(self, run, a, base, judge_mod):
        self.r, self.a, self.base, self.F = run, a, pathlib.Path(base), judge_mod
        self.joined, self.held = time.time(), False
        run.level_lua = "%s and %s.level()" % (RATE, RATE)

    def level(self):
        said = self.r.rc("/sc __factorio-3d-bridge__ rcon.print('level '..tostring(%s and %s.level()))" % (RATE, RATE))
        m = re.search(r"level (\d+)", said or "")
        return int(m[1]) if m else None

    def ready(self, state):
        """Brings the session into the state; the reason when that didn't work."""
        r, a = self.r, self.a
        if self.held:
            r.rc("/f3d-rate free")
            self.held = False
            time.sleep(5.0)
        want = asked_level(state)
        if want is not None:
            r.rc("/f3d-rate %d hold" % want)
            self.held = True
            time.sleep(5.0)
            lv = self.level()
            if lv != want:
                return "the bridge is at level %s, not %d" % (lv, want)
        elif state == "after_slow":
            speed, secs = SLOW
            r.teleport(a.at_xy)
            time.sleep(12.0)
            r.rc("/sc game.speed=%g" % speed)
            time.sleep(secs)
            r.rc("/sc game.speed=1")
            time.sleep(4.0)
        elif state == "rejoin":
            r.rejoin()
        elif state == "surface":
            other = (r.rc("/sc local o for _,s in pairs(game.surfaces) do if s.name~=%s and s.platform==nil then o=s.name end end "
                          "if not o then o='zenith-release-test' game.create_surface(o,{width=64,height=64}) end rcon.print('surface:'..o)"
                          % json.dumps(a.surface)) or "").strip()
            name = other.rpartition("surface:")[2].splitlines()[0]
            here, a.surface = a.surface, name
            r.teleport((0.0, 0.0))
            a.surface = here
            r.say("on surface %r for %.0f s" % (name, AWAY_S))
            time.sleep(AWAY_S)
        elif state == "aged":
            left = a.aged_s - (time.time() - self.joined)
            if left > 0:
                r.say("waiting %.0f s more, until %.0f minutes after the join" % (left, a.aged_s / 60.0))
                r.teleport(a.at_xy)
                time.sleep(left)
        return None

    def speed(self, secs=3.0):
        """The game's UPS now."""
        k0, t0 = self.r.game_tick(), time.time()
        time.sleep(secs)
        return (self.r.game_tick() - k0) / (time.time() - t0)

    def one(self, k, state):
        """One state recorded and judged; its result. What goes wrong with the test itself is NOT RUN, never a red of the belts."""
        try:
            ups = self.speed()
            if ups < 30.0:
                raise SystemExit("the game stands still (%.1f UPS)" % ups)
            return self._one(k, state)
        except (SystemExit, OSError, ValueError, KeyError) as e:
            res = {"state": state, "verdict": "NOT RUN", "why": str(e), "frames": 0, "full_tiles": 0.0, "holes": 0, "lanes": [], "level": [], "ups": None}
            self.r.say("%s: NOT RUN, %s" % (state, e))
            return res

    def _one(self, k, state):
        import belt_truth_fixture as fixture
        r, a, out = self.r, self.a, self.base / state
        why = self.ready(state)
        r.begin_pass(out, state, r.client_args)
        x, y = a.at_xy
        a.walk_v, a.walk, a.walk_follow_radius = None, "", None
        a.rect_xy = (x - HALF[0], y - HALF[1], x + HALF[0], y + HALF[1])
        if state == "walk":
            a.walk = WALK
            a.walk_v = fixture.parse_walk(WALK)
            a.rect_xy = (a.walk_v[1] - 2.0, y - HALF[1], a.walk_v[2] + 2.0, y + HALF[1])
            a.walk_follow_radius = HALF[1]
        r.info["rects"] = {"save": list(a.rect_xy)}
        a.record_s = a.record_s or 30.0
        lv0 = self.level()
        r.station("save", k == 0, again=k > 0)
        lv1 = self.level()
        (out / "run.json").write_text(json.dumps(r.info, indent=1))
        judge = self.F.judge_run(out, rect=a.rect_xy)
        res = judge.result()
        station = (r.info.get("stations") or {}).get("save") or {}
        import belt_truth_run as R
        u = R.ups_stats(station.get("ups_samples") or [])
        live = bool(r.info.get("stopped_at"))
        fps = R.fps_stats(judge.clocks, a.fps_cap)
        settle(res, state, station, lv0, lv1, u, why, live, fps or {"avg": 0.0, "worst_s": 0, "worst_at": 0, "target_ms": 1000.0 / (a.fps_cap or 60), "slow_pct": 100.0})
        res.update(stopped=live, minutes=round((time.time() - self.joined) / 60.0, 1))
        if res["lanes"]:
            p = self.F.picture(judge, res["lanes"][0]["lane"], out / "worst_lane.png")
            res["picture"] = str(p) if p else None
        res["window"], res["window_shows"] = best_shot(judge, out)
        (out / "judged.json").write_text(json.dumps(res, indent=1, default=str))
        for line in self.F.text(res, state):
            r.say(line)
        r.say("  level %s, UPS %s, fps %.1f (worst second %s), %.1f minutes after the join%s; picture: %s; window: %s" % (
            "/".join(str(v) for v in res["levels"]) or "?", "%.1f (lowest %.1f)" % (u["avg"], u["min"]) if u else "?", res["fps"][0], res["fps"][1], res["minutes"],
            "; stopped at the first certain hole" if res["stopped"] else "", res.get("picture"), "".join(res["window"]) + (
                " (%s)" % res["window_shows"] if res["window_shows"] else "")))
        return res


def verdict(results, asked):
    """FAIL if any state failed; PASS only if every state asked for passed; INVALID otherwise."""
    if any(r["verdict"] == "FAIL" for r in results):
        return "FAIL"
    if len(results) == len(asked) and all(r["verdict"] == "PASS" for r in results):
        return "PASS"
    return "INVALID"


def other_reds(results, base):
    """What belt_truth's older gates say of the same recordings, for reading only: not judged until it is clear which of them are
    errors of their measurement (docs/leads/belts.md)."""
    import belt_truth_run as R
    print("Not judged, the older gates on the same recordings:")
    for x in results:
        try:
            for r in R.analyze(base / x["state"], quiet=True)["rows"]:
                print("  %s: %s backward steps, %s %% of moving items drawn frozen, %s %% shown but not there, %s rewrites of untouched lanes" % (
                    x["state"], r.get("backward"), r.get("frozen_pct") and round(r["frozen_pct"], 1), r.get("phantom_pct") and round(r["phantom_pct"], 2),
                    r.get("untouched_rewrites")))
        except (OSError, ValueError, KeyError, SystemExit) as e:
            print("  %s: not analysed (%s)" % (x["state"], e))


LIBRARY = "client/native/bin/belt_sim.windows.template_release.x86_64.dll"


def library_facts(tree):
    """Which belt library the client in `tree` loads: its SHA-256, when it was linked (its PE header; UTC) and written, its size, and whether
    it is the committed one. A client's log only says that one was loaded. None: there is none."""
    p = pathlib.Path(tree) / LIBRARY
    if not p.is_file():
        return None
    data = p.read_bytes()
    linked = None
    if data[:2] == b"MZ" and len(data) >= 64:
        at = struct.unpack_from("<I", data, 60)[0]
        if data[at:at + 4] == b"PE\0\0" and at + 12 <= len(data):
            linked = struct.unpack_from("<I", data, at + 8)[0]
    utc = lambda t: time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime(t))
    q = subprocess.run(["git", "-C", str(tree), "status", "--porcelain", "--", LIBRARY], capture_output=True, text=True,
                       creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    return {"file": LIBRARY, "sha256": hashlib.sha256(data).hexdigest(), "linked": utc(linked) if linked else None, "written": utc(p.stat().st_mtime),
            "bytes": len(data), "committed": q.returncode == 0 and not q.stdout.strip()}


def library_text(before, after):
    """The report's line on it; `after`: the same once the run is over."""
    if before is None:
        return "belt library: none"
    line = "belt library: sha256 %s, linked %s UTC, %s" % (before["sha256"][:16], before["linked"] or "?",
                                                           "the committed one" if before["committed"] else "built here, not committed")
    return line + ("" if after and after["sha256"] == before["sha256"] else "; ANOTHER ONE LAY THERE WHEN THE RUN ENDED")


def stale_library(tree, rev="HEAD"):
    """Why the belt library in `tree` isn't what its C++ sources say, or "": a merge can bring the sources alone, and the client then
    runs an older library without a word. Its last commit must have every commit of the sources behind it, and no unsaved edit be newer."""
    lib, src = LIBRARY, "client/native/belt_sim/src"

    def git(*args):
        p = subprocess.run(["git", "-C", str(tree), *args], capture_output=True, text=True, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        return p.stdout.rstrip()
    if rev == "HEAD":
        built = pathlib.Path(tree) / lib
        when = built.stat().st_mtime if built.is_file() else 0.0
        edits = [f for f in (pathlib.Path(tree) / line[3:] for line in git("status", "--porcelain", "-uall", "--", src).splitlines()) if f.is_file()]
        if any(f.stat().st_mtime > when for f in edits):
            return "the belt library is older than unsaved edits of its sources: build it (client/native/belt_sim/build.bat)"
        if git("status", "--porcelain", "--", lib):
            return ""  # (built here and not committed: newer than the committed sources by whoever built it)
    made = git("log", "-1", "--format=%H", rev, "--", lib)
    late = git("log", "--format=%h", "%s..%s" % (made, rev), "--", src).split() if made else []
    return "the belt library (%s) is older than its sources (%s): build it (client/native/belt_sim/build.bat)" % (made[:9], ", ".join(late[:4])) if late else ""


def main(a, base):
    import belt_full_lanes as F
    import belt_truth_run as R
    base = pathlib.Path(base)
    if not (R.ROOT / "server" / "server-settings.json").is_file():
        # (without them Factorio pauses while nobody plays: the client joins a game that stands still)
        raise SystemExit("NOT RUN: this checkout has no server/server-settings.json")
    stale = stale_library(a.tree or R.ROOT)
    if stale:
        raise SystemExit("NOT RUN: " + stale)
    library = library_facts(a.tree or R.ROOT)
    lock = R.WindowLock(owner=a.lock_id or R.BRANCH, wait=a.lock_wait)
    r = R.Run(a, base / "start", list(a.client_arg), a.bridge, "start")
    r.shared, results = True, []
    r.live_judge = None if a.all_numbers else F.Watch
    lock.acquire()
    try:
        r.start()
        rel = Release(r, a, base, F)
        for k, state in enumerate(a.states):
            results.append(rel.one(k, state))
            if results[-1]["verdict"] == "FAIL" and not a.all_numbers or r.client.poll() is not None:
                break
    except SystemExit as e:  # (the server or the client didn't come up)
        r.say("NOT RUN: %s" % e)
    finally:
        r.stop()
        lock.release()
    word = verdict(results, a.states)
    steps = hold_steps(base / "start")
    not_run = [s for s in a.states if s not in [x["state"] for x in results]]
    library_then = library_facts(a.tree or R.ROOT)
    (base / "release.json").write_text(json.dumps({"verdict": word, "states": results, "not_run": not_run, "tree": str(a.tree or R.ROOT),
                                                   "profile": r.info.get("profile"), "hold60": steps, "library": library,
                                                   "library_at_end": library_then}, indent=1, default=str))
    print("\n" + "=" * 100)
    print("belts, release test: %s" % (a.tree or R.ROOT))
    print(library_text(library, library_then))
    for x in results:
        for line in F.text(x, x["state"]):
            print(line)
    for x in results:
        if x.get("why"):
            print("%s: %s" % (x["state"], x["why"]))
    if not_run:
        print("NOT RUN: %s (the first hole ends the test)" % ", ".join(not_run))
    if a.all_numbers:
        other_reds(results, base)
    print("Hold 60: %s" % ("; ".join("%.0f s step %d" % s[:2] for s in steps) or "no step"))
    print("RESULT: %s" % word)
    return {"PASS": 0, "FAIL": 1}.get(word, 2)
