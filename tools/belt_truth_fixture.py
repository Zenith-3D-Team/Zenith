"""tools/belt_truth.py's fixtures: real Factorio recorded once, replayed into a windowed client as often as wanted.

    python tools/belt_truth.py --record <name or folder> [--seconds 90] [--stations A,W,...]
        [--save <copy> --at x,y --surface nauvis [--walk x:a,b]] [--force]
        one live run (real Factorio headless on scratch ports 37600-37602 + the windowed client, as a plain run) that
        keeps, under art-src/belt-fixtures/<name>/ (or the folder given): everything the bridge sent the client
        (stream.bin) with the frame each datagram was handed over on and each frame's delta (stream.bin.frames), the
        belt draw job's start and apply frames and ticks (stream.bin.jobs), what the client sent (stream.bin.sends.jsonl,
        hello and bfar whole),
        the game's own items on every lane in view every tick (bt_<station>_truth.jsonl.gz, bt_<station>_lanes.json),
        the client's settings, switches and profile line, the bridge's /f3d-bs and /f3d-perf states, the mod's and the
        client's commits (and a hash of the mod's files), the save's name and size, the UPS while recorded (and just
        before the recorder), and the live run's own table (live_report.json). Known names are presets: bus-stand,
        bus-walk, bus-splitters (a copy of the standard save, `Zenith Test Nauvis`), track (the built track).
    python tools/belt_truth.py --fixture <name> [--client-arg=<switch> ...] [--repeat 3] [--compare "A" "B"]
        [--toggle "<t s>:client:<name>=<value>"]
        replays the fixture into a WINDOWED client with no server (the same look, camera, settings and switches as
        recorded, plus the ones given): the client is handed each datagram on the frame it was recorded on, every
        frame with the recorded delta (Godot's --fixed-fps 60 and Engine.time_scale), the belt draw job applied on
        its recorded frame with its recorded ticks (job lockstep, belt_items.gd; --belt-replay-lockstep=off = as
        live), and what it draws is scored against the RECORDED truth with the live run's table and gates. With the
        lockstep a replay of an unchanged client gives the same numbers every time (and the live run's). --replay-pace
        fast|recorded (default fast): fast runs the window uncapped and skips the client's hold to the recorded wall pace
        (--belt-replay-pace=fast), so a replay ends when the PC has drawn it (a 90 s recording in about a minute);
        recorded = capped at 30 fps and held to the recorded pace as before; without the job lockstep it is recorded.
        The score is the same either way (the validity gate is the recording's; bs KB/s uses the recording's game
        seconds, not the replay's wall time). --repeat n
        runs it n times and prints the spread of every number; --compare runs both switch sets (repeat times each)
        and marks the numbers B moved past A's own spread.
    python tools/belt_truth.py --fixtures      the fixtures kept, with their size, UPS and ticks

What a fixture can judge: the client (its simulation, its corrections, its drawing) on the same bridge stream. What it
can't: anything that changes what the bridge sends (bridge switches and bridge toggles are refused; the mod's code: a
warning when the working tree's mod differs from the recording's), a client change that asks the bridge for another
stream (hello's capabilities or bfar's far square differ from the recorded client's: the result is INVALID, exit 2),
and a client change that relies on answers to new requests (the replay answers nothing: belt re-reads, bre/bfr/...,
past the recorded client's are warned about). Those are judged live (`python tools/belt_truth.py --compare ...` or
`--save ... --at ...`). Re-record the fixtures after a bridge change merges.
"""

import collections
import contextlib
import gzip
import math
import hashlib
import json
import os
import pathlib
import shutil
import socket
import struct
import subprocess
import sys
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import belt_truth_compare as C  # noqa: E402
import belt_truth_track as T  # noqa: E402

FORMAT = 1
SLOW_UPS = 55.0  # a fixture recorded under this is marked slow (the game, not only the client, was behind)
FIXED_FPS = 60
STANDARD_SAVE = "Zenith Test Nauvis.zip"  # the owner's standard save (the character on Nauvis at the bus)
OLD_SAVE = "Zenith Test.zip"
# The numbers whose spread over repeats is printed (and compared with the live run's).
SPREAD_KEYS = ("drawn_pct", "strict_pct", "phantom_pct", "holes", "holes_any", "hole_items_max", "backward", "setbacks",
               "frozen_pct", "lag_median", "rewrites_s", "rewrites_changed_s", "untouched_rewrites")
# Requests a replay leaves unanswered that matter to belts (counted all the same; these are named in the output).
BELT_REQUESTS = ("bre", "gre", "bfr", "bsa", "bside", "bfar", "brd", "bread")
JUDGES = ("judges: the client on the recorded bridge stream (its belt simulation, its corrections, its drawing, its "
          "client switches)")
CANNOT = ("cannot judge: what the bridge sends (bridge switches, the mod's code), and client changes that need answers "
          "to requests the live client didn't make (a replay answers nothing); judge those live")

PRESETS = {
    # name: the --record options it stands for (anything given on the command line wins)
    "bus-stand": {"save": "standard", "at": "-62,-26", "surface": "nauvis", "record_s": 90.0,
                  "what": "the bus at -62,-26, standing"},
    "bus-walk": {"save": "standard", "at": "-62,-26", "surface": "nauvis", "record_s": 90.0, "walk": "x:-100,-40,8",
                 "what": "walking along the bus rows (x -100..-40 and back, 8 tiles a second, y -26)"},
    "bus-splitters": {"save": "standard", "at": "-90,-18", "surface": "nauvis", "record_s": 90.0,
                      "what": "at -90,-18, the backed-up balancers"},
    # (station W, walking, left out: its recorder held 49-59 UPS, under the validity gate; record it on its own,
    # `--record track-walk --stations W`, on the Second PC)
    "track": {"stations": "A,L,S,U,D,M", "record_s": 12.0,
              "what": "the built track, every region but the walk (6 stations A,L,S,U,D,M x 12 s)"},
}


def main_checkout():
    import belt_truth_run as R
    return R.main_checkout()


def fixtures_dir():
    return main_checkout() / "art-src" / "belt-fixtures"


def fixture_path(given):
    """--record / --fixture <name or folder>: a bare name is art-src/belt-fixtures/<name>, anything with a path in it
    that folder."""
    p = pathlib.Path(given)
    if p.is_absolute() or len(p.parts) > 1:
        return p
    return fixtures_dir() / given


def runs_dir():
    return main_checkout() / "art-src" / "alt" / "runs" / "belt-fixture"


def standard_save(*roots, here=True):
    """server/saves/Zenith Test Nauvis.zip of the first root that has it, else Zenith Test.zip (the old standard), else
    None. Roots: the ones given, then (here) this checkout and the main checkout."""
    roots = list(roots) + ([ROOT, main_checkout()] if here else [])
    for name in (STANDARD_SAVE, OLD_SAVE):
        for r in roots:
            p = pathlib.Path(r) / "server" / "saves" / name
            if p.exists():
                return p
    return None


def with_numpy(argv):
    """A fixture's truth (90 s of a bus: 20-30 million game items) needs numpy: this Python has none, so the same
    command runs again with the main checkout's venv (AGENTS.md's), or stops."""
    for rel in ((".venv", "Scripts", "python.exe"), (".venv", "bin", "python")):
        py = main_checkout().joinpath(*rel)
        if py.exists():
            print("numpy isn't in this Python: running again with %s" % py, flush=True)
            return subprocess.run([str(py), str(ROOT / "tools" / "belt_truth.py")] + list(argv)).returncode
    raise SystemExit("a fixture needs numpy (pip install numpy, or the venv in AGENTS.md)")


# --- the format (pure) ---------------------------------------------------------------------------------------

def read_frames(path):
    """A `.frames` file: [(frame, delta s, datagrams routed)]."""
    data = pathlib.Path(path).read_bytes()
    if len(data) < 8 or data[:4] != b"F3DF":
        raise ValueError("not a frames file: %s" % path)
    out = []
    for o in range(8, len(data) - 15, 16):
        fr, dt, n = struct.unpack_from("<IdI", data, o)
        out.append((fr, dt, n))
    return out


def stream_count(path):
    """Datagrams and bytes in a --belt-record file (length, usec, frame, bytes per datagram)."""
    data = pathlib.Path(path).read_bytes()
    o = n = b = 0
    while o + 16 <= len(data):
        ln = struct.unpack_from("<I", data, o)[0]
        if o + 16 + ln > len(data):
            break
        o += 16 + ln
        n += 1
        b += ln
    return n, b


def read_sends(path):
    """`.sends.jsonl`: {frame line: Counter(type -> n)}, the done line (or None)."""
    out, done = {}, None
    p = pathlib.Path(path)
    if not p.exists():
        return out, done
    for line in p.read_text(encoding="utf-8", errors="replace").splitlines():
        try:
            d = json.loads(line)
        except ValueError:
            continue
        if "done" in d:
            done = d
            continue
        out.setdefault(int(d.get("f", -1)), collections.Counter()).update(d.get("s") or {})
    return out, done


# Left out of the comparison: a hello's session id and whether it was welcomed (not what it asks for), and bfar's `m`,
# the far-icon cap the client's frame-time governor sets (belt_lanes.gd): it follows the replay window's frame times,
# not the change under test (the same values on the same frames as live, but a 30 fps replay can lower it once more).
VOLATILE = {"hello": ("sid", "w"), "bfar": ("m",)}


def read_asks(path):
    """`.sends.jsonl`'s sends kept whole (the client's hello and bfar, bridge.gd SENDS_KEPT_WHOLE): {type: set of
    canonical JSON texts}, None for a log from before they were kept."""
    p = pathlib.Path(path)
    if not p.exists():
        return None
    out, seen = {}, False
    for line in p.read_text(encoding="utf-8", errors="replace").splitlines():
        try:
            d = json.loads(line)
        except ValueError:
            continue
        for c in d.get("c") or []:
            seen = True
            t = str(c.get("t", ""))
            c = {k: v for k, v in c.items() if k not in VOLATILE.get(t, ())}
            out.setdefault(t, set()).add(json.dumps(c, sort_keys=True))
    return out if seen else None


def ask_differences(live, replay):
    """What the replayed client asked the bridge for that the recorded client didn't (or the other way): [text];
    empty = the same stream was asked for. A difference makes the replay unable to judge the change: the bridge would
    have sent another stream."""
    if live is None or replay is None:
        return []
    out = []
    for t in sorted(set(live) | set(replay)):
        a, b = live.get(t, set()), replay.get(t, set())
        for x in sorted(b - a):
            out.append("the replay's client sent a %s the recorded one never did: %s" % (t, x))
        for x in sorted(a - b):
            out.append("the recorded client sent a %s the replay's never did: %s" % (t, x))
    return out


def new_belt_requests(tab):
    """Belt re-reads (BELT_REQUESTS) the replay's client sent more of than the recorded one, past the few an unchanged
    replay sends more or fewer of (more than 3 and 5%): {type: extra}."""
    return {k: rp - lv for k, (lv, rp) in tab.items() if k in BELT_REQUESTS and rp - lv > max(3, lv * 0.05)}


def request_table(live, replay, lo=None, hi=None):
    """Per type: (live, replay) totals of what the client sent, over frame lines lo..hi (inclusive, None = all)."""
    def tot(d):
        c = collections.Counter()
        for f, cnt in d.items():
            if (lo is None or f >= lo) and (hi is None or f <= hi):
                c.update(cnt)
        return c
    a, b = tot(live), tot(replay)
    return {k: (a.get(k, 0), b.get(k, 0)) for k in sorted(set(a) | set(b))}


def format_requests(tab):
    lines = ["requests the client sent (a replay answers none; live = what the recorded client sent over the same frames):",
             "  %-10s %8s %8s %8s" % ("type", "live", "replay", "new")]
    for k, (lv, rp) in tab.items():
        flag = "  <- belt re-read" if k in BELT_REQUESTS else ""
        lines.append("  %-10s %8d %8d %+8d%s" % (k, lv, rp, rp - lv, flag))
    new = sum(max(0, rp - lv) for lv, rp in tab.values())
    lines.append("  %d requests more than the live client made went unanswered%s" % (
        new, "" if not new else ": a change that relies on their answers can't be judged by a fixture"))
    return "\n".join(lines)


def row_key(r):
    return (r.get("station", ""), r["segment"], r["region"])


def spread(results):
    """[report] of repeats -> {row key: {metric: (min, max)}} (None values left out)."""
    out = collections.OrderedDict()
    for res in results:
        for r in res["rows"]:
            k = row_key(r)
            d = out.setdefault(k, {})
            for m in SPREAD_KEYS:
                v = r.get(m)
                if v is None:
                    continue
                lo, hi = d.get(m, (v, v))
                d[m] = (min(lo, v), max(hi, v))
    return out


def format_spread(sp, n):
    lines = ["spread over %d replays (min..max; one number: all the same):" % n]
    for (st, seg, reg), d in sp.items():
        parts = []
        for m in SPREAD_KEYS:
            if m not in d:
                continue
            lo, hi = d[m]
            f = "%.2f" if isinstance(lo, float) else "%d"
            parts.append(("%s %s" % (m, f % lo)) if lo == hi else ("%s %s..%s" % (m, f % lo, f % hi)))
        lines.append("  %s %s %s: %s" % (st, seg.split(" ")[0], reg, ", ".join(parts)))
    return "\n".join(lines)


def compare_live(live_rows, results):
    """Per row: replay mean minus live of each metric: {row key: {metric: (live, replay mean)}}."""
    lv = {row_key(r): r for r in live_rows}
    acc = collections.defaultdict(lambda: collections.defaultdict(list))
    for res in results:
        for r in res["rows"]:
            for m in SPREAD_KEYS:
                if r.get(m) is not None:
                    acc[row_key(r)][m].append(r[m])
    out = collections.OrderedDict()
    for k, ms in acc.items():
        if k not in lv:
            continue
        out[k] = {m: (lv[k].get(m), sum(v) / len(v)) for m, v in ms.items()}
    return out


def format_vs_live(cmp):
    lines = ["replay against the live run of the same recording (live -> replay mean):"]
    for (st, seg, reg), d in cmp.items():
        parts = []
        for m in ("drawn_pct", "holes", "holes_any", "backward", "setbacks", "frozen_pct", "lag_median", "untouched_rewrites"):
            if m in d and d[m][0] is not None:
                parts.append("%s %s -> %s" % (m, C.fmt(d[m][0], "%.2f"), C.fmt(d[m][1], "%.2f")))
        lines.append("  %s %s %s: %s" % (st, seg.split(" ")[0], reg, ", ".join(parts)))
    return "\n".join(lines)


AB_KEYS = ("drawn_pct", "phantom_pct", "holes", "holes_any", "backward", "setbacks", "frozen_pct", "untouched_rewrites")


def compare_sides(reps_a, reps_b):
    """--compare on a fixture: per row and metric (A min..max, B min..max, and whether B is outside A's spread)."""
    sa, sb = spread(reps_a), spread(reps_b)
    out = collections.OrderedDict()
    for k in sa:
        if k not in sb:
            continue
        d = {}
        for m in AB_KEYS:
            if m in sa[k] and m in sb[k]:
                (alo, ahi), (blo, bhi) = sa[k][m], sb[k][m]
                d[m] = (sa[k][m], sb[k][m], blo > ahi or bhi < alo)
        out[k] = d
    return out


def format_sides(cmp, n_a, n_b):
    def rng(lo, hi):
        f = "%.2f" if isinstance(lo, float) else "%d"
        return f % lo if lo == hi else (f + ".." + f) % (lo, hi)
    lines = ["A against B on the same fixture (min..max over %d / %d replays; * = B's range doesn't overlap A's, "
             "a difference beyond the replays' own noise):" % (n_a, n_b)]
    for (st, seg, reg), d in cmp.items():
        parts = ["%s %s -> %s%s" % (m, rng(*a), rng(*b), " *" if moved else "") for m, (a, b, moved) in d.items()]
        lines.append("  %s %s %s: %s" % (st, seg.split(" ")[0], reg, ", ".join(parts)))
    return "\n".join(lines)


def mod_hash(root=ROOT):
    """sha1 of the bridge mod's files (paths and bytes, sorted; CRLF read as LF): what the bridge sends depends on it."""
    h = hashlib.sha1()
    base = pathlib.Path(root) / "mod" / "factorio-3d-bridge"
    for p in sorted(base.rglob("*")):
        if p.is_file() and "__pycache__" not in p.parts:
            h.update(p.relative_to(base).as_posix().encode())
            h.update(b"\0")
            h.update(p.read_bytes().replace(b"\r\n", b"\n"))
            h.update(b"\0")
    return h.hexdigest()


def git(*args, cwd=ROOT):
    try:
        return subprocess.run(["git", "-C", str(cwd)] + list(args), capture_output=True, text=True).stdout.strip()
    except OSError:
        return ""


def check_fixture(d):
    """Problems with a fixture folder (empty list: usable)."""
    d = pathlib.Path(d)
    bad = []
    fx = d / "fixture.json"
    if not fx.exists():
        return ["no fixture.json"]
    try:
        meta = json.loads(fx.read_text(encoding="utf-8"))
    except ValueError as e:
        return ["fixture.json: %s" % e]
    if meta.get("format") != FORMAT:
        bad.append("format %s, this tool reads %d: record it again" % (meta.get("format"), FORMAT))
    for f in ("stream.bin", "stream.bin.frames"):
        if not (d / f).exists():
            bad.append("no %s" % f)
    for st in (meta.get("run") or {}).get("stations", {}):
        for f in ("bt_%s_lanes.json" % st, "bt_%s_truth.jsonl" % st):
            if not C.existing(d / f).exists():
                bad.append("no %s" % f)
    if (d / "stream.bin.frames").exists():
        try:
            fr = read_frames(d / "stream.bin.frames")
            n, _ = stream_count(d / "stream.bin")
            routed = sum(x[2] for x in fr)
            # (the client is ended with taskkill: the stream's last unflushed datagrams can be missing, a second or
            # so after the recording; the replay stops where either runs out. More than that is a broken recording.)
            if routed > n + max(50, n // 50):
                bad.append("the frames route %d datagrams, the stream has %d" % (routed, n))
        except ValueError as e:
            bad.append(str(e))
    return bad


def warnings_for(meta, root=ROOT):
    """What makes this replay unlike the recording (printed before the tables)."""
    out = []
    mh = mod_hash(root)
    if meta.get("mod", {}).get("hash") and meta["mod"]["hash"] != mh:
        out.append("the working tree's bridge mod differs from the one this fixture was recorded with (%s at %s): what "
                   "the bridge would send now is not what the fixture holds; a bridge change can't be judged here, record "
                   "again or run live" % (meta["mod"]["hash"][:10], meta["mod"].get("commit", "?")[:10]))
    if meta.get("bridge_cmds"):
        out.append("recorded with bridge switches %s (fixed in the stream)" % meta["bridge_cmds"])
    if meta.get("slow"):
        out.append("recorded under %g UPS (%s): the stream is a slowed game's" % (SLOW_UPS, meta.get("ups")))
    return out


# --- record --------------------------------------------------------------------------------------------------

def apply_preset(a, defaults):
    p = PRESETS.get(a.record)
    if not p:
        return None
    for k, v in p.items():
        if k == "what":
            continue
        if k == "save" and not a.save:
            s = standard_save()
            if s is None:
                raise SystemExit("no standard save (server/saves/%s or %s)" % (STANDARD_SAVE, OLD_SAVE))
            a.save = str(s)
        elif k == "at" and a.at == defaults["at"]:
            a.at = v
        elif k == "surface" and not a.surface:
            a.surface = v
        elif k == "record_s" and a.seconds is None:
            a.seconds = v
        elif k == "stations" and a.stations == defaults["stations"]:
            a.stations = v
        elif k == "walk" and not a.walk:
            a.walk = v
    return p


def parse_walk(text):
    """"x:a,b[,v]" or "y:a,b[,v]" -> (axis, a, b, tiles a second)."""
    ax, _, rest = text.partition(":")
    v = [float(x) for x in rest.split(",")]
    if ax not in ("x", "y") or len(v) < 2:
        raise SystemExit("--walk: x:<from>,<to>[,<tiles a second>] or y:...: %r" % text)
    if v[0] >= v[1]:
        # (the recorder's walker goes from the smaller to the larger number and back: with a falling range it jumped between
        # both ends every tick, nobody walked, and the run still had a number)
        raise SystemExit("--walk: the first number must be the smaller one: %s:%g,%g, not %r" % (ax, v[1], v[0], text))
    return (ax, v[0], v[1], v[2] if len(v) > 2 else 8.0)


def record(a, defaults):
    import belt_truth_run as R
    dest = fixture_path(a.record)
    name = dest.name
    a.record = name  # (the preset is the folder's name)
    preset = apply_preset(a, defaults)
    if dest.exists() and not a.force:
        raise SystemExit("fixture %s exists (%s): --force to record it again" % (name, dest))
    a.keep_stream = True
    a.ups_probe = True
    if not a.truth_format:
        a.truth_format = "delta"  # (only the lines that changed: the recorder at ~60 UPS where full text held it at 21-47)
    a.record_s = a.seconds if a.seconds is not None else 90.0
    a.at_xy = tuple(float(v) for v in a.at.split(","))
    a.walk_v = parse_walk(a.walk) if a.walk else None
    if a.save:
        if a.rect:
            a.rect_xy = tuple(float(v) for v in a.rect.split(","))
        elif a.walk_v and (getattr(a, "walk_tight", False) or getattr(a, "walk_follow_radius", None)):
            rad = getattr(a, "walk_follow_radius", None)
            fbox = (round(float(rad), 1), round(float(rad), 1)) if (rad is not None and rad > 0) else \
                T.tight_follow_box(a.size, a.window, R.RECORD_MARGIN + 1.0)
            a.rect_xy = T.tight_walk_rect(a.at_xy, a.walk_v, fbox[0], fbox[1])
        else:
            a.rect_xy = T.view_rect(a.at_xy, a.size, a.walk_v[:3] if a.walk_v else None)
        copy = runs_dir() / ("save-%s.zip" % name)  # (never the save itself: Run copies this copy again)
        copy.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(a.save, copy)
        save_src = pathlib.Path(a.save)
        a.save = str(copy)
    if getattr(a, "from_run", ""):
        out = pathlib.Path(a.from_run)  # (a kept live run with its stream: made a fixture without running again)
        if not (out / "stream.bin.frames").exists():
            raise SystemExit("--from-run: %s has no stream.bin.frames (a run with --keep-stream from this tool)" % out)
        print("fixture %s from the kept run %s" % (name, out), flush=True)
    else:
        out = pathlib.Path(a.out) if a.out else runs_dir() / time.strftime("record-%s-%%Y%%m%%d-%%H%%M%%S" % name)
        print("recording fixture %s%s into %s" % (name, " (%s)" % preset["what"] if preset else "", out), flush=True)
        R.live(a, out, a.client_arg, a.bridge, "rec")
    res = R.analyze(out, a, quiet=True)
    R.print_result(res, "live run %s (window, real Factorio): the fixture's own live table" % out)
    if not res.get("valid") and not getattr(a, "allow_invalid", False):
        # (a fixture from a run that lagged would replay the harness's lag as truth: owner's rule)
        raise SystemExit("not kept: the live run was INVALID (its UPS or frames, above); a fixture is recorded only from "
                         "a valid run (the run is in %s; --allow-invalid keeps it anyway, marked)" % out)
    info = json.loads((out / "run.json").read_text())
    tmp = dest.with_name(dest.name + ".new")
    if tmp.exists():
        shutil.rmtree(tmp)
    tmp.mkdir(parents=True)
    for f in ("stream.bin", "stream.bin.frames", "stream.bin.sends.jsonl", "stream.bin.jobs","settings.cfg", "client_cmd_line.txt"):
        if (out / f).exists():
            shutil.copyfile(out / f, tmp / f)
    for st in info.get("stations", {}):
        shutil.copyfile(out / ("bt_%s_lanes.json" % st), tmp / ("bt_%s_lanes.json" % st))
        with open(out / ("bt_%s_truth.jsonl" % st), "rb") as fi, gzip.open(tmp / ("bt_%s_truth.jsonl.gz" % st), "wb", 6) as fo:
            shutil.copyfileobj(fi, fo)
    (tmp / "live_report.json").write_text(json.dumps(res, indent=1, default=str))
    try:
        prof = [l for l in (out / "godot.log").read_text(errors="replace").splitlines() if l.startswith("[profile]")]
    except OSError:
        prof = []
    frames = read_frames(out / "stream.bin.frames")
    ndg, nb = stream_count(out / "stream.bin")
    ups = {st: s.get("game_ups") for st, s in info.get("stations", {}).items()}
    meta = {
        "format": FORMAT, "name": name, "what": preset["what"] if preset else "",
        "kind": "save" if "save" in info.get("stations", {}) else "track", "recorded_from": out.name,
        "save": ({"name": save_src.name, "bytes": save_src.stat().st_size} if a.save and not getattr(a, "from_run", "")
                 else info.get("save")),
        "run": info, "size": a.size, "window": a.window, "profile_choice": R.profile_choice(a),
        "profile_line": prof[-1] if prof else info.get("profile", ""), "look": info.get("look", ""),
        "client_args": list(a.client_arg), "bridge_cmds": list(a.bridge), "fps_cap": a.fps_cap, "bridge_state": info.get("bridge_state", {}),
        "mod": {"hash": mod_hash(), "commit": git("log", "-1", "--format=%H", "--", "mod/factorio-3d-bridge"),
                "dirty": bool(git("status", "--porcelain", "--", "mod"))},
        "client": {"commit": git("rev-parse", "HEAD"), "dirty": bool(git("status", "--porcelain", "--", "client"))},
        "ups": ups, "ups_before": {st: s.get("ups_before") for st, s in info.get("stations", {}).items()},
        "slow": any(v is not None and v < SLOW_UPS for v in ups.values()),
        "ticks": {st: res["stations"][st]["ticks"] for st in res["stations"]},
        "datagrams": ndg, "stream_bytes": nb, "frames": len(frames), "live_pass": res["pass"],
        "valid": bool(res.get("valid")), "validity": {st: s.get("validity") for st, s in res["stations"].items()},
    }
    (tmp / "fixture.json").write_text(json.dumps(meta, indent=1))
    bad = check_fixture(tmp)
    if bad:
        raise SystemExit("the fixture didn't come out whole (%s): kept in %s" % ("; ".join(bad), tmp))
    if dest.exists():
        shutil.rmtree(dest)
    tmp.rename(dest)
    print("\n" + describe(dest))
    print("fixture recorded (exit 0 = the fixture is whole; its live run's verdict is in the table above)")
    return 0


def folder_bytes(d):
    return sum(p.stat().st_size for p in pathlib.Path(d).rglob("*") if p.is_file())


def describe(d):
    meta = json.loads((pathlib.Path(d) / "fixture.json").read_text(encoding="utf-8"))
    ticks = meta.get("ticks", {})
    tk = ", ".join("%s %d-%d (%d)" % (st, t[0], t[1], t[1] - t[0] + 1) for st, t in ticks.items())
    return ("fixture %s: %s; %.1f MB; %d datagrams (%.1f MB) over %d frames; UPS while recorded %s (before the "
            "recorder %s)%s; ticks %s; the live run %s" % (
                meta["name"], meta.get("what") or meta.get("kind"), folder_bytes(d) / 1e6, meta["datagrams"],
                meta["stream_bytes"] / 1e6, meta["frames"], meta.get("ups"), meta.get("ups_before"),
                " SLOW (under %g)" % SLOW_UPS if meta.get("slow") else "", tk,
                "INVALID" if meta.get("live_pass") is None and "valid" in meta else ("PASS" if meta.get("live_pass") else "FAIL")))


def list_fixtures():
    d = fixtures_dir()
    if not d.exists():
        print("no fixtures in %s" % d)
        return 0
    for f in sorted(d.iterdir()):
        if (f / "fixture.json").exists():
            print(describe(f))
    return 0


# --- replay --------------------------------------------------------------------------------------------------

REPLAY_CAP = 30
REPLAY_MAX_S = 480.0


def replay_cap(asked, frames):
    """A replay's window cap: the one asked, else 30 (a game on the PC keeps the GPU), raised to what keeps a replay of
    `frames` recorded frames under 8 minutes (each recorded frame is one replayed frame, whatever its wall time)."""
    if asked is not None:
        return asked
    return max(REPLAY_CAP, int(math.ceil(frames / REPLAY_MAX_S)))


def lockstep(fx_dir, client_args):
    """Whether a replay of this fixture runs the belt draw job in lockstep (belt_items.gd): the fixture has the
    recording's stream.bin.jobs and the switch isn't off."""
    return (pathlib.Path(fx_dir) / "stream.bin.jobs").exists() and "--belt-replay-lockstep=off" not in client_args


def replay_pace(a, fx_dir, client_args):
    """The pace this replay runs at: --replay-pace fast (default) only with the job lockstep on (the draw job then runs
    on the recorded frames and ticks whatever the wall clock does), else recorded, with the reason."""
    want = getattr(a, "replay_pace", "fast")
    if want != "fast":
        return "recorded", ""
    if not lockstep(fx_dir, client_args):
        return "recorded", "job lockstep is off (no stream.bin.jobs, or --belt-replay-lockstep=off): fast would change the score"
    return "fast", ""


def _drain_socket(sock, stop, counts):
    while not stop["stop"]:
        try:
            data, _ = sock.recvfrom(65536)
        except socket.timeout:
            continue
        except OSError:
            continue
        counts["datagrams"] += 1


def _pass_commands(a, meta, out, label, toggles, rects, ticks):
    """One replay pass's command-file lines (rects, the draw log's on/off and the screenshots on the recorded ticks, the
    toggles' switches) and its segments."""
    lines = ["rects\t" + ";".join("%g,%g,%g,%g" % r for r in rects.values())]
    shot_ticks = int(a.shot_every * 60)
    for st, (t0, t1) in ticks.items():
        # (the draw log only over the recorded ticks, as live: a whole replay's frames would be hundreds of MB)
        lines.append("at\t%d\tlog\ton" % (int(t0) - 120))
        lines.append("at\t%d\tlog\toff" % (int(t1) + 30))
        for k, t in enumerate(range(int(t0), int(t1), max(60, shot_ticks))):
            lines.append("at\t%d\tshot\t%s" % (t, (out / "shots" / ("%s_%s_%03d.png" % (label or "replay", st, k))).as_posix()))
    segs = [["s0 (start)", -1]]
    first_tick = min((t[0] for t in ticks.values()), default=0)
    for i, tg in enumerate(toggles):
        tick = int(first_tick + tg["t"] * 60)
        lines.append("at\t%d\tswitch\t%s=%s" % (tick, tg["name"], tg["value"]))
        segs.append(["s%d %s=%s" % (i + 1, tg["name"], tg["value"]), tick])
    return lines + list(getattr(a, "extra_cmds", ())), segs  # (extra_cmds: tools/belt_playback_clip.py's burst)


def _log_has(path, key, start=0):
    """The first line of a draw log from byte `start` that has the key `key` (parsed), else None."""
    import belt_truth_run as R
    try:
        with open(path, "rb") as f:
            f.seek(start)
            for line in f.read().decode("utf-8", "replace").splitlines():
                d = R.log_line_with(line, key)
                if d is not None:
                    return d
    except OSError:
        pass
    return None


NO_FOCUS = "[display]\n\nwindow/size/no_focus=true\n"


@contextlib.contextmanager
def no_focus(on, client=None):
    """--no-focus: the client started inside opens its window without taking the focus. Godot has no option for it, only
    a project setting, so client/override.cfg has it meanwhile (somebody else's one is left alone: refused)."""
    cfg = (pathlib.Path(client) if client else ROOT / "client") / "override.cfg"
    if not on:
        yield
        return
    if cfg.exists() and cfg.read_text(encoding="utf-8") != NO_FOCUS:
        raise SystemExit("--no-focus: %s exists already" % cfg)
    cfg.write_text(NO_FOCUS, encoding="utf-8", newline="\n")
    try:
        yield
    finally:
        cfg.unlink(missing_ok=True)


def replay_once(a, fx_dir, meta, out, client_args, toggles, label=""):
    """One replay in a client of its own (--session per-run, or a side that shares with nobody)."""
    with no_focus(getattr(a, "no_focus", False)):
        return replay_session(a, fx_dir, meta, [{"out": out, "label": label, "live": [], "args": client_args}],
                              client_args, toggles)[0]


def replay_session(a, fx_dir, meta, passes, launch_args, toggles, plan_text=""):
    """Replays the fixture once per pass, in ONE windowed client: passes [{"out", "label", "live", "args"}]. The client
    starts with `launch_args` (and the recording's); each pass after the first applies its live switches
    (`switch <id>=on|off|default`) and starts the recording again from its first frame in the same client (the truth
    commands `newlog` and `restart`: the draw log and sends log of a pass are files of its own, the world is reset by the
    welcome that comes round again, as a new client's first). A pass of one is a plain replay. Returns each pass's
    report (the table as `R.analyze` scores it, requests, asks)."""
    import belt_truth_run as R
    import test_profile
    shared = len(passes) > 1
    out = pathlib.Path(passes[0]["out"])
    out.mkdir(parents=True, exist_ok=True)
    info = meta["run"]
    rects = {k: tuple(v) for k, v in (info.get("rects") or {n: r[1] for n, r in T.REGIONS.items()}).items()}
    stations = info.get("stations", {})
    ticks = meta.get("ticks", {})
    cmd_file = out / "client_cmd.txt"
    lines0, segs0 = _pass_commands(a, meta, out, passes[0]["label"], toggles, rects, ticks)
    live0 = ["switch\t%s=%s" % s for s in passes[0].get("live", [])]
    cmd_file.write_text("\n".join(live0 + lines0) + "\n", encoding="utf-8")
    cfg = out / "settings.cfg"
    frames = read_frames(fx_dir / "stream.bin.frames")
    client_args = list(launch_args)
    pace, pace_why = replay_pace(a, fx_dir, client_args + list(meta.get("client_args", [])))
    # (fast: the window uncapped unless --fps-cap is given; recorded: replay_cap as before)
    cap = (a.fps_cap or 0) if pace == "fast" else replay_cap(a.fps_cap, len(frames))
    import frame_cap
    info["fps_cap_choice"] = "%s; %s pace; measured at the recording's own frames" % (frame_cap.choose(
        "replay", cap if cap or a.fps_cap is not None else "auto").text(), pace)
    if (fx_dir / "settings.cfg").exists():
        # (the recording's settings, but this replay's frame cap: what is measured is the recorded frames)
        text = (fx_dir / "settings.cfg").read_text(encoding="utf-8")
        kept = [l for l in text.splitlines() if not l.startswith("fps_cap=")]
        i = kept.index("[graphics]") + 1 if "[graphics]" in kept else 0
        kept[i:i] = ["fps_cap=%d" % cap] if cap else []
        cfg.write_text("\n".join(kept) + "\n", encoding="utf-8")
    else:
        R.settings(cfg, meta.get("window", "1600x900"), meta.get("profile_choice", "bare") == "bare", cap)
    profile = test_profile.for_tool(meta.get("profile_choice", "bare"), ROOT, allow_no_zenith_pack=getattr(a, "allow_no_zenith_pack", False))
    log_file = out / "client_draw.jsonl"
    sends = out / "sends.jsonl"
    args = [R.godot_exe(a.godot), "--fixed-fps", str(FIXED_FPS), "--path", str(ROOT / "client"), "--audio-driver", "Dummy",
            "--log-file", str((out / "godot.log").resolve()), "--",
            "--factorio-port=%d" % R.PORTS[0], "--port=%d" % R.CLIENT_PORT, "--settings-file=%s" % cfg,
            *profile["args"], "--camera=0,85,%.2f,ortho" % (float(meta.get("size", 16.0)) / 0.65), "--sky=@0",
            "--server-first=off", "--belt-truth-log=%s" % log_file.as_posix(),
            "--belt-truth-rect=%s" % ";".join("%g,%g,%g,%g" % r for r in rects.values()),
            "--belt-truth-cmd=%s" % cmd_file.as_posix(), "--udp-trace=%s" % (out / "udp.jsonl").as_posix(),
            "--belt-replay=%s" % (fx_dir / "stream.bin").as_posix(), "--belt-replay-log=%s" % sends.as_posix(), "--belt-replay-fps=%d" % FIXED_FPS,
            *(["--belt-replay-pace=fast"] if pace == "fast" else []),
            *R.with_spike_log_args(list(meta.get("client_args", [])) + client_args, out, getattr(a, "spike_log", "on"))]
    (out / "client_cmd_line.txt").write_text(" ".join(args), encoding="utf-8")
    lock = R.WindowLock(owner="tools/belt-fixture", wait=a.lock_wait)
    lock.acquire()
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("127.0.0.1", R.PORTS[0]))
    sock.settimeout(0.5)
    stop, counts = {"stop": False}, collections.Counter()
    th = threading.Thread(target=_drain_socket, args=(sock, stop, counts), daemon=True)
    th.start()
    client = None
    walls, sends_of, logs_of, outs_of = [], [], [], []
    limit = max(sum(f[1] for f in frames), len(frames) / max(1, cap or 240)) * 1.5 + a.join_timeout
    t_session = time.time()
    try:
        client = R.owner_game.open_window(args, cwd=str(ROOT), stdout=open(out / "client.out", "w", encoding="utf-8", errors="replace"),
                                  stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, **R.low_priority(a))
        R.limit_cpus(client, getattr(a, "affinity", 0))
        print("[%s] replay of %s: %d frames (%.0f s recorded), pace %s%s, the window capped at %s fps (about %.0f s), "
              "below-normal priority %s, job lockstep %s%s" % (
                  passes[0]["label"], meta["name"], len(frames), sum(f[1] for f in frames), pace,
                  (" (fast asked, not used: %s)" % pace_why) if pace_why else "", cap or "no",
                  max(sum(f[1] for f in frames), len(frames) / max(1, cap or 240)) if pace == "recorded" else 0,
                  "on" if R.low_priority(a) else "off",
                  "on" if lockstep(fx_dir, client_args + list(meta.get("client_args", []))) else
                  "OFF (a fixture recorded before stream.bin.jobs, or --belt-replay-lockstep=off: replays vary more)",
                  ("; %d passes in this one client (--session shared)" % len(passes)) if shared else ""), flush=True)
        for k, p in enumerate(passes):
            pout = pathlib.Path(p["out"])
            pout.mkdir(parents=True, exist_ok=True)
            psends = sends if k == 0 else pout / "sends.jsonl"
            plog = log_file if k == 0 else pout / "client_draw.jsonl"
            t0 = time.time()
            if k > 0:
                lines, segs = _pass_commands(a, meta, pout, p["label"], toggles, rects, ticks)
                cmds = ["newlog\t%s" % plog.as_posix()] + ["switch\t%s=%s" % s for s in p.get("live", [])] + lines + \
                       ["restart\t%s" % psends.as_posix()]
                (pout / "client_cmd.txt").write_text("\n".join(cmds) + "\n", encoding="utf-8")
                with open(cmd_file, "a", encoding="utf-8") as f:
                    f.write("\n".join(cmds) + "\n")
                print("[%s] pass %d of %d: live %s, the recording again from its first frame" % (
                    p["label"], k + 1, len(passes), " ".join("%s=%s" % s for s in p.get("live", [])) or "(none)"), flush=True)
                got = None
                while got is None:
                    got = _log_has(plog, "restart")
                    if got is None:
                        if client.poll() is not None:
                            raise SystemExit("FAIL: the client stopped before the pass restarted: see %s" % (out / "client.out"))
                        if time.time() - t0 > 60:
                            raise SystemExit("FAIL: the client didn't answer `restart` in 60 s")
                        time.sleep(0.5)
                if not got.get("restart"):
                    raise SystemExit("FAIL: the client can't restart the replay (no --belt-replay, or an older client): "
                                     "run with --session per-run")
            else:
                segs = segs0
            while True:
                _, done = read_sends(psends)
                if done:
                    break
                if client.poll() is not None:
                    raise SystemExit("FAIL: the client stopped during the replay: see %s" % (out / "client.out"))
                if time.time() - t0 > limit:
                    raise SystemExit("FAIL: the replay didn't finish in %.0f s" % limit)
                time.sleep(1.0)
            time.sleep(1.0)
            walls.append(time.time() - (t_session if k == 0 else t0))
            sends_of.append(psends)
            logs_of.append(plog)
            outs_of.append((pout, segs))
    finally:
        if client is not None and client.poll() is None:
            subprocess.run(["taskkill", "/F", "/T", "/PID", str(client.pid)], capture_output=True)
            try:
                client.wait(timeout=20)
            except subprocess.TimeoutExpired:
                pass
        stop["stop"] = True
        th.join(timeout=2)
        sock.close()
        lock.release()
    results = []
    for k, (p, (pout, segs)) in enumerate(zip(passes, outs_of)):
        run = dict(info)
        run["truth_dir"] = str(fx_dir)
        # (a replay's own wall clock measures nothing: the gate is the recording's)
        run["recorded_validity"] = {st: (meta.get("validity") or {}).get(st) or {
            "ups": None, "fps": None, "why": [], "note": "recorded before the validity gate: unknown, record it again"}
            for st in stations}
        run["segments"] = segs
        run["label"] = p["label"]
        run["client_args"] = list(p.get("args", client_args))
        run["udp_trace"] = str(out / "udp.jsonl")
        run["godot_log"] = str(out / "godot.log")
        run["session"] = ({"mode": "shared", "pass": k + 1, "of": len(passes), "first_pass": str(out.name),
                           "live": [list(s) for s in p.get("live", [])], "client_started_once": True, "plan": plan_text,
                           "fixture": True} if shared else {"mode": "per-run", "fixture": True})
        if (out / "spikes.log").exists():
            run["spike_log"] = str((out / "spikes.log").resolve())
        (pout / "run.json").write_text(json.dumps(run, indent=1))
        res = R.analyze(pout, a, quiet=True)
        live_sends, _ = read_sends(fx_dir / "stream.bin.sends.jsonl")
        rep_sends, done = read_sends(sends_of[k])
        hi = max(rep_sends) if rep_sends else None
        lo = min(rep_sends) if rep_sends else None
        res["requests"] = request_table(live_sends, rep_sends, lo, hi)
        live_asks = read_asks(fx_dir / "stream.bin.sends.jsonl")
        res["asks"] = ask_differences(live_asks, read_asks(sends_of[k]))
        res["asks_checked"] = live_asks is not None
        res["new_belt_requests"] = new_belt_requests(res["requests"])
        res["replay"] = {"pace": pace, "wall_s": round(walls[k], 1), "done": done, "socket_datagrams": counts["datagrams"],
                         "session": res.get("session")}
        (pout / "report.json").write_text(json.dumps(res, indent=1, default=str))
        results.append(res)
    return results


def fixture_main(a):
    import belt_truth_run as R
    fx_dir = fixture_path(a.fixture)
    bad = check_fixture(fx_dir)
    if bad:
        raise SystemExit("fixture %s: %s" % (fx_dir, "; ".join(bad)))
    meta = json.loads((fx_dir / "fixture.json").read_text(encoding="utf-8"))
    if a.bridge:
        raise SystemExit("--bridge: a fixture's bridge stream is fixed (recorded); bridge switches are judged live")
    toggles = [tg for tg in a.toggles]
    if any(tg["target"] == "bridge" for tg in toggles):
        raise SystemExit("--toggle ...:bridge:...: the bridge can't be switched in a replay; judge it live")
    print(describe(fx_dir))
    print(JUDGES + "\n" + CANNOT)
    warns = warnings_for(meta)
    for w in warns:
        print("WARNING: " + w)
    base = pathlib.Path(a.out) if a.out else runs_dir() / time.strftime("replay-%s-%%Y%%m%%d-%%H%%M%%S" % meta["name"])
    sets = [("A", a.compare[0]), ("B", a.compare[1])] if a.compare else [("", "")]
    import shlex
    import belt_truth_session as S
    jobs = [("%s%d" % (lab or "r", i + 1), lab, sw) for lab, sw in sets for i in range(max(1, a.repeat))]
    mode, why = R.session_mode(a, len(jobs))
    pl = S.plan([(n, shlex.split(sw)) for n, _, sw in jobs], mode, extra=a.client_arg, hello=False)
    text = S.describe(pl)
    if why and mode == "per-run" and getattr(a, "session", "shared") != "per-run":
        text.append("  (%s: every replay starts its own client)" % why)
    session_text = "\n".join(text)
    print(session_text, flush=True)
    done = {}
    for g in pl["groups"]:
        if len(g) == 1 or mode == "per-run":
            for i in g:
                n, lab, sw = jobs[i]
                done[n] = replay_once(a, fx_dir, meta, base / n, shlex.split(sw) + a.client_arg, toggles, n)
            continue
        sub = S.plan([(jobs[i][0], shlex.split(jobs[i][2])) for i in g], "shared", extra=a.client_arg, hello=False)
        passes = [{"out": base / jobs[i][0], "label": jobs[i][0], "live": p["live"],
                   "args": shlex.split(jobs[i][2]) + a.client_arg} for i, p in zip(g, sub["passes"])]
        with no_focus(getattr(a, "no_focus", False)):
            for i, res in zip(g, replay_session(a, fx_dir, meta, passes, sub["common"], toggles, session_text)):
                done[jobs[i][0]] = res
    reports = {}
    for n, lab, sw in jobs:
        reports.setdefault(lab, []).append(done[n])
    live = json.loads((fx_dir / "live_report.json").read_text())
    print("\n" + "=" * 100)
    print("fixture %s, replayed in a window (no server: the recorded bridge stream, scored against the recorded game)" % meta["name"])
    print(session_text)
    print(C.gates_text())
    for w in warns:
        print("WARNING: " + w)
    for lab, reps in reports.items():
        for i, res in enumerate(reps):
            print("\n%sreplay %d%s:" % ("%s: %s, " % (lab, dict(sets)[lab] or "(no switches)") if lab else "", i + 1,
                                         " (%.0f s)" % res["replay"]["wall_s"]))
            print(C.format_table(res["rows"]))
            for st, s in res["stations"].items():
                for k, v in s["evidence"].items():
                    if k != "game_ups":
                        print("  %s %s: %s" % (st, k, v))
        if len(reps) > 1:
            print("\n" + format_spread(spread(reps), len(reps)))
        print("\n" + format_requests(reps[-1]["requests"]))
    print("\nthe live run this fixture was recorded from (window, real Factorio):")
    print(C.format_table(live["rows"]))
    print("\n" + format_vs_live(compare_live(live["rows"], reports[sets[0][0]])))
    if a.compare:
        print("\n" + format_sides(compare_sides(reports["A"], reports["B"]), len(reports["A"]), len(reports["B"])))
    print("\n" + JUDGES + "\n" + CANNOT)
    invalid = []
    for lab, reps in reports.items():
        side = ("%s: " % lab) if lab else ""
        for i, res in enumerate(reps):
            if res.get("pass") is None or not res.get("valid", True):
                invalid.append("%sreplay %d: recorded run lagged (the game or the client was too slow)" % (side, i + 1))
            for d in res.get("asks") or []:
                invalid.append("%sreplay %d: %s" % (side, i + 1, d))
            if res.get("new_belt_requests"):
                print("WARNING: %sreplay %d asked the bridge for belt re-reads the recorded client didn't (%s): the "
                      "replay answers none, so what those answers would have corrected is drawn uncorrected; if the "
                      "change under test relies on them, judge it live" % (side, i + 1, ", ".join(
                          "%s +%d" % kv for kv in sorted(res["new_belt_requests"].items()))))
            if not res.get("asks_checked"):
                print("note: %sreplay %d: this fixture's log predates whole hello/bfar sends; what the client asked for "
                      "was not compared (record it again)" % (side, i + 1))
    cmp_gate = None
    if a.compare:
        rep_a, rep_b = reports["A"][-1], reports["B"][-1]
        cmp_gate = C.compare_regressions(rep_a["rows"], rep_b["rows"],
                                         valid_a=rep_a.get("valid", True) and not invalid,
                                         valid_b=rep_b.get("valid", True) and not invalid)
        print("\n" + C.format_compare_summary(cmp_gate, "A", "B"))
    for d in invalid:
        print("INVALID: " + d)
    if invalid:
        print("*** INVALID FIXTURE RESULT — DO NOT TREAT AS PASS: "
              "the client asked the bridge for a different stream or the recorded run lagged; judge live "
              "(python tools/belt_truth.py --compare ...) ***")
    last = reports[sets[-1][0]][-1]
    if invalid:
        verdict = "INVALID"
    elif cmp_gate is not None:
        verdict = cmp_gate["status"]
    else:
        verdict = "PASS" if last["pass"] else "FAIL"
    print("RESULT: %s (window replay of fixture %s, no Factorio; not in game)" % (verdict, meta["name"]))
    (base / "summary.json").write_text(json.dumps({"fixture": meta["name"], "session": session_text, "warnings": warns, "invalid": invalid,
                                                   "compare_gate": cmp_gate,
                                                   "reports": {k: [{"rows": r["rows"], "requests": r["requests"],
                                                                    "replay": r["replay"], "asks": r.get("asks")}
                                                                   for r in v] for k, v in reports.items()},
                                                   "live": live["rows"]}, indent=1, default=str))
    if invalid:
        return 2
    if cmp_gate is not None:
        return cmp_gate["exit_code"]
    return 0 if last["pass"] else 1
