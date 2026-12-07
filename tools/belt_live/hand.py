#!/usr/bin/env python3
"""Inserters' swings against belts, one record a swing (belt/hand-puts), on a scratch headless Factorio 2.1 server:

    python tools/belt_live/hand.py run [--ticks 4800] [--out <dir>]         build scenes/hand.lua, record, analyse
    python tools/belt_live/hand.py real --save <save.zip> --area x0,y0,x1,y1 [--ticks 36000] [--out <dir>]
                                                                             a COPY of a save: its inserters at belts
    python tools/belt_live/hand.py analyse <dir>                             analyse a run again
    python tools/belt_live/hand.py stream [--ticks 4500] [--out <dir>]       the scene with the bridge and `/f3d-bs hand_puts
                                                                             on`, a stand-in client saying `hp`: its `hsw`
                                                                             records against what the game did
    python tools/belt_live/hand.py compare <dir> [--fixture <file>]          that comparison again (and a small fixture)
    python tools/belt_live/hand.py cost                                      the reads' costs (game profiler, 20,000 calls)

scenes/hand_rec.lua writes hand.txt: an I line an inserter, then U (the first read with an item in the hand, with the
leg left by the bridge's own sum from where the hand is), C (count changed), D (the first read with the hand empty, the
items new on its drop belt) and G (gone); in a scene run also the hand every tick (T). The analysis asks of every put:
did the item land on the tick the pickup read said (U tick + leg left), on which lane and where, and if not, how late
and why. Ports 37640 / 37641 on 127.0.0.1 (F3D_DET_PORTS), its own data folder (art-src/belt-hand/det). Published Lua
API only; the recording runs fast-forward (its ticks are the game's own)."""
from __future__ import annotations

import argparse
import collections
import json
import math
import os
import pathlib
import shutil
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import det  # noqa: E402

PORTS = [int(v) for v in os.environ.get("F3D_DET_PORTS", "37640,37641").split(",")]
det.GAME_PORT, det.RCON_PORT = PORTS[0], PORTS[1]
det.BASE = det.ROOT / "art-src" / "belt-hand" / "det"
det.DATA = det.BASE / "data"
det.STATE = det.BASE / "server.json"
REC = (HERE / "scenes" / "hand_rec.lua").read_text(encoding="utf-8")

COST = r"""
local i = E.p_fast
local b = i.drop_target
local line = b.get_transport_line(2)
local N = 20000
local out = {}
local function time(name, f)
  local p = helpers.create_profiler()
  for k = 1, N do f(k) end
  p.stop()
  p.divide(N)
  out[#out + 1] = {"", name, ": ", p, "\n"}
end
local x
time("empty loop", function() end)
time("held_stack.valid_for_read", function() x = i.held_stack.valid_for_read end)
time("held_stack: valid, name, count, quality", function() local h = i.held_stack if h.valid_for_read then x = h.name x = h.count x = h.quality end end)
time("held_stack_position", function() x = i.held_stack_position end)
time("status", function() x = i.status end)
time("pickup_target", function() x = i.pickup_target end)
time("drop_target", function() x = i.drop_target end)
time("valid", function() x = i.valid end)
time("#line (the drop lane's count)", function() x = #line end)
time("drop lane get_detailed_contents", function() x = line.get_detailed_contents() end)
time("today's hand poll: held_stack + held_stack_position + status", function() local h = i.held_stack x = h.valid_for_read and h.count x = i.held_stack_position x = i.status end)
local msg = {""}
for _, o in ipairs(out) do msg[#msg + 1] = o end
rcon.print(msg)
return "done"
"""


def start_recorder(s, surface, area, full):
    s.lua("V.h_surface = '%s' V.h_area = %s V.h_file = 'hand.txt' V.h_full = %s V.h_list = nil" % (surface, area, "true" if full else "false"))
    s.lua("every(1, [=[" + det.one_line(REC) + "]=])")


def finish(s, out, ticks, speed):
    t0 = s.tick()
    s.lua("game.speed = %g" % speed)
    deadline = time.time() + ticks / 60.0 * 4 + 300
    while s.tick() < t0 + ticks:
        if time.time() > deadline:
            raise SystemExit("the game did not reach the tick")
        time.sleep(0.5)
    s.lua("game.tick_paused = true")
    time.sleep(0.5)
    shutil.copyfile(det.DATA / "script-output" / "hand.txt", out / "hand.txt")
    (out / "marks.json").write_text(s.lua("return helpers.table_to_json(D.marks)"))


def run(a):
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    s = det.Server()
    try:
        s.start(fresh=True)
        s.lua("game.speed = 1")
        s.lua("surface(true)")
        s.lua(det.HELPERS)
        s.lua("P = %s" % (a.params or "{}"))
        (out / "info.json").write_text(s.lua((HERE / "scenes" / "hand.lua").read_text(encoding="utf-8")))
        start_recorder(s, "det", "{{-40, -10}, {40, 600}}", True)
        finish(s, out, a.ticks, a.speed)
        if a.cost:
            (out / "costs.txt").write_text(s.cmd("/sc __belt-det__ RUN([==[" + det.one_line(COST) + "]==])", timeout=120))
            print((out / "costs.txt").read_text())
    finally:
        s.stop()
    analyse(out)


def real(a):
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    copy = det.BASE / "real-copy.zip"
    det.BASE.mkdir(parents=True, exist_ok=True)
    shutil.copy2(a.save, copy)
    s = det.Server()
    try:
        s.start(save=str(copy))
        s.lua("game.speed = 1")
        x0, y0, x1, y1 = [float(v) for v in a.area.split(",")]
        start_recorder(s, a.surface, "{{%g, %g}, {%g, %g}}" % (x0, y0, x1, y1), False)
        (out / "info.json").write_text(json.dumps({"real": True, "area": [x0, y0, x1, y1], "ticks": a.ticks}))
        finish(s, out, a.ticks, a.speed)
    finally:
        s.stop()
        copy.unlink(missing_ok=True)
    analyse(out)


# ------------------------------------------------------------------ the bridge's records against the game
def stream(a):
    """The scene with the bridge loaded and `/f3d-bs hand_puts on`, a stand-in client whose hello says `hp`: its `hsw`
    records (belt_sim_hand.lua) against what the recorder saw the game do."""
    import socket
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    det.BRIDGE_UDP = PORTS[1] + 1
    s = det.Server()
    recs, kinds, nbytes = [], collections.Counter(), collections.Counter()
    try:
        s.start(fresh=True)
        s.lua("game.speed = 1")
        s.lua("surface(true)")
        s.lua(det.HELPERS)
        s.lua("P = %s" % (a.params or "{}"))
        (out / "info.json").write_text(s.lua((HERE / "scenes" / "hand.lua").read_text(encoding="utf-8")))
        print('surface ->', s.cmd('/sc __factorio-3d-bridge__ settings.global["f3d-surface"] = {value = "det"} rcon.print(settings.global["f3d-surface"].value)').strip()[:200])
        for c in ["/f3d-bs hand_puts on"] + a.rcon:
            print(c, "->", s.cmd(c).strip()[:120])
        start_recorder(s, "det", "{{-40, -10}, {40, 600}}", True)
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.bind(("127.0.0.1", 0))
        sock.settimeout(0.02)
        to = ("127.0.0.1", det.BRIDGE_UDP)
        hello = {"t": "hello", "v": 1, "sid": "hand-stream", "w": 0, "bl": 1, "bs": 1, "hp": 1}
        view = [{"t": "focus", "x": 6 * 256, "y": a.focus_y * 256, "r": 64}, {"t": "bfar", "r": 0, "n": a.near, "m": 0}]

        def say(m):
            sock.sendto(json.dumps(m).encode(), to)

        say(hello)
        t0 = s.tick()
        last, welcomed = 0.0, False
        deadline = time.time() + a.ticks / 60.0 * 3 + 120
        while time.time() < deadline:
            now = time.time()
            if now - last > 1.0:
                last = now
                say(hello)
                for m in view:
                    say(m)
                if s.tick() >= t0 + a.ticks:
                    break
            try:
                data, _ = sock.recvfrom(70000)
            except (socket.timeout, ConnectionError):
                continue
            for part in data.split(b"\n"):
                if not part.startswith(b"{"):
                    kinds["(binary)"] += 1
                    continue
                try:
                    m = json.loads(part)
                except ValueError:
                    continue
                t = m.get("t")
                kinds[t] += 1
                nbytes[t] += len(part)
                if t == "welcome" and not welcomed:
                    welcomed = True
                    hello["w"] = 1
                    say(hello)
                    for v in view:
                        say(v)
                elif t == "hsw":
                    l = m["l"]
                    for i in range(0, len(l), 11):
                        recs.append([m["k"]] + l[i:i + 11])
        s.lua("game.tick_paused = true")
        time.sleep(0.5)
        shutil.copyfile(det.DATA / "script-output" / "hand.txt", out / "hand.txt")
        (out / "marks.json").write_text(s.lua("return helpers.table_to_json(D.marks)"))
        (out / "counts.txt").write_text(s.cmd("/f3d-bs counts") + " | " + s.cmd(
            "/c __factorio-3d-bridge__ local f = storage.f3d local c = f.character rcon.print(helpers.table_to_json({surface = c and c.valid "
            "and c.surface.name, x = c and c.valid and c.position.x, y = c and c.valid and c.position.y, focus = f.focus, "
            "setting = settings.global['f3d-surface'].value, hp = f.client and f.client.hp, r = f.bs and f.bs.r}))"))
    finally:
        s.stop()
    (out / "hsw.json").write_text(json.dumps({"records": recs, "messages": dict(kinds), "bytes": dict(nbytes)}))
    stream_compare(out)


def stream_compare(d, fixture=None):
    d = pathlib.Path(d)
    info = json.loads((d / "info.json").read_text())
    got = json.loads((d / "hsw.json").read_text())
    ins, ev, traj, pk = load(d)
    names = {u: n for n, u in info.get("rows", [])}
    marks = json.loads((d / "marks.json").read_text())
    low = [(m[0], m[0] + 400) for m in marks if m[1] == "brownout"]
    by = collections.defaultdict(list)
    for r in got["records"]:
        by[r[2]].append(r)
    lines = ["messages %s" % got["messages"], "bytes %s" % got["bytes"], ""]
    tot = collections.Counter()
    truth_puts, truth_takes = [], []
    for u in sorted(ins, key=lambda v: names.get(v, str(v))):
        h, rs = ins[u], by.get(u, [])
        sw = swings(ev.get(u, []))
        first = rs[0][0] if rs else None
        if h["dt"] in BELTS:
            err, kinds = collections.Counter(), collections.Counter(r[1] for r in rs)
            unseen = seen = 0
            ahead = []
            for U, C, D, M in sw:
                fd = first_drop(U, C, D)
                if first is None or U[1] < first or not fd:
                    continue
                for it in fd[1][:1]:
                    truth_puts.append([u, fd[0], it[0], it[2], it[1], U[2]])
                mine = [r for r in rs if r[1] == 1 and U[1] <= r[3] <= fd[0]]
                if not mine:
                    unseen += 1
                    continue
                seen += 1
                r = mine[-1]
                e = fd[0] - (r[3] + r[7])
                in_low = any(a <= U[1] <= b for a, b in low)
                on_time = fd[0] == U[1] + U[7]
                key = "free lane" if on_time and not in_low else ("brownout" if in_low else "held up")
                err[(key, e if abs(e) <= 3 else (4 if e > 0 else -4))] += 1
                tot[(key, "exact" if e == 0 else "within 1" if abs(e) == 1 else "off by more")] += 1
                ahead.append(fd[0] - r[0])
            tot["swings unseen"] += unseen
            tot["swings told"] += seen
            lines.append("%-14s %-22s %s: %d swings told, %d unseen; landing tick - forecast %s; record sent ticks ahead min %s; records %s" % (
                names.get(u, u), h["kind"], h["q"], seen, unseen, dict(sorted(err.items())), min(ahead) if ahead else "-", dict(kinds)))
        elif h["pt"] in BELTS:
            takes = [U for U, C, D, M in sw if first is not None and U[1] >= first]
            tk = [r for r in rs if r[1] == 2]
            hit = sum(1 for U in takes if any(r[3] - r[7] < U[1] <= r[3] for r in tk))
            for U in takes:
                truth_takes.append([u, U[1], U[2]])
            tot["takes"] += len(takes)
            tot["takes told"] += hit
            lines.append("%-14s %-22s %d takes, %d inside a TAKE record's window (%d records)" % (names.get(u, u), h["kind"], len(takes), hit, len(tk)))
    head = ["swings told %d, unseen %d; takes %d, told %d" % (tot["swings told"], tot["swings unseen"], tot["takes"], tot["takes told"])]
    for key in ("free lane", "held up", "brownout"):
        n = sum(v for k, v in tot.items() if isinstance(k, tuple) and k[0] == key)
        if n:
            head.append("  %-10s %5d swings: forecast exact %5.1f%%, within a tick %5.1f%%, off by more %5.1f%%" % (
                key, n, 100.0 * tot[(key, "exact")] / n, 100.0 * tot[(key, "within 1")] / n, 100.0 * tot[(key, "off by more")] / n))
    text = "\n".join(head + [""] + lines)
    (d / "stream.txt").write_text(text, encoding="utf-8")
    print(text[:7000])
    if fixture:
        t0 = min(r[0] for r in got["records"])
        t1 = t0 + 900
        fx = {"about": "hsw records of the bridge (belt_sim_hand.lua, /f3d-bs hand_puts on) on tools/belt_live/scenes/hand.lua, Factorio 2.1 "
                       "headless, with what the game did (tools/belt_live/hand.py compare --fixture). records: [sent tick, kind, unit, tick, item, "
                       "count, quality, ticks, belt, line, place, since pickup]; puts: [unit, tick the first item was on the belt, line, place "
                       "(1/256), unique id, hand count]; takes: [unit, the first read with the item in the hand, count].",
              "inserters": {str(u): {"row": names.get(u, ""), "name": h["kind"], "quality": h["q"], "x": h["x"], "y": h["y"],
                                     "pickup": [h["ppx"], h["ppy"]], "drop": [h["dpx"], h["dpy"]], "pickup_belt": h["pu"] if h["pt"] in BELTS else 0,
                                     "drop_belt": h["du"] if h["dt"] in BELTS else 0} for u, h in ins.items()},
              "records": [r for r in got["records"] if r[0] <= t1],
              "puts": [q for q in truth_puts if t0 <= q[1] <= t1 + 60], "takes": [t for t in truth_takes if t0 <= t[1] <= t1]}
        pathlib.Path(fixture).parent.mkdir(parents=True, exist_ok=True)
        pathlib.Path(fixture).write_text(json.dumps(fx, separators=(",", ":")), encoding="utf-8")
        print("fixture:", fixture, pathlib.Path(fixture).stat().st_size, "bytes")


# ------------------------------------------------------------------ analysis
def leg_left(h, hx, hy):
    def part(way, speed):
        return max(1, math.ceil(way / speed - 1 - 1e-6))
    dx, dy = hx - h["x"], hy - h["y"]
    a, r = math.atan2(dy, dx) / (2 * math.pi), math.hypot(dx, dy)
    da = math.atan2(h["dpy"] - h["y"], h["dpx"] - h["x"]) / (2 * math.pi)
    dr = math.hypot(h["dpx"] - h["x"], h["dpy"] - h["y"])
    t = da - a
    t -= math.floor(t + 0.5)
    return max(part(abs(t), h["rs"]), part(abs(dr - r), h["es"]))


def load(d):
    ins, ev, traj, pk = {}, collections.defaultdict(list), collections.defaultdict(dict), {}
    for line in (d / "hand.txt").read_text().splitlines():
        p = line.split()
        if not p:
            continue
        k = p[0]
        if k == "I":
            ins[int(p[1])] = {"u": int(p[1]), "kind": p[2], "x": float(p[3]), "y": float(p[4]), "ppx": float(p[5]), "ppy": float(p[6]),
                              "dpx": float(p[7]), "dpy": float(p[8]), "rs": float(p[9]), "es": float(p[10]), "q": p[11],
                              "pu": int(p[12]), "du": int(p[13]), "pt": p[14], "dt": p[15]}
        elif k == "U":
            ev[int(p[2])].append(("U", int(p[1]), int(p[3]), p[4], p[5], float(p[6]), float(p[7]), int(p[8]), int(p[9]), int(p[10])))
        elif k == "C":
            n = int(p[7]) if len(p) > 7 else 0
            items = [(int(p[8 + 4 * j]), int(p[9 + 4 * j]), int(p[10 + 4 * j]), int(p[11 + 4 * j])) for j in range(n)]
            ev[int(p[2])].append(("C", int(p[1]), int(p[3]), items, float(p[4]) if len(p) > 4 else 0.0, float(p[5]) if len(p) > 5 else 0.0))
        elif k == "D":
            n = int(p[4])
            items = [(int(p[5 + 4 * j]), int(p[6 + 4 * j]), int(p[7 + 4 * j]), int(p[8 + 4 * j])) for j in range(max(n, 0))]
            ev[int(p[2])].append(("D", int(p[1]), int(p[3]), n, items))
        elif k == "M":
            ev[int(p[2])].append(("M", int(p[1]), int(p[3]), float(p[4]), float(p[5]), int(p[6]), int(p[7])))
        elif k == "G":
            ev[int(p[2])].append(("G", int(p[1])))
        elif k == "T":
            traj[int(p[2])][int(p[1])] = (int(p[3]), float(p[4]), float(p[5]), int(p[6]))
        elif k == "K":
            pk.setdefault((int(p[2]), int(p[1])), {})[int(p[3])] = [(int(p[5 + 2 * j]), int(p[6 + 2 * j])) for j in range(int(p[4]))]
    return ins, ev, traj, pk


BELTS = ("transport-belt", "underground-belt", "splitter")


def swings(evs):
    """[[U event, [C...], D event or None, M event or None]]"""
    out, cur = [], None
    for e in evs:
        if e[0] == "U":
            cur = [e, [], None, None]
            out.append(cur)
        elif e[0] == "C" and cur:
            cur[1].append(e)
        elif e[0] == "M" and cur and cur[3] is None:
            cur[3] = e
        elif e[0] == "D" and cur:
            cur[2] = e
            cur = None
    return out


def first_drop(U, C, D):
    """(tick, [(line, uid, pos, count)], the later drops' ticks) of a swing's first item(s) on the belt, or None."""
    drops = [(c[1], c[3]) for c in C if c[3]]
    if D and D[3] > 0:
        drops.append((D[1], D[4]))
    if not drops:
        return None
    return drops[0][0], drops[0][1], [t for t, _ in drops[1:]]


def analyse(d):
    d = pathlib.Path(d)
    info = json.loads((d / "info.json").read_text())
    ins, ev, traj, pk = load(d)
    names = {u: n for n, u in info.get("rows", [])}
    marks = json.loads((d / "marks.json").read_text()) if (d / "marks.json").is_file() else []
    low = [(m[0], m[0] + 400) for m in (marks if isinstance(marks, list) else []) if m[1] == "brownout"]
    lines = []

    def P(*a):
        lines.append(" ".join(str(x) for x in a))

    tot = collections.Counter()
    late_by = collections.Counter()
    # (a hand already holding when the recorder started has no pickup read: its first "U" is the recorder's first tick)
    first_tick = min((e[1] for l in ev.values() for e in l), default=0)
    for u in list(ev):
        l = ev[u]
        if l and l[0][0] == "U" and l[0][1] == first_tick:
            i = next((j for j, e in enumerate(l) if e[0] == "D"), len(l) - 1)
            ev[u] = l[i + 1:]
            tot["hands holding at the start (left out)"] += 1
    held_out = tot.pop("hands holding at the start (left out)", 0)

    def pick(new, mode):
        """Of the items new on the drop belt this tick, the hand's: the one nearest its usual spot (an item coming on
        from the belt before is new on this belt the same tick)."""
        if mode is None:
            return new[0]
        return min(new, key=lambda it: (it[0] != mode[0], abs(it[2] - mode[1])))
    by_kind = collections.defaultdict(collections.Counter)
    per_ins = collections.defaultdict(collections.Counter)
    for u in sorted(ins, key=lambda v: names.get(v, str(v))):
        h = ins[u]
        sw = swings(ev.get(u, []))
        if not sw:
            tot["inserters without a swing"] += 1
            continue
        name = names.get(u, "")
        if h["dt"] in BELTS:
            # --- puts: the landing against the pickup read's prediction
            spots = collections.Counter()
            for U, C, D, M in sw:
                fd = first_drop(U, C, D)
                if fd:
                    for li, uid, pos, cnt in fd[1]:
                        spots[(li, pos)] += 1
            mode = spots.most_common(1)[0][0] if spots else None
            errs, where, states = collections.Counter(), collections.Counter(), collections.Counter()
            later = collections.Counter()
            for U, C, D, M in sw:
                # the pickup read's own forecast: that tick + the leg left from where the hand is (the bridge's sum)
                pred = U[1] + U[7]
                in_low = any(a <= U[1] <= b for a, b in low)
                fd = first_drop(U, C, D)
                if fd is None and D is None:
                    res = "still holding at the end"
                elif fd is None and D[3] < 0:
                    res = "drop end not a belt"
                elif fd is None:
                    res = "hand emptied, nothing new on the belt"
                else:
                    dt = fd[0] - pred
                    li, uid, pos, cnt = pick(fd[1], mode)
                    for t2 in fd[2]:
                        later[t2 - fd[0]] += 1
                    near = mode is not None and li == mode[0] and abs(pos - mode[1]) <= 64
                    if dt == 0 and near:
                        res = "right"
                    elif dt == 0:
                        res = "right tick, other place"
                    elif dt > 0:
                        res = "late"
                        late_by[min(dt, 600) // 1 if dt <= 3 else (10 if dt <= 10 else 60 if dt <= 60 else 600 if dt <= 600 else 9999)] += 1
                    else:
                        res = "early"
                    errs[dt] += 1
                    where[(li, pos)] += 1
                key = res + (" (brownout)" if in_low and name else "")
                states[key] += 1
                tot[res] += 1
                by_kind[h["kind"]][res] += 1
                per_ins[u][res] += 1
            if name:
                P("%-16s %-22s %s rs %.4g es %.4g full leg %d: %d puts: %s" % (name, h["kind"], h["q"], h["rs"], h["es"], sw[0][0][8], len(sw), dict(states)))
                P("    first item's landing tick - (pickup read + leg left): %s" % dict(sorted(errs.items())[:12]))
                P("    where (line, pos/256): %s; hand counts %s; the hand's later drops, ticks after the first: %s; swing began reads after the pickup read: %s" % (
                    dict(where.most_common(5)), dict(collections.Counter(U[2] for U, C, D, M in sw)), dict(sorted(later.items())[:8]),
                    dict(sorted(collections.Counter((M[1] - 1 - U[1]) if M else -1 for U, C, D, M in sw).items())[:8])))
                # the leg left, read again every tick of the swing: how far off, in and out of the brownout
                tr = traj.get(u, {})
                worst, worst_low = collections.Counter(), collections.Counter()
                for U, C, D, M in sw:
                    fd = first_drop(U, C, D)
                    if not fd or not M:
                        continue
                    for t in range(M[1], fd[0]):
                        if t in tr and tr[t][0] > 0:
                            e2 = (fd[0] - t) - leg_left(h, tr[t][1], tr[t][2])
                            (worst_low if any(a <= t <= b for a, b in low) else worst)[e2] += 1
                P("    leg left read at every tick of a swing, actual - sum: normal %s; brownout %s" % (dict(sorted(worst.items())[:8]), dict(sorted(worst_low.items())[:10])))
        elif h["pt"] in BELTS:
            # --- takes: when the pickup comes after the drop before it
            gaps = collections.Counter()
            waits = collections.Counter()
            prev_d = None
            tr = traj.get(u, {})
            for U, C, D, M in sw:
                if prev_d is not None:
                    gaps[U[1] - prev_d] += 1
                    # ticks the hand stood at its pickup end before it took
                    t, w = U[1] - 1, 0
                    while t in tr and math.hypot(tr[t][1] - h["ppx"], tr[t][2] - h["ppy"]) < 0.05 and tr[t][0] == 0:
                        w += 1
                        t -= 1
                    waits[min(w, 20)] += 1
                prev_d = D[1] if D else None
                tot["takes"] += 1
            if name:
                P("%-16s %-22s full leg %d: %d takes; pickup read - the drop before it: %s" % (name, h["kind"], sw[0][0][8], len(sw), dict(sorted(gaps.items())[:10])))
                P("    reads the empty hand stood at the belt before the take (20 = 20 or more): %s; hand counts %s" % (
                    dict(sorted(waits.items())), dict(collections.Counter(U[2] for U, C, D, M in sw))))
    puts = sum(v for k, v in tot.items() if k not in ("takes", "inserters without a swing"))
    head = ["%d inserters at belts, %d puts onto belts, %d takes from belts (%d hands holding at the start left out)" % (
        len(ins), puts, tot["takes"], held_out)]
    for k in ("right", "right tick, other place", "late", "early", "hand emptied, nothing new on the belt", "drop end not a belt", "still holding at the end"):
        if tot[k]:
            head.append("  %-40s %7d  %5.1f%%" % (k, tot[k], 100.0 * tot[k] / max(1, puts)))
    head.append("  late by (ticks: 1, 2, 3, up to 10, 60, 600, more): %s" % dict(sorted(late_by.items())))
    head.append("  inserters with a put: %d; all their puts right: %d" % (len(per_ins), sum(1 for c in per_ins.values() if c["right"] == sum(c.values()))))
    for kind, c in sorted(by_kind.items()):
        n = sum(c.values())
        head.append("  %-24s %6d puts, right %5.1f%%, late %5.1f%%" % (kind, n, 100.0 * c["right"] / n, 100.0 * c["late"] / n))
    text = "\n".join(head + [""] + lines)
    (d / "analysis.txt").write_text(text, encoding="utf-8")
    print(text[:6000])


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("run")
    p.add_argument("--ticks", type=int, default=4800)
    p.add_argument("--speed", type=float, default=30)
    p.add_argument("--params", default="")
    p.add_argument("--cost", action="store_true")
    p.add_argument("--out", default=str(det.ROOT / "art-src" / "belt-hand" / "run"))
    p = sub.add_parser("real")
    p.add_argument("--save", required=True)
    p.add_argument("--surface", default="nauvis")
    p.add_argument("--area", required=True)
    p.add_argument("--ticks", type=int, default=36000)
    p.add_argument("--speed", type=float, default=30)
    p.add_argument("--out", default=str(det.ROOT / "art-src" / "belt-hand" / "real"))
    p = sub.add_parser("analyse")
    p.add_argument("dir")
    p = sub.add_parser("stream")
    p.add_argument("--ticks", type=int, default=4500)
    p.add_argument("--params", default="")
    p.add_argument("--near", type=int, default=230)
    p.add_argument("--focus-y", type=int, default=210)
    p.add_argument("--rcon", action="append", default=[])
    p.add_argument("--out", default=str(det.ROOT / "art-src" / "belt-hand" / "stream"))
    p = sub.add_parser("compare")
    p.add_argument("dir")
    p.add_argument("--fixture")
    a = ap.parse_args()
    if a.cmd == "run":
        run(a)
    elif a.cmd == "real":
        real(a)
    elif a.cmd == "stream":
        stream(a)
    elif a.cmd == "compare":
        stream_compare(a.dir, a.fixture)
    else:
        analyse(a.dir)


if __name__ == "__main__":
    main()
