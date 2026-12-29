"""The bridge half of tools/quick_belts.py: a bridge mod (control.lua under lupa, tools/bs_offline.py's harness) played over the
belts of a belt truth fixture, tick by tick: what it sends, and what each tick costs it."""
import json
import pathlib
import re
import struct
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import belt_truth_compare as C  # noqa: E402
import bs_offline as O  # noqa: E402


def heading(ax, ay, bx, by):
    """Factorio's 16-way direction from a to b."""
    return (4 if bx > ax else 12) if abs(bx - ax) >= abs(by - ay) else (8 if by > ay else 0)


def touch(p, q):
    return abs(p[0] - q[0]) <= 32 and abs(p[1] - q[1]) <= 32


def truth_of(folder, station, skip, ticks):
    """A fixture's station as tools/belt_sim/record.py would have recorded it (bs_offline.py's --truth), `ticks` ticks from `skip` on.
    What the fixture doesn't hold stays out: splitters' priorities and filters, inserters (all in belt_works_track.py's recording)."""
    folder = pathlib.Path(folder)
    settings = recorded_world(folder, station).get("splitters", {})
    meta = json.loads((folder / ("bt_%s_lanes.json" % station)).read_text(encoding="utf-8"))
    by_unit = {}
    for m in meta["lines"]:
        by_unit.setdefault(m[1], {})[m[2]] = m
    at, lanes = {}, []
    for u, ls in by_unit.items():
        a = ls[1][8]
        typ, name = ls[1][6], ls[1][7]
        # (place 0 is a lane's exit: items go from the last point to the first)
        d, back = heading(a[2], a[3], a[0], a[1]), heading(a[-2], a[-1], a[-4], a[-3])
        shape = ""
        if typ == "transport-belt":
            shape = "straight" if d == back else "right" if (d - back) % 16 == 4 else "left"
        elif typ == "underground-belt":
            shape = "output" if 3 in ls and touch(ls[3][8][:2], a[-2:]) else "input"  # (an exit's lane under the ground runs into its lane above)
        for i, m in sorted(ls.items()):
            p = m[8]
            k = len(p) // 4 * 2
            at[m[0]] = len(lanes) + 1
            lanes.append([u, name, typ, shape, d, i, int(m[4] * 256 + 0.5), p[:2], p[k:k + 2], p[-2:], int(m[5] * 256 + 0.5), 1,
                          settings.get(str(u), ["none", "none", ""]) if typ == "splitter" else []])
    ticks_all, first, names = C.read_truth(C.existing(folder / ("bt_%s_truth.jsonl" % station)))[:3]
    kinds = sorted({v[0] for v in first.values()})
    kid = {n: i + 1 for i, n in enumerate(kinds)}
    rows = []
    for t in sorted(ticks_all)[skip:skip + ticks]:
        row = [t]
        for j, uid, pos in ticks_all[t]:
            if j in at:
                n, s = first.get(uid, (kinds[0], 1))
                row += [at[j], int(uid), int(pos * 256 + 0.5), int(s), kid[n]]
        rows.append(row)
    return {"lanes": lanes, "ticks": rows, "names": kinds}


def recorded_world(folder, station):
    """tools/belt_works_track.py's: the inserters and drills, their targets, the splitters' settings, every change of a hand"""
    f = pathlib.Path(folder) / ("bt_%s_world.json" % station)
    return json.loads(f.read_text(encoding="utf-8")) if f.exists() else {}


def world_of(truth, more=()):
    """bs_offline.py's world for it, with each underground's other end (the lane under the ground starts where that end's stops)."""
    world = O.world_from_truth(truth)
    for k in ("actors", "names", "status", "windows"):
        if k in more:
            world[k] = more[k]
    if more:
        world["targets"] = [t for t in more["targets"] if not re.search("belt|splitter|loader", t[2])]
    ug = [b for b in world["belts"] if b["t"] == "underground-belt"]
    for b in ug:
        for o in ug:
            if b["sh"] == "input" and o["sh"] == "output" and b["d"] == o["d"] and touch(b["l"][2][1], o["l"][0][3]):
                b["un"], o["un"] = o["u"], b["u"]
                # (belt_neighbours leaves out an underground's other end)
                b["o"], o["i"] = [u for u in b["o"] if u != o["u"]], [u for u in o["i"] if u != b["u"]]
    # The belts just past the recording's edge, as neighbours only (bs_offline.py hides what isn't recorded): the lanes at the edge then
    # lead out of what the bridge loads, as at a live client's square.
    xs = [p[0] for b in world["belts"] for l in b["l"] for p in l[1:]]
    ys = [p[1] for b in world["belts"] for l in b["l"] for p in l[1:]]
    box = (min(xs) + 256, min(ys) + 256, max(xs) - 256, max(ys) - 256)
    step = {0: (0, -256), 4: (256, 0), 8: (0, 256), 12: (-256, 0)}
    unit = 1 << 30
    for b in list(world["belts"]):
        if b["t"] != "transport-belt":
            continue
        for way, near in ((1, "o"), (-1, "i")):
            dx, dy = step[b["d"]]
            x, y = b["p"][0] + way * dx, b["p"][1] + way * dy
            if b[near] or (box[0] <= x <= box[2] and box[1] <= y <= box[3]) or (way < 0 and b["sh"] != "straight"):
                continue
            unit += 1
            world["belts"].append({"u": unit, "n": b["n"], "t": b["t"], "sh": "straight", "d": b["d"], "v": b["v"], "st": 1, "cb": 0, "un": 0, "p": [x, y],
                                   "i": [b["u"]] if way > 0 else [], "o": [] if way > 0 else [b["u"]],
                                   "l": [[256] + [[p[0] + way * dx, p[1] + way * dy] for p in l[1:]] for l in b["l"]]})
            b[near].append(unit)
    return world


# What a client of today asks for (a recorded hello; `bin`: the text wire is played), and the messages Belt v2 is fed from.
HELLO = {"clp": 1, "cr": 1, "dq": 1, "ef": 1, "fc": 1, "gh": 1, "gr": 1, "ho": 1, "hp": 1, "ie": 2, "lg": 1, "lod": 1, "rb": 1, "rci": 1, "sp": 1, "ss": 1, "sxp": 1}
KINDS = ("bs", "ef", "ie", "pku")


class Timed(O.Harness):
    """The harness with every tick of the mod timed, or (count) its Lua instructions counted, which no other program on the PC changes."""
    count = False
    last = None

    def load_mod(self):
        super().load_mod()
        self.each = []
        Timed.last = self
        if Timed.count:
            self.lua.execute("QN=0 debug.sethook(function() QN=QN+1 end,'',100) local f=F.tick F.tick=function() QN=0 f() QADD(QN/10) end")
        else:
            self.lua.execute("local f=F.tick F.tick=function() local a=QNOW() f() QADD((QNOW()-a)*1000) end")

    def take(self):
        got = super().take()
        self.sent += [m for m in got if m.get("t") in KINDS]
        return got

    def __init__(self, *a, **k):
        super().__init__(*a, **k)
        self.sent = []
        self.g.QNOW = time.perf_counter
        self.g.QADD = lambda v: self.each.append(v)


def play(mod, truth, world, out, extra=(), count=False):
    """One play. (the stream's updates, each tick's milliseconds or thousand Lua instructions, bs_offline's summary)"""
    Timed.count = count
    Timed.watch = count  # (not where it is timed: the watch costs a little too)
    O.Harness = Timed
    s, ups = O.main(["--mod", str(mod), "--truth", str(truth), "--world", str(world), "--out", str(out), "--quiet", "--client-hello", json.dumps(HELLO), *extra])
    out.write_text("".join(json.dumps(m, separators=(",", ":")) + "\n" for m in Timed.last.sent), encoding="utf-8")
    return ups, Timed.last.each[-s["ticks"]:], s


def as_fixture(folder, station, stream, dest, ticks):
    """A fixture folder like `folder` whose stream is what play() sent, for client/tests/belt_v2_fixture_test.gd."""
    folder, dest = pathlib.Path(folder), pathlib.Path(dest)
    dest.mkdir(parents=True, exist_ok=True)
    for n in ("bt_%s_lanes.json" % station, "bt_%s_truth.jsonl.gz" % station):
        (dest / n).write_bytes((folder / n).read_bytes())
    d = json.loads((folder / "fixture.json").read_text(encoding="utf-8"))
    d["ticks"] = {station: ticks}
    (dest / "fixture.json").write_text(json.dumps(d), encoding="utf-8")
    with open(dest / "stream.bin", "wb") as f:
        for line in pathlib.Path(stream).read_bytes().splitlines():
            f.write(struct.pack("<IQI", len(line), 0, 0) + line)


def main(argv):
    """<fixture> <station> <skip> <ticks> <mod>[;<mod to take turns with>] <out folder> <turns> [bs_offline's options]: writes play.json.
    Two mods: each played <turns> times in turns and only timed. One: played once, its instructions counted, and made a fixture of."""
    folder, station, skip, ticks, mods, out, turns = argv[0], argv[1], int(argv[2]), int(argv[3]), argv[4].split(";"), pathlib.Path(argv[5]), int(argv[6])
    out.mkdir(parents=True, exist_ok=True)
    tf, wf, stream = out / "truth.json", out / "world.json", out / "stream.jsonl"
    tr = truth_of(folder, station, skip, ticks)
    tf.write_text(json.dumps(tr), encoding="utf-8")
    wf.write_text(json.dumps(world_of(tr, recorded_world(folder, station))), encoding="utf-8")
    if len(mods) > 1:
        ms = [[], []]
        for i in range(turns):
            for w in ((0, 1) if i % 2 == 0 else (1, 0)):
                ms[w].append(play(mods[w], tf, wf, stream, argv[7:])[1])
        res = {"ms": ms}
    else:
        ups, each, s = play(mods[0], tf, wf, stream, argv[7:], count=True)
        as_fixture(folder, station, stream, out / "fixture", [tr["ticks"][0][0], tr["ticks"][-1][0]])
        kinds = {str(r[i + 1]): r[i + 4] for r in tr["ticks"] for i in range(1, len(r), 5)}
        (out / "fixture" / "kinds.json").write_text(json.dumps(kinds), encoding="utf-8")
        res = {"ki": each, "updates": len(ups), "bytes": stream.stat().st_size, "seconds": s["seconds"]}
    (out / "play.json").write_text(json.dumps(res), encoding="utf-8")


if __name__ == "__main__":
    main(sys.argv[1:])
