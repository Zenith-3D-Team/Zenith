"""tools/bench/bridge_load.py without Factorio: the player profiles and their checks, the seeded schedule and
start spots, the ramp, the summary maths (percentiles, UPS, datagram loss, the knee), /f3d-status read back
(the other clients' lines too), the map's blocks and the square `sub`, the plan of a dry run, and a short smoke
run of 2 players against tools/mock_server.py with every message both ways checked by tools/protocol.py."""
import contextlib
import io
import json
import os
import pathlib
import random
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

TOOLS = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS))
sys.path.insert(0, str(TOOLS / "bench"))
import bridge_load as bl  # noqa: E402
import mock_server  # noqa: E402

failures = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + (f": {detail}" if detail and not ok else ""), flush=True)
    if not ok:
        failures.append(name)


# The real runs against the mock take their time in real seconds, mostly waiting: they run side by side, each in a process of
# its own with the mock in another, started here and read where they are checked. One for every two cores at most: four at
# once on GitHub's two cores left the mock too little to keep its 60 ticks a second, which the smoke run checks.
RUN = "import json, random, sys, bridge_load as bl; random.seed(0); bl.run(bl.parse_args(sys.argv[1:]))"


RUNNERS = ThreadPoolExecutor(max_workers=max(1, (os.cpu_count() or 1) // 2))


class MockRun:
    def __init__(self, *argv):
        self.dir = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        self.out = pathlib.Path(self.dir.name)
        cmd = [sys.executable, "-c", RUN, "--mock", *argv, "--warmup", "0", "--join-gap", "0.5", "--check", "--out", self.dir.name]
        self.run = RUNNERS.submit(subprocess.run, cmd, cwd=TOOLS / "bench", stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                                  errors="replace", timeout=300)

    def summary(self):
        done = self.run.result()
        if done.returncode != 0:
            raise SystemExit(f"bridge_load.py {' '.join(done.args[3:])} ended with {done.returncode}:\n{done.stdout[-3000:]}")
        return json.loads((self.out / "summary.json").read_text(encoding="utf-8"))


def refused_profile(raw):
    try:
        bl.check_profile(raw, "t")
    except ValueError as e:
        return str(e)
    return None


def refused_args(argv):
    try:
        with contextlib.redirect_stderr(io.StringIO()):
            bl.parse_args(argv)
    except SystemExit:
        return True
    return False


def _try(fn):
    try:
        fn()
    except ValueError as e:
        return str(e)
    return ""


RELAY_RUNS = (("mux", ["--mock-arg=--mux"], [], True), ("--no-mux", ["--mock-arg=--mux"], ["--relay-arg=--no-mux"], False))
smoke = MockRun("--players", "1,2", "--step-seconds", "5")
smoke_ups = MockRun("--players", "1", "--step-seconds", "13", "--report-ups")
relay_smoke = {label: MockRun("--relay", *mock_args, *relay_args, "--players", "1,2", "--step-seconds", "5")
               for label, mock_args, relay_args, _muxed in RELAY_RUNS}

# --- profiles ------------------------------------------------------------------------------------
for name in ("average", "idle", "heavy"):
    try:
        p = bl.load_profile(name)
        check(f"profile {name} loads", p["name"] == name and p["activities"])
    except ValueError as e:
        check(f"profile {name} loads", False, str(e))
avg = bl.load_profile("average")
check("average: the client's rates (hello 1 s, focus 0.25 s, walk 0.15 s, view 4, minimap 4 s)",
      avg["hello_every_s"] == 1.0 and avg["focus"]["every_s"] == 0.25 and avg["activities"]["walk"]["repeat_s"] == 0.15
      and avg["view_radius"] == 4 and avg["minimap"]["every_s"] == 4.0)
check("average: every activity and action the brief names", set(avg["activities"]) == set(bl.ACTIVITIES)
      and set(avg["actions"]) == set(bl.ACTIONS))
check("idle sends no actions", bl.load_profile("idle")["actions"] == {})
base = {"activities": {"walk": {"weight": 1, "seconds": [1, 2]}}}
check("a minimal profile gets the defaults", bl.check_profile(json.loads(json.dumps(base)))["activities"]["walk"]["speed"] == 8.9)
for what, raw in [
    ("no activities", {"activities": {}}),
    ("an unknown activity", {"activities": {"fly": {"weight": 1, "seconds": [1, 2]}}}),
    ("seconds backwards", {"activities": {"walk": {"weight": 1, "seconds": [5, 2]}}}),
    ("no weight", {"activities": {"walk": {"seconds": [1, 2]}}}),
    ("an unknown action", {**base, "actions": {"dance": {"every_s": 1}}}),
    ("an action without a rate", {**base, "actions": {"chat": {}}}),
    ("during an unknown activity", {**base, "actions": {"chat": {"every_s": 5, "during": ["fly"]}}}),
    ("a view radius past 50", {**base, "view_radius": 60}),
]:
    check(f"refused: {what}", refused_profile(json.loads(json.dumps(raw))) is not None)
check("an unknown profile name lists the known ones", "average" in _try(lambda: bl.load_profile("nope")))


# --- the seeded schedule -------------------------------------------------------------------------
a1 = bl.segments(avg, bl.player_rng(7, 0), 600)
a2 = bl.segments(avg, bl.player_rng(7, 0), 600)
b1 = bl.segments(avg, bl.player_rng(7, 1), 600)
c1 = bl.segments(avg, bl.player_rng(8, 0), 600)
check("the same seed and player give the same schedule", a1 == a2)
check("another player or seed another one", a1 != b1 and a1 != c1)
check("segments follow on and cover the time", all(abs(s[0] + s[1] - n[0]) < 0.01 for s, n in zip(a1, a1[1:]))
      and a1[0][0] == 0 and a1[-1][0] + a1[-1][1] >= 600)
check("each segment's length within its activity's span",
      all(avg["activities"][a]["seconds"][0] - 0.001 <= d <= avg["activities"][a]["seconds"][1] + 0.001 for _, d, a in a1))
long = bl.segments(avg, bl.player_rng(3, 0), 200000)
total = sum(avg["activities"][a]["weight"] for a in avg["activities"])
picks = {a: sum(1 for s in long if s[2] == a) / len(long) for a in avg["activities"]}
check("activities picked by their weights", all(abs(picks[a] - avg["activities"][a]["weight"] / total) < 0.02 for a in picks), picks)
spots = bl.home_spots(5, 8, 96, (10.0, -4.0))
check("start spots: the first at the origin, the rest within the spread, repeatable",
      spots[0] == (10.0, -4.0) and len(spots) == 8 and all(((x - 10) ** 2 + (y + 4) ** 2) ** 0.5 <= 96.1 for x, y in spots)
      and spots == bl.home_spots(5, 8, 96, (10.0, -4.0)) and len(set(spots)) == 8)

# --- arguments -----------------------------------------------------------------------------------
check("--players 1,2,4,8", bl.ramp("1,2,4,8") == [1, 2, 4, 8])
check("--players must rise", refused_args(["--mock", "--players", "4,2"]) and refused_args(["--mock", "--players", "0,1"]))
check("--port and --mock together refused", refused_args(["--mock", "--port", "34200"]))
check("an unknown profile refused", refused_args(["--mock", "--profile", "nope"]))
with tempfile.TemporaryDirectory() as tmp:
    a = bl.parse_args(["--players", "1,2,4,8,9", "--save", __file__, "--out", tmp, "--binary"])
    plan = bl.plan_text(a, bl.FactorioServer(a, tmp))
    check("dry-run plan: the server's command on scratch ports, the lock, the ramp past the limit",
          "36500" in plan and "36502" in plan and ("run-server.ps1" in plan or "run-headless.sh" in plan)
          and "server.lock" in plan and "past the bridge's 8" in plan and "binary" in plan, plan)
    with contextlib.redirect_stdout(io.StringIO()) as out:
        bl.run(bl.parse_args(["--players", "1,2", "--save", __file__, "--out", tmp + "/dry", "--dry-run"]))
    check("--dry-run starts nothing and writes nothing", not pathlib.Path(tmp, "dry").exists() and "step 2 players" in out.getvalue())

# --- the maths -----------------------------------------------------------------------------------
vals = list(range(1, 101))
check("percentiles (nearest rank)", bl.percentile(vals, 50) == 50 and bl.percentile(vals, 99) == 99
      and bl.percentile(vals, 100) == 100 and bl.percentile([], 50) is None and bl.percentile([7], 99) == 7)
ls = bl.lat_stats([10, 20, 30, 40, 1000])
check("latency stats", ls == {"n": 5, "p50": 30, "p95": 1000, "p99": 1000, "max": 1000}, ls)
ups = bl.ups_of([(0.0, 0), (2.0, 120), (4.0, 220), (6.0, 340)])
check("UPS from tick polls", ups == {"median": 60.0, "p10": 50.0, "min": 50.0, "mean": 56.7, "low5": 56.7, "n": 3,
                               "series": [60.0, 50.0, 60.0]}, ups)
check("UPS needs two polls", bl.ups_of([(0.0, 10)]) is None)
check("datagrams no player got (one count across clients)", bl.datagram_loss([5, 6, 8, 9, 6, 12]) == (5, 3)
      and bl.datagram_loss([]) == (0, 0))


def step(n, ups_med, **p99):
    return {"players": n, "server": {"ups": {"median": ups_med}}, "latency": {k: {"p99": v} for k, v in p99.items()}}


steps = [step(1, 60.0, hinfo=20), step(2, 59.6, hinfo=40), step(4, 59.0, sub=300), step(8, 52.0, open=900)]
check("the knee: the first step under the UPS floor", bl.find_knee(steps) == {"players": 8, "why": "UPS 52.0 < 59; open p99 900 ms > 500"})
check("the knee: a latency p99 alone", bl.find_knee([step(1, 60, hinfo=20), step(2, 60, sub=700)])["players"] == 2)
check("no knee when every step held", bl.find_knee(steps[:3]) is None)
check("a looser floor moves the knee", bl.find_knee(steps, ups_floor=50, p99_ms=1000) is None)

status = "\n".join([
    "[Zenith] another client on port 50001, its character at 12.5, -3.0 on nauvis; last seen 5 ticks ago; 81 chunks "
    "subscribed, 12 queued, 340 messages waiting, rate level 1",
    "[Zenith] another client on port 50002, its character at none yet",
    "[Zenith] client on port 50000, last seen 2 ticks ago; 81 chunks subscribed, 3 queued, 17 messages waiting",
    "[Zenith] slowed down to rate level 2 (the client's `rate`)",
    "[Zenith] character at 0.5, 0.5 on nauvis",
    "[Zenith] work budget 300 units a tick; queues: chunks 15, map 2, answers 0",
    "[Zenith] world: Duration: 0.5123ms per tick",
    "[Zenith] pkt:hinfo: Duration: 0.0100ms per tick",
    "[Zenith] belt-sim: Duration: 1.25ms per tick",
])
ps = bl.parse_status(status)
check("/f3d-status: the first client with its rate level", ps["clients"][50000] == {"seen": 2, "subs": 81, "queued": 3, "waiting": 17, "rate": 2}, ps)
check("/f3d-status: another client's own load (session.lua's new line)", ps["clients"][50001] == {"seen": 5, "subs": 81, "queued": 12,
      "waiting": 340, "rate": 1} and 50002 not in ps["clients"], ps)
check("/f3d-status: budget and queues", ps["budget"] == 300 and ps["queues"] == {"chunks": 15, "map": 2, "answers": 0}, ps)
check("/f3d-status: module times", ps["modules"] == {"world": 0.5123, "pkt:hinfo": 0.01, "belt-sim": 1.25}, ps)
srv = bl.server_step([(0, 0), (2, 120)], [ps, bl.parse_status(status.replace("12 queued", "40 queued"))])
check("a step's server side: maxima per client, the bridge's time, the top modules",
      srv["clients"][50001]["queued_max"] == 40 and srv["clients"][50000]["rate_max"] == 2 and srv["bridge_ms"] == 1.772
      and list(srv["modules_top"])[0] == "belt-sim" and srv["ups"]["median"] == 60.0 and srv["queues_max"]["chunks"] == 15, srv)

# --- what the players send -------------------------------------------------------------------------
blocks = bl.map_blocks((0.0, 0.0), 64, 32)
cells = {(x, y) for b in blocks for x in range(b[0], b[2] + 1) for y in range(b[1], b[3] + 1)}
check("the map's area in 32x32 blocks, nearest first, each chunk once",
      len(blocks) == 4 and len(cells) == 64 * 64 and all(b[2] - b[0] < 32 and b[3] - b[1] < 32 for b in blocks))
odd = bl.map_blocks((100.0, 100.0), 40, 32)
check("a ragged edge's block is cut to the area", sum((b[2] - b[0] + 1) * (b[3] - b[1] + 1) for b in odd) == 40 * 40)


class Recorder(bl.Player):
    def __init__(self):
        super().__init__(0, ("127.0.0.1", 9), avg, 1, check=True)
        self.out = []

    def send(self, msg, now):
        self.out.append(msg)
        super().send(msg, now)


rec = Recorder()
rec.welcomed, rec.pos, rec.started = 0.0, (40.0, -70.0), 0.0
rec._subscribe(0.0)
sub = rec.out[-1]
got = set(mock_server.square_chunks(sub))
check("the square sub as the mock (and world.lua) read it: the view's (2r+1)^2 chunks round the character",
      len(got) == 81 and (1, -3) in got and (5, 1) in got and (-3, -7) in got and got == rec.subs, sub)
rec._focus(0.0)
check("focus as the client sends it (fixed position, r, vr, ir)", rec.out[-1] == {"t": "focus", "x": 10240, "y": -17920, "r": 96, "vr": 40, "ir": 48})
rec.hello(0.0)
check("hello with the profile's fields", {"z", "b", "bs", "dq", "dc", "rb"} <= set(rec.out[-1]) and rec.out[-1]["sid"] == "load-1-0")
rec.units = {7: (3, 40 * 256, -66 * 256)}
rec.protos = {3: ("assembling-machine-1", "assembling-machine")}
rec._window(1.0, avg["activities"]["window"])
check("a window opens the machine in reach", rec.out[-1] == {"t": "open", "u": 7, "p": 3, "x": 10240, "y": -16896}, rec.out[-1])
rec.on_gui({"t": "gui", "u": 7}, 1.05)
check("open -> gui latency", rec.stats.lat["open"] and abs(rec.stats.lat["open"][0] - 50) < 1)
rec.reliable(1, 0.0)
rec.reliable(4, 0.0)
rec._nack(0.1)
check("a gap in r is NACKed", rec.out[-1] == {"t": "nack", "r": [2, 3]} and rec.stats.nacks == 1)
rec.reliable(2, 0.2)
rec._nack(3.0)
check("a resent r counts as recovered, one never resent as lost", rec.stats.recovered == 1 and rec.stats.lost_reliable == 1)
check("everything sent is a valid client message (tools/protocol.py)", not rec.stats.problems, rec.stats.problems)
rec.close()

# --- --report-ups: the governor's client side --------------------------------------------------------
def fed(rate_ticks_per_s, seconds, stall=None):
    """[seconds, tick] samples fed every 0.1 s as the player does (kept every 0.25 s); stall = (from, to) seconds."""
    samples, tick, t = [], 0.0, 0.0
    while t <= seconds + 1e-9:
        if not (stall and stall[0] <= t < stall[1]):
            tick += rate_ticks_per_s * 0.1
        bl.ups_feed(samples, t, int(tick))
        t += 0.1
    return samples, t - 0.1


sm, tn = fed(60, 12)
check("UPS: a steady 60 reads 60 over 3 s and over 10 s, and the samples are trimmed to the long window",
      abs(bl.ups_measure(sm, tn, 3.0) - 60) < 1.5 and abs(bl.ups_measure(sm, tn, 10.0) - 60) < 1.0 and sm[0][0] >= tn - 10.5, (sm[0], tn))
sm, tn = fed(30, 12)
check("UPS: a game at 30 reads 30", abs(bl.ups_measure(sm, tn, 3.0) - 30) < 1.5 and abs(bl.ups_measure(sm, tn, 10.0) - 30) < 1.0)
sm, tn = fed(60, 12, stall=(10.0, 11.0))
check("UPS: a 1 s stall (a pause or save) in the window reads 0, the long window too", bl.ups_measure(sm, tn, 3.0) == 0.0
      and bl.ups_measure(sm, tn, 10.0) == 0.0)
sm, tn = fed(60, 12, stall=(3.0, 3.3))
check("UPS: a 0.3 s hiccup is not a stall (one gap under 0.6 s)", bl.ups_measure(sm, tn, 10.0) > 50, bl.ups_measure(sm, tn, 10.0))
sm, tn = fed(60, 2.0)
check("UPS: too few samples (2 s) read 0 for both windows", bl.ups_measure(sm, tn, 3.0) == 0.0 and bl.ups_measure(sm, tn, 10.0) == 0.0)
sm, tn = fed(60, 5.0)
check("UPS: 5 s of samples give the 3 s window but not the 10 s one", bl.ups_measure(sm, tn, 3.0) > 55 and bl.ups_measure(sm, tn, 10.0) == 0.0)
check("UPS: no samples read 0", bl.ups_measure([], 1.0, 3.0) == 0.0)


class UpsRec(bl.Player):
    def __init__(self, **kw):
        super().__init__(0, ("127.0.0.1", 9), avg, 1, check=True, **kw)
        self.out = []

    def send(self, msg, now):
        self.out.append(msg)
        super().send(msg, now)


off = UpsRec()
off.welcomed, off.pos, off.started = 0.0, (0.0, 0.0), 0.0
off.on_ready({"t": "ready"}, 0.0)
for i in range(300):
    off.handle({"t": "me", "k": i * 6, "x": 0, "y": 0}, 0, i * 0.1)
    off.act(i * 0.1)
check("without --report-ups nothing ups is sent and no samples are kept", not any(m["t"] == "ups" for m in off.out) and not off.ups_samples)
off.close()

ur = UpsRec(report_ups=True)
ur.welcomed, ur.pos, ur.started = 0.0, (0.0, 0.0), 0.0
ur.newest_k = 0
ur.act(0.0)
check("--report-ups: nothing is sent before the world is ready", not any(m["t"] == "ups" for m in ur.out))
ur.on_ready({"t": "ready"}, 0.0)
for i in range(1, 160):  # 16 s of 60 UPS, 0.1 s a pump
    now = i * 0.1
    ur.newest_k = int(now * 60)  # (as handle() sets it from a message's k; no invalid fake messages for --check)
    ur.act(now)
reps = [m for m in ur.out if m["t"] == "ups"]
check("--report-ups: one report a second once ready (15 in 16 s)", 14 <= len(reps) <= 16, len(reps))
check("--report-ups: the shape is exactly t, u, ul, ld 0, h 1, whole numbers", all(set(m) == {"t", "u", "ul", "ld", "h"}
      and m["ld"] == 0 and m["h"] == 1 and isinstance(m["u"], int) and isinstance(m["ul"], int) for m in reps), reps[:2])
check("--report-ups: u is 0 until a 3 s window exists, ul 0 until 10 s, then about 600", reps[0]["u"] == 0 and reps[0]["ul"] == 0
      and reps[1]["u"] == 0 and 590 <= reps[-1]["u"] <= 610 and 590 <= reps[-1]["ul"] <= 610, [(m["u"], m["ul"]) for m in reps])
check("--report-ups: reports counted in the stats, and --check does not flag the unknown type", ur.stats.sent.get("ups") == len(reps)
      and not ur.stats.problems, ur.stats.problems)
ur.close()
nh = UpsRec(report_ups=True, report_hold=0)
nh.welcomed, nh.pos, nh.started = 0.0, (0.0, 0.0), 0.0
nh.on_ready({"t": "ready"}, 0.0)
nh.handle({"t": "me", "k": 1, "x": 0, "y": 0}, 0, 0.0)
nh.act(1.5)
check("--report-hold 0 sends h 0", [m["h"] for m in nh.out if m["t"] == "ups"] == [0], nh.out[-1])
nh.close()
a_off, a_on = bl.parse_args(["--mock"]), bl.parse_args(["--mock", "--report-ups", "--report-hold", "0"])
check("--report-ups and --report-hold parse (default off, hold 1)", not a_off.report_ups and a_off.report_hold == 1
      and a_on.report_ups and a_on.report_hold == 0)

GOV_LINE = "[Zenith] governor: pressure 3 of 9 (level 3, entity 0, items 0, updates 0); lowest 41.2 UPS of 4 reports; held 2 raised 5 lowered 1"
g = bl.parse_status("[Zenith] work budget 300 units a tick; queues: chunks 15\n" + GOV_LINE + "\n").get("gov")
check("/f3d-status: the governor line (the contract's example)", g == {"p": 3, "p_max": 9, "level": 3, "entity": 0, "items": 0,
      "updates": 0, "lowest": 41.2, "reports": 4, "held": 2, "raised": 5, "lowered": 1}, g)
check("/f3d-status: no governor line, no gov", "gov" not in bl.parse_status(status))


def gov_status(p, lowest, raised, lowered):
    return bl.parse_status(GOV_LINE.replace("pressure 3", f"pressure {p}").replace("lowest 41.2", f"lowest {lowest}")
                           .replace("raised 5 lowered 1", f"raised {raised} lowered {lowered}"))


gs = bl.server_step([(0, 0), (2, 120)], [gov_status(1, 50.0, 1, 0), gov_status(3, 41.2, 3, 0), gov_status(2, 44.0, 3, 1), gov_status(5, 58.0, 4, 1)])
check("a step's governor figures: pressure min / median / max / last, running raised and lowered, the lowest UPS",
      gs["gov"] == {"p_min": 1, "p_median": 2, "p_max": 5, "p_last": 5, "raised": 4, "lowered": 1, "lowest_min": 41.2,
                    "p_series": [1, 3, 2, 5]}, gs.get("gov"))
check("a step without the line has no gov", "gov" not in bl.server_step([(0, 0), (2, 120)], [ps]))


def fake_step(n, with_gov):
    pl = {"player": 0, "welcomed": True, "kb_in_s": 1, "pkts_in_s": 1, "b_out_s": 1, "pkts_out_s": 1, "types_in": {},
          "ups_from_k": 60.0, "nacks": 0, "recovered": 0, "lost_reliable": 0, "refusals": 0, "errors": 0, "timeouts": {},
          "longest_quiet_s": 0, "me_age_s": 0.1, "problems": [], **({"gv_last": [3, 9, 3, 0, 0, 0]} if with_gov else {})}
    return bl.step_summary(n, [pl], {k: [] for k in bl.LATENCY_KINDS}, [], gs if with_gov else {}, 10.0)


def fake_summary(steps):
    return {"profile": "average", "wire": "JSON", "target": "mock", "seed": 1, "step_seconds": 10, "warmup": 1, "knee": None, "steps": steps}


md_gov = bl.markdown(fake_summary([fake_step(1, True), fake_step(2, False)]))
md_plain = bl.markdown(fake_summary([fake_step(1, False)]))
check("the markdown has the gov column only when a step has the governor", "gov p (med / last)" in md_gov and "gov p (med / last)" not in md_plain)
check("the gov column's cell and the per-step governor and gv lines", "| 2 / 5 |" in md_gov and "- governor: pressure 1 to 5" in md_gov
      and "player 0 [3, 9, 3, 0, 0, 0]" in md_gov and "- governor" not in md_plain, md_gov)
rows = md_gov.splitlines()
head = next(x for x in rows if x.startswith("| players"))
check("the table with the gov column keeps one shape (header, separator and rows have the same columns)",
      all(x.count("|") == head.count("|") for x in rows if x.startswith("| 1 |") or x.startswith("| 2 |") or x.startswith("|---")))
gvr = UpsRec()
gvr.on_wb({"t": "wb", "b": 300}, 0.0)
check("wb without gv leaves gv_last unset and out of the report", gvr.gv_last is None and "gv_last" not in gvr.report(1.0))
gvr.on_wb({"t": "wb", "b": 300, "gv": [3, 9, 3, 0, 0, 0]}, 1.0)
gvr.on_wb({"t": "wb", "b": 300}, 2.0)
check("the last gv array seen in a wb is kept and reported", gvr.report(3.0)["gv_last"] == [3, 9, 3, 0, 0, 0])
gvr.close()

# --- the smoke run against the mock ----------------------------------------------------------------
s = smoke.summary()
with smoke.dir as tmp:
    files = sorted(p.name for p in pathlib.Path(tmp).iterdir())
    check("smoke: summary.json and summary.md written", "summary.json" in files and "summary.md" in files, files)
    st = s["steps"]
    check("smoke: two steps, 1 then 2 players joined, none refused or starved",
          [x["joined"] for x in st] == [1, 2] and not any(x["refused"] or x["starved"] for x in st), json.dumps(st)[:600])
    check("smoke: every message both ways protocol-valid", not any(x["problems"] for x in st), [x["problems"] for x in st])
    check("smoke: chunks arrive after sub (sub latency measured), the minimap and hover answered",
          st[0]["latency"].get("sub", {}).get("n", 0) > 0 and st[1]["latency"].get("hinfo", {}).get("n", 0) > 0
          and any(x["latency"].get("minimap", {}).get("n", 0) > 0 for x in st), st[1]["latency"])
    check("smoke: traffic both ways and the game's pace from the messages' ticks",
          st[1]["traffic"]["per_player"]["kb_in_s"] > 1 and st[1]["traffic"]["per_player"]["b_out_s"] > 10
          and 30 <= st[1]["server"]["ups"]["median"] <= 70, st[1]["traffic"])
    check("smoke: no bridge errors, nothing lost", st[1]["errors"] == 0 and st[1]["datagrams"]["lost"] == 0
          and st[1]["reliable"]["lost_reliable"] == 0, st[1])
    md = pathlib.Path(tmp, "summary.md").read_text(encoding="utf-8")
    check("smoke: the markdown table has a row a step", md.count("\n| 1 | 1 |") == 1 and md.count("\n| 2 | 2 |") == 1, md[:800])

s2 = smoke_ups.summary()
with smoke_ups.dir as tmp:
    st2 = s2["steps"][0]
    check("smoke --report-ups: completes, the mock ignores `ups` (no errors, no problems), reports were sent",
          st2["joined"] == 1 and st2["errors"] == 0 and not st2["problems"] and st2["per_player"][0]["sent"].get("ups", 0) >= 5
          and s2["report_ups"] is True and json.loads(pathlib.Path(tmp, "summary.json").read_text())["report_ups"] is True,
          (st2["errors"], st2["problems"], st2["per_player"][0]["sent"]))
    check("smoke --report-ups: with the mock there is no governor, so no gov column",
          "gov p" not in pathlib.Path(tmp, "summary.md").read_text(encoding="utf-8"))

# --- --relay: every player through server/relay.py (a relay of its own, the mock behind it) ------------------
check("--relay-arg without --relay refused", refused_args(["--mock", "--relay-arg=--no-mux"]))
a_dry = bl.parse_args(["--mock", "--relay", "--relay-arg=--no-mux", "--dry-run"])
check("--relay: the plan names the relay and its arguments", a_dry.relay and a_dry.relay_arg == ["--no-mux"]
      and "relay:" in bl.plan_text(a_dry, bl.MockServer(".", [])) and "--no-mux" in bl.plan_text(a_dry, bl.MockServer(".", [])))
check("no --relay: not a relay run", not bl.parse_args(["--mock"]).relay)
base_kinds = {t for p in s["steps"][1]["per_player"] for t, n in p["types_in"].items() if n >= 5}
MUX_LINE = "the bridge sends through the mux socket"
for label, _mock_args, relay_args, muxed in RELAY_RUNS:
    sr = relay_smoke[label].summary()
    with relay_smoke[label].dir as tmp:
        relay_log = pathlib.Path(tmp, "relay.out").read_text(encoding="utf-8", errors="replace")
        str_ = sr["steps"]
        check(f"relay ({label}): completes, 1 then 2 players joined, none refused or starved, no protocol problems, nothing lost",
              [x["joined"] for x in str_] == [1, 2] and not any(x["refused"] or x["starved"] or x["problems"] for x in str_)
              and str_[1]["errors"] == 0 and str_[1]["datagrams"]["lost"] == 0 and str_[1]["reliable"]["lost_reliable"] == 0,
              json.dumps(str_)[:600])
        check(f"relay ({label}): the summary records the relay and its arguments",
              sr["relay"] is True and sr["relay_args"] == [x[len("--relay-arg="):] for x in relay_args]
              and json.loads(pathlib.Path(tmp, "summary.json").read_text())["relay"] is True, (sr["relay"], sr["relay_args"]))
        check(f"relay ({label}): the players' ports are the relay's links to the bridge (named in its log)",
              all(f"to the bridge from 127.0.0.1:{p['port']}" in relay_log for p in str_[1]["per_player"]),
              [p["port"] for p in str_[1]["per_player"]])
        got_kinds = {t for p in str_[1]["per_player"] for t, n in p["types_in"].items() if n >= 1}
        check(f"relay ({label}): the players get the same kinds of messages as without the relay",
              base_kinds <= got_kinds, sorted(base_kinds - got_kinds))
        check(f"relay ({label}): the relay {'reads' if muxed else 'does not read'} the bridge's datagrams from its mux socket",
              (MUX_LINE in relay_log) == muxed, relay_log[-400:])
        check(f"relay ({label}): no relay error in its log", "Traceback" not in relay_log, relay_log[-400:])

# --- --rejoin: chunk cache (rs, rv, n), sub.h emission, and rejoin step ---------------------------------
a_rj = bl.parse_args(["--mock", "--rejoin", "--dry-run"])
check("--rejoin parses and appears in plan", a_rj.rejoin and "rejoin:" in bl.plan_text(a_rj, bl.MockServer(".", [])))
check("no --rejoin: default off", not bl.parse_args(["--mock"]).rejoin)

rj_rec = UpsRec(send_have=True)
rj_rec.started = 0.0
rj_rec.on_welcome({"t": "welcome", "u": 1, "x": 0, "y": 0, "si": 2}, 0.0)
rj_rec.pos = (0.0, 0.0)
rj_rec.on_chunk({"t": "chunk", "cx": 0, "cy": 0, "rs": 2, "rv": 42, "n": 7, "tiles": [0, 1024]}, 0.1)
rj_rec.on_kept({"t": "kept", "rs": 2, "l": [1, 0, 55, 3]}, 0.2)
rj_rec.on_chunk({"t": "chunk", "cx": 0, "cy": 0, "rs": 2, "same": 42}, 0.3)
check("--rejoin: tracks full/same counts and remembers chunk & kept revisions",
      rj_rec.stats.chunks_full == 1 and rj_rec.stats.chunks_same == 1
      and rj_rec.chunk_cache == {(2, 0, 0): (42, 7), (2, 1, 0): (55, 3)},
      (rj_rec.stats.chunks_full, rj_rec.stats.chunks_same, rj_rec.chunk_cache))
rj_rec.subs, rj_rec.sub_center = set(), None
rj_rec._subscribe(1.0)
sub_h = [m for m in rj_rec.out if m["t"] == "sub"][-1].get("h")
check("--rejoin: _subscribe sends sub.h with [si, cx, cy, rv, n] for cached chunks",
      sub_h == [[2, 0, 0, 42, 7], [2, 1, 0, 55, 3]] and not rj_rec.stats.problems,
      (sub_h, rj_rec.stats.problems))
rj_rec.close()

with tempfile.TemporaryDirectory() as tmp:
    random.seed(0)
    with contextlib.redirect_stdout(io.StringIO()):
        srj = bl.run(bl.parse_args(["--mock", "--rejoin", "--players", "1,2", "--step-seconds", "3",
                                    "--warmup", "0", "--join-gap", "0.5", "--check", "--out", tmp]))
    rj = srj.get("rejoin")
    md_rj = pathlib.Path(tmp, "summary.md").read_text(encoding="utf-8")
    check("smoke --rejoin: completes, rejoins player 1 with cached chunks, writes rejoin markdown",
          isinstance(rj, dict) and rj["player"] == 1 and rj["welcomed"] is True and rj["cached_chunks"] > 0
          and not rj["problems"] and "## Rejoin (player 1)" in md_rj, (rj, md_rj[-300:]))

if failures:
    print(f"\n{len(failures)} check(s) failed: {', '.join(failures)}")
    sys.exit(1)
print("\nall bridge_load checks passed")
