#!/usr/bin/env python3
"""The Lines engine (v2, client/native/belt_sim/src/lines_v2.*) against model.py and the game on det.py
recordings, item-tick for item-tick, free-running from one observation (as predict.py).

    python tools/belt_live/lines_replay.py <rec.jsonl | rec.json> ... [--ticks N] [--late K] [--json out.json]
        [--assert-zero name,...]

Recordings: det.py's .jsonl, or the same in tools/belt_sim/record.py's JSON (det.Rec.to_sim; the committed ones
are client/tests/data/belt_walk_block.json, belt_walk_side.json, belt_split_reset.json, belt_sim_small.json,
belt_sim_split_wait.json). With no recordings named: those five.

What both models are given from the game (never predicted): items appearing on a line's back (feeds), and what
a loader into a chest takes (a "sink": the front item's place, model.py's own rule). A line whose front runs out
of the recorded area is a sink too (both models). Everything else is predicted: every item's place every tick.
model.py also predicts splitters and side-loads (its rules); v2 has none yet (milestone 2): there v2 is given
which items left the line and where its front item waits (an observed port; --observed-gone: only which left) and
where they arrived (a put), and walks the rest.

Columns: item-ticks scored (the game's items over the ticks after the observation), given (the share of them v2
was told: sink lines' front items and items on the tick they were put on), v2 off (not at the game's
lane and place), model.py off, v2 vs model.py (items where the two differ). --late K: every event is handed to
v2 K ticks after its tick (the rewind window replays it) and the final state must equal the on-time run's.
Headless arithmetic; nothing is drawn.
"""
from __future__ import annotations

import argparse
import array
import collections
import json
import pathlib
import re
import subprocess
import sys
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(ROOT / "tools"))
import check  # noqa: E402
import det  # noqa: E402
import model  # noqa: E402
import predict  # noqa: E402
import topo  # noqa: E402

DATA = ROOT / "client" / "tests" / "data"
DEFAULT = ["belt_walk_block.json", "belt_walk_side.json", "belt_sim_small.json", "belt_split_reset.json",
           "belt_sim_split_wait.json"]
# lines_v2.h
END_DEAD, END_SINK, END_OBSERVED, END_NEXT = 0, 1, 2, 3
END_SPLIT, END_SIDE = 4, 5  # (M2, lines_v2.h)
RING_SEAM = True  # (--ring-seam off: v2 walks a ring's cut plainly, as before lines_v2.cpp ring_seam_place)
SETS = {}  # --set name=on|off: static engine switches (BeltLinesNative.set_<name>), e.g. tier_join_free=off
SH_STRAIGHT, SH_CURVE, SH_HIDDEN, SH_SPLITTER, SH_LOADER, SH_OTHER = range(6)
PREDICT = [False]  # --predict: v2 predicts splitters and side-loads itself (M2), given only their records
UG_JOIN = [True]  # --ug-join off: side joins onto an underground's visible half are never predicted (the client's default)
OBSERVED_GONE = [False]  # --observed-gone: observed ports say only which items left (the front then runs to the end)


class SimRec:
    """tools/belt_sim/record.py's JSON as a det.Rec."""

    def __init__(self, path):
        d = json.loads(pathlib.Path(path).read_text())
        self.lanes = d["lanes"]
        self.names = d.get("names", [])
        self.marks = d.get("marks", [])  # (inprio_measure.py --cut: the priority changes in the cut)
        self.ticks, self.rows = [], []
        for r in d["ticks"]:
            row: dict[int, list] = {}
            for i in range(1, len(r), 5):
                row.setdefault(r[i], []).append((r[i + 1], r[i + 2], r[i + 3], r[i + 4]))
            for v in row.values():
                v.sort(key=lambda it: it[1])
            self.ticks.append(r[0])
            self.rows.append(row)


class TruthRec:
    """A belt truth recording (tools/belt_truth.py's bt_<station>_truth.jsonl.gz beside bt_<station>_lanes.json, e.g.
    art-src/belt-fixtures/track: the game's items every tick, as tools/belt_truth_compare.py reads them) as a det.Rec."""

    def __init__(self, path):
        import belt_truth_compare as btc
        p = pathlib.Path(path)
        meta = json.loads(p.with_name(p.name.replace("_truth.jsonl.gz", "_lanes.json")).read_text())
        meta = meta["lines"] if isinstance(meta, dict) else meta
        self.lanes, at = [], {}
        for m in meta:
            j, unit, li, reg, length, speed, typ, name, pts = m[:9]
            front, back = [round(pts[0]), round(pts[1])], [round(pts[-2]), round(pts[-1])]
            mid = [round(pts[len(pts) // 2 // 2 * 2]), round(pts[len(pts) // 2 // 2 * 2 + 1])]
            # a curve: the middle point off the chord
            cross = (back[0] - front[0]) * (mid[1] - front[1]) - (back[1] - front[1]) * (mid[0] - front[0])
            shape = "left" if typ == "transport-belt" and abs(cross) > 256 * 4 else "straight"
            at[int(j)] = len(self.lanes) + 1
            self.lanes.append([int(unit), name, typ, shape, 0, int(li), round(length * 256), front, mid, back,
                               round(speed * 256), 0, {}])
        ticks, first, names = btc.read_truth(p)
        self.names = sorted({v[0] for v in first.values()})
        nid = {n: k + 1 for k, n in enumerate(self.names)}
        self.marks = []
        self.ticks, self.rows = [], []
        for t in sorted(ticks):
            row: dict[int, list] = {}
            for j, uid, place in ticks[t]:
                nm, st = first.get(uid, (self.names[0] if self.names else "", 1))
                row.setdefault(at[int(j)], []).append((int(uid), round(place * 256), int(st), nid.get(nm, 1)))
            for v in row.values():
                v.sort(key=lambda it: it[1])
            self.ticks.append(t)
            self.rows.append(row)


def load(path):
    p = pathlib.Path(path)
    if p.name.endswith("_truth.jsonl.gz"):
        return TruthRec(p)
    return det.load(p) if p.suffix == ".jsonl" else SimRec(p)


def lane_links(L, joins=topo.Topo._joins):
    """topo.py's joins: lane j's front runs on into lane k's back. {j: k}."""
    n = len(L)
    back = collections.defaultdict(list)
    for j, m in enumerate(L, 1):
        back[tuple(m[9])].append(j)
    nxt = {}
    for j in range(1, n + 1):
        f = L[j - 1][7]
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for k in back.get((f[0] + dx, f[1] + dy), []):
                    if k != j and joins(L[j - 1], L[k - 1]):
                        nxt[j] = k
    return nxt


def shape_of(m):
    if m[2] == "underground-belt":
        return SH_HIDDEN if m[5] > 2 else SH_STRAIGHT
    if m[2] == "splitter":
        return SH_SPLITTER
    if m[2] in ("loader", "loader-1x1"):
        return SH_LOADER
    if m[3] in ("left", "right"):
        return SH_CURVE
    return SH_STRAIGHT


class V2Lines:
    """The C++ stitching (Engine::stitch) mirrored, to know which lanes v2 makes one line."""

    def __init__(self, L, nxt, ends):
        n = len(L)
        speed = {j: L[j - 1][10] for j in range(1, n + 1)}
        prev = {}
        for j in range(1, n + 1):
            k = nxt.get(j)
            if k is None or speed[j] != speed[k]:   # Engine::line_ends_between
                continue
            if k not in prev or j < prev[k]:
                prev[k] = j
        joined = lambda j: j in nxt and prev.get(nxt[j]) == j  # noqa: E731
        self.line_of, self.off, self.lines = {}, {}, []

        def make(front):
            lid = len(self.lines)
            lanes, off, k = [], 0, front
            while k is not None and k not in self.line_of:
                self.line_of[k] = lid
                self.off[k] = off
                off += L[k - 1][6]
                lanes.append(k)
                k = prev.get(k)
            self.lines.append({"lanes": lanes, "len": off})

        for j in range(1, n + 1):
            if not joined(j):
                make(j)
        for j in range(1, n + 1):
            if j not in self.line_of:
                make(j)
        for ln in self.lines:
            f = ln["lanes"][0]
            if f in nxt:
                ln["end"], ln["next"] = END_NEXT, self.line_of[nxt[f]]
            else:
                ln["end"], ln["next"] = ends[f], None


def model_run(r, n, explain=False):
    """predict.py's free mode, step for step (its loop without the reports), with dead-end lines that run out of
    the recording made sinks. Returns (start index, [per tick {uid: (seg id, pos)}], T, M)."""
    T = topo.V2Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    W = T.where()
    # predict.wire takes any line ending beside a belt for a side-load; one that never hands an item to that belt
    # in the recording runs out of the recorded area instead (the owner's bus): a sink, as other cut lines.
    joins = collections.Counter()
    for i in range(1, min(n, len(W))):
        for u, (sg, p) in W[i].items():
            o = W[i - 1].get(u)
            if o and o[0] != sg and M.segs[o[0]].end == "side" and M.segs[o[0]].main.id == sg:
                joins[o[0]] += 1
    for s in M.segs.values():
        if s.end == "side" and not joins[s.id]:
            s.main.sources.remove(s)
            s.end, s.main = "dead", None
        if s.end == "dead":
            M.sink(s.id)
    for sp in sps:
        sp.out_turn = [None, None]
    order = predict.static_order(M)
    for row in r.rows:
        for its in row.values():
            for uid, pos, cnt, nid in its:
                M.kind[uid] = r.names[nid - 1] if r.names else nid
    out_segs = {sp.outs[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
    in_segs = {sp.ins[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}
    gx = collections.defaultdict(lambda: collections.defaultdict(list))
    ever = set()
    for i in range(1, n):
        for u, (sg, p) in W[i].items():
            o = W[i - 1].get(u)
            if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                sp, sd, h = out_segs[sg]
                gx[i][(sp.unit, sd)].append((in_segs[o[0]][2], h))
                ever.add((sp.unit, sd))
    known = set()
    by_unit = {sp.unit: sp for sp in sps}
    M.load(T.items(r.rows[0]))
    learned_at = None
    states = [None] * n
    prio_at = {}  # (inprio_measure.py's toggles) input priority changed mid-run: model.py follows too
    for t, text in (r.marks or []):
        m = PRIO_MARK.search(str(text))
        if m:
            prio_at[int(t) + PRIO_LAG[0]] = {"left": 0, "right": 1}.get(m.group(1))
    for sp in sps:
        sp.in_prio0 = sp.in_prio  # (the recording's first tick's: junctions() gives v2 this, prio_events the changes)
    for i in range(1, n):
        now = r.ticks[i]
        if now in prio_at:
            for sp in sps:
                sp.in_prio = prio_at[now]
        syncing = known != ever
        if syncing:
            M.load(T.items(r.rows[i - 1]))
        if not syncing and learned_at is None:
            learned_at = i
            # (--predict) each splitter side's turns as the model has them now: v2 starts from the same
            M.bits_at = {(sp.unit, sd): (sp.out_turn[sd], sp.last_in[sd]) for sp in sps for sd in (0, 1)}
            M.load(T.items(r.rows[i - 1]))
        gn = W[i]
        M.game_next = gn
        have = set()
        done = set()
        for s in order:
            if s.id in done:
                continue
            if s.end == "split":
                sp, h, sd = s.split
                f = sp.first_input(sd, M)
                for hh in (f, 1 - f):
                    x = sp.ins[hh][sd]
                    if x is not None and x.id not in done:
                        done.add(x.id)
                        M.step_seg(x, now, gn)
                continue
            done.add(s.id)
            M.step_seg(s, now, gn)
        for s in M.segs.values():
            s.items.sort()
            for it in s.items:
                have.add(it[1])
        if syncing:
            for (unit, sd), xs in gx[i].items():
                if len(xs) == 1:
                    sp = by_unit[unit]
                    sp.last_in[sd], sp.out_turn[sd] = xs[0][0], 1 - xs[0][1]
                    if sp.in_prio is not None and model.LAST_IN_RULE[0] == "prio":
                        sp.last_in[sd] = 1 - sp.in_prio  # (a crossing under an input priority, measured: lt-v2-prio)
                    known.add((unit, sd))
        prev = W[i - 1]
        for u, (sg, p) in gn.items():
            if u not in prev and u not in have:
                M.segs[sg].items.append([p, u, -1])
                M.segs[sg].items.sort()
        states[i] = {it[1]: (s.id, it[0]) for s in M.segs.values() for it in s.items}
    M.sps = sps
    if not hasattr(M, "bits_at"):
        M.bits_at = {(sp.unit, sd): (sp.out_turn[sd], sp.last_in[sd]) for sp in sps for sd in (0, 1)}
    return (learned_at or 1), states, T, M


def seg_to_lane(T, sid, d):
    s = T.segs[sid]
    for j in s.lanes:  # front first
        o = s.off[j]
        if o <= d < o + T.rec.lanes[j - 1][6]:
            return (j, d - o)
    return (s.lanes[-1], d - s.off[s.lanes[-1]])


def scenario(r, n, s0, M, late, window):
    """What v2 is given: pieces (one a lane), the game's state at index s0 - 1, and events for each later tick."""
    L = r.lanes
    nxt = lane_links(L, M.T._joins)
    # a lane's front end kind when it is a line's front
    side_segs = {s.id for s in M.segs.values() if s.end == "side"}
    T = M.T
    ends = {}
    for j, m in enumerate(L, 1):
        sg = T.seg_of[j].id
        if m[2] == "splitter" and m[5] <= 4:
            ends[j] = END_SPLIT if PREDICT[0] else END_OBSERVED       # splitter input (M2)
        elif sg in side_segs and T.seg_of[j].lanes[0] == j:
            ends[j] = END_SIDE if PREDICT[0] else END_OBSERVED        # side-load (M2)
        else:
            ends[j] = END_SINK           # loader into a chest, or out of the recorded area
    V = V2Lines(L, nxt, ends)
    pieces = []
    for j, m in enumerate(L, 1):
        pieces += [j, m[6], m[10], nxt.get(j, -1), ends[j], shape_of(m)]

    def where(row):
        d = {}
        for j, its in row.items():
            for uid, pos, cnt, nid in its:
                d[uid] = (j, pos, cnt, nid)
        return d

    G = [where(row) for row in r.rows]
    items = []
    for uid, (j, pos, cnt, nid) in G[s0 - 1].items():
        items += [j, pos, uid, nid, cnt]
    events = []
    for i in range(s0, n):
        t = r.ticks[i]
        prev, cur = G[i - 1], G[i]
        on_prev = collections.defaultdict(list)
        on_cur = collections.defaultdict(list)
        for u, (j, pos, cnt, nid) in prev.items():
            on_prev[V.line_of[j]].append(u)
        for u, (j, pos, cnt, nid) in cur.items():
            on_cur[V.line_of[j]].append(u)
        for lid, ln in enumerate(V.lines):
            front = ln["lanes"][0]
            if ln["end"] == END_SINK:
                data = []
                for u in on_cur.get(lid, []):
                    j, pos, cnt, nid = cur[u]
                    data += [u, j, pos]
                if data or on_prev.get(lid):
                    events.append(["fp", t, front, data])
            elif ln["end"] in (END_SPLIT, END_SIDE):
                pass  # (--predict) v2 crosses and joins by its own rules
            elif ln["end"] == END_OBSERVED and OBSERVED_GONE[0]:
                gone = [u for u in on_prev.get(lid, []) if u not in cur or V.line_of[cur[u][0]] != lid]
                if gone:
                    events.append(["fg", t, front, gone])
            elif ln["end"] == END_OBSERVED:
                # an observed port (M2: splitter input, side-load) says which items left and where the front waits
                data = []
                for u in on_cur.get(lid, []):
                    j, pos, cnt, nid = cur[u]
                    data += [u, j, pos]
                if data or on_prev.get(lid):
                    events.append(["fp", t, front, data])
            else:
                for u in on_prev.get(lid, []):
                    if u in cur and V.line_of[cur[u][0]] == lid:
                        continue
                    if ln["end"] == END_NEXT and u in cur and V.line_of[cur[u][0]] == ln["next"]:
                        continue  # handed over by v2 itself
                    events.append(["take", t, u, front])
        for u, (j, pos, cnt, nid) in cur.items():
            lid = V.line_of[j]
            p = prev.get(u)
            if p is not None and V.line_of[p[0]] == lid:
                continue
            if p is not None:
                src = V.lines[V.line_of[p[0]]]
                if src["end"] == END_NEXT and src["next"] == lid:
                    continue  # v2's own hand-over
                if src["end"] in (END_SPLIT, END_SIDE):
                    continue  # (--predict) v2's own crossing or join
            events.append(["put", t, j, pos, u, nid, cnt])
    if PREDICT[0]:
        # (a change before the first tick stepped is in force from it: given at that tick, in order)
        events += [[e[0], max(e[1], r.ticks[s0])] + e[2:] for e in prio_events(r, M)]
    scen = {"pieces": pieces, "items": items, "tick": r.ticks[s0 - 1], "ticks": r.ticks[s0:n], "events": events,
            "late": late, "window": window, "ring_seam": RING_SEAM, "sets": SETS}
    if PREDICT[0]:
        scen["junctions"], scen["bits"] = junctions(r, M)
    return scen, V


PRIO_MARK = re.compile(r"splitter_input_priority\s*=\s*'(\w+)'")
PRIO_LAG = [1]  # --prio-lag: a mark's change reaches the game's update this many ticks after the mark's tick


def prio_events(r, M):
    """(--predict) input priority set mid-run (a det.py mark running `E.<name>.splitter_input_priority = 'x'`, as
    inprio_measure.py's toggles): ["sc", t, unit, side, in_prio, out_prio, filter, mode] for every splitter side."""
    out = []
    if not r.marks or not getattr(M, "sps", None):
        return out
    nid = {n: k + 1 for k, n in enumerate(r.names)} if r.names else {}
    for t, text in r.marks:
        m = PRIO_MARK.search(str(text))
        if not m:
            continue
        ip = {"left": 0, "right": 1}.get(m.group(1), -1)
        for sp in M.sps:  # (the recordings hold one splitter)
            op = -1 if sp.out_prio is None else sp.out_prio
            flt = nid.get(sp.filter, 0) if sp.filter else 0
            for sd in (0, 1):
                out.append(["sc", int(t) + PRIO_LAG[0], sp.unit, sd, ip, op, flt, 1 if (op >= 0 and not flt) else 0])
    return out


def junctions(r, M):
    """(--predict) BeltLinesNative.set_junctions' records and each side's turns (unit, side, out_turn, last_in) from
    model.py's wiring (predict.wire) of the recording."""
    L = r.lanes
    T = M.T
    lane = {}
    for j, m in enumerate(L, 1):
        if m[2] == "splitter":
            lane[(m[0], m[5])] = j
    nid = {n: k + 1 for k, n in enumerate(r.names)} if r.names else {}
    flat, bits = [], []
    for sp in M.sps:
        ip0 = getattr(sp, "in_prio0", sp.in_prio)
        ip = -1 if ip0 is None else ip0
        op = -1 if sp.out_prio is None else sp.out_prio
        flt = nid.get(sp.filter, 0) if sp.filter else 0
        for sd in (0, 1):
            keys = [lane.get((sp.unit, k + sd), -1) for k in (1, 3, 5, 7)]
            if keys[0] < 0 and keys[1] < 0:
                continue
            flat += [1, sp.unit, sd] + keys + [ip, op, flt, 1 if (op >= 0 and not flt) else 0]
            ot, li = M.bits_at.get((sp.unit, sd), (None, None))
            bits.append([sp.unit, sd, 1 if ot is None else ot, 1 if li is None else li])
    for s in M.segs.values():
        if s.end != "side" or s.main is None:
            continue
        front = T.segs[s.id].lanes[0]
        mj, mpos = seg_to_lane(T, s.main.id, s.N)
        # onto an underground's visible half: the modes belt_lane_router_native.cpp gives (--belt-v2-ug-join), or with
        # --ug-join off observed only (never joins by itself)
        mode = 0
        if L[mj - 1][2] == "underground-belt":
            mode = (3 if L[mj - 1][3] == "input" else 4) if UG_JOIN[0] else 2
        flat += [2, front, mj, mpos, s.limit, mode]
    return flat, bits


def run_v2(godot, scen, log):
    with tempfile.TemporaryDirectory() as td:
        sp = pathlib.Path(td) / "scenario.json"
        op = pathlib.Path(td) / "out.json"
        sp.write_text(json.dumps(scen, separators=(",", ":")))
        cmd = [godot, "--headless", "--audio-driver", "Dummy", "--path", str(ROOT / "client"), "--log-file", str(log),
               "-s", "res://tests/belt_lines_v2_replay.gd", "--", str(sp), str(op)]
        r = subprocess.run(cmd, capture_output=True, text=True)
        if not op.is_file():
            raise SystemExit("v2 replay failed:\n" + r.stdout[-2000:] + r.stderr[-2000:])
        out = json.loads(op.read_text())
        states = []
        bp = pathlib.Path(str(op) + ".bin")
        if bp.is_file():
            a = array.array("q")
            a.frombytes(bp.read_bytes())
            i = 0
            while i < len(a):
                c = a[i]
                states.append(a[i + 1:i + 1 + 3 * c])
                i += 1 + 3 * c
        out["states"] = states
        return out


def score(path, godot, ticks, late, window, logdir):
    r = load(path)
    n = len(r.rows) if not ticks else min(len(r.rows), ticks + 1)
    for i in range(1, n):
        if r.ticks[i] != r.ticks[i - 1] + 1:
            raise SystemExit("%s: not one row a tick (tick %d after %d)" % (path, r.ticks[i], r.ticks[i - 1]))
    s0, mstates, T, M = model_run(r, n)
    scen, V = scenario(r, n, s0, M, 0, window)
    out = run_v2(godot, scen, logdir / (pathlib.Path(path).stem + "-v2.log"))
    total = v2_off = m_off = vm_off = given = 0
    first_v2 = first_vm = None
    puts = collections.defaultdict(set)
    for e in scen["events"]:
        if e[0] == "put":
            puts[e[1]].add(e[4])
    sinks = {lid for lid, ln in enumerate(V.lines) if ln["end"] == END_SINK}
    for k, i in enumerate(range(s0, n)):
        flat = out["states"][k]
        mine = {flat[q]: (flat[q + 1], flat[q + 2]) for q in range(0, len(flat), 3)}
        game = {}
        for j, its in r.rows[i].items():
            for uid, pos, cnt, nid in its:
                game[uid] = (j, pos)
        ms = mstates[i]
        # given, not predicted: each sink line's front item (its place observed) and items on their put tick
        fronts = {}
        for u, (j, pos) in game.items():
            lid = V.line_of[j]
            if lid in sinks:
                d = V.off[j] + pos
                if lid not in fronts or d < fronts[lid][0]:
                    fronts[lid] = (d, u)
        gv = {u for d, u in fronts.values()} | puts.get(r.ticks[i], set())
        given += sum(1 for u in game if u in gv)
        for u, g in game.items():
            total += 1
            v = mine.get(u)
            if v != g:
                v2_off += 1
                if first_v2 is None:
                    first_v2 = (r.ticks[i], u, g, v)
            mm = ms.get(u)
            ml = seg_to_lane(T, mm[0], mm[1]) if mm else None
            if ml != g:
                m_off += 1
            if ml != v:
                vm_off += 1
                if vm_off == 1:
                    first_vm = (r.ticks[i], u, ml, v)
    res = {"name": pathlib.Path(path).stem, "ticks": n - s0, "item_ticks": total, "given": given, "v2_off": v2_off, "model_off": m_off,
           "v2_vs_model": vm_off, "first_v2_vs_model": first_vm, "ledger_fail": out["ledger_fail"], "blocks_fail": out["blocks_fail"],
           "lines": out["lines"], "v2_stats": out["stats"], "first_v2_off": first_v2, "start_index": s0,
           "lanes": len(r.lanes), "shapes": dict(collections.Counter(shape_of(m) for m in r.lanes))}
    if late:
        scen_l = dict(scen)
        scen_l["late"] = late
        scen_l["window"] = max(window, late + 2)
        out_l = run_v2(godot, scen_l, logdir / (pathlib.Path(path).stem + "-v2-late.log"))
        res["late"] = {"k": late, "final_equal": out_l["final_hash"] == out["final_hash"],
                       "ledger_fail": out_l["ledger_fail"], "refused": out_l["stats"].get("late_refused", 0),
                       "rewinds": out_l["stats"].get("rewinds", 0)}
    return res


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("recs", nargs="*")
    ap.add_argument("--ticks", type=int, default=0)
    ap.add_argument("--late", type=int, default=0)
    ap.add_argument("--window", type=int, default=32)
    ap.add_argument("--ring-seam", choices=("on", "off"), default="on",
                    help="off: v2 walks a closed ring's cut plainly (before the seam rule)")
    ap.add_argument("--json", default="")
    ap.add_argument("--set", action="append", default=[], help="name=on|off: BeltLinesNative.set_<name> (an engine switch)")
    ap.add_argument("--predict", action="store_true",
                    help="(M2) v2 predicts splitter crossings and side-load joins itself from the junction records")
    ap.add_argument("--observed-gone", action="store_true",
                    help="observed ports (splitter inputs, side-loads) say only which items left, not where the front waits")
    ap.add_argument("--ug-join", choices=("on", "off"), default="on",
                    help="off: joins onto an underground's visible half wait for the game (the client without --belt-v2-ug-join)")
    ap.add_argument("--prio-lag", type=int, default=1,
                    help="ticks from an input-priority mark to the update it changes (inprio_measure.py's toggles)")
    ap.add_argument("--last-in", default="prio", choices=("always", "freeze", "normal", "prio"),
                    help="model.py's rule for a side's last input while an input priority is set (model.LAST_IN_RULE)")
    ap.add_argument("--assert-zero", default="", help="exit 1 unless v2 is 0 off on these recordings (names)")
    ap.add_argument("--assert-model", default="", help="exit 1 unless v2 = model.py on every item-tick of these (names)")
    a = ap.parse_args()
    global RING_SEAM
    RING_SEAM = a.ring_seam == "on"
    for kv in a.set:
        k, _, v = kv.partition("=")
        SETS[k] = v != "off"
    OBSERVED_GONE[0] = a.observed_gone
    PREDICT[0] = a.predict
    UG_JOIN[0] = a.ug_join == "on"
    PRIO_LAG[0] = a.prio_lag
    model.LAST_IN_RULE[0] = a.last_in
    godot = check.godot_path()
    if not godot:
        raise SystemExit(check.GODOT_MISSING)
    recs = a.recs or [str(DATA / x) for x in DEFAULT]
    logdir = (check.main_checkout() / "art-src" / "check-logs").resolve()
    logdir.mkdir(parents=True, exist_ok=True)
    print("%-24s %6s %10s %7s %12s %12s %12s  %s" % ("recording", "ticks", "item-ticks", "given", "v2 off",
                                                     "model.py off", "v2 vs model", "ledger/blocks/late"))
    results = []
    for p in recs:
        res = score(p, godot, a.ticks, a.late, a.window, logdir)
        results.append(res)
        pct = lambda x: "%7d %4.2f%%" % (x, 100.0 * x / max(1, res["item_ticks"]))  # noqa: E731
        extra = "%d/%d" % (res["ledger_fail"], res["blocks_fail"])
        if "late" in res:
            extra += " late %d: %s" % (res["late"]["k"], "same" if res["late"]["final_equal"] else "DIFFERENT")
        print("%-24s %6d %10d %6.2f%% %12s %12s %12s  %s" % (res["name"], res["ticks"], res["item_ticks"],
                                                    100.0 * res["given"] / max(1, res["item_ticks"]), pct(res["v2_off"]),
                                                    pct(res["model_off"]), pct(res["v2_vs_model"]), extra), flush=True)
        if res["v2_off"] and res["first_v2_off"]:
            print("    first v2 miss: tick %s uid %s game %s v2 %s" % tuple(res["first_v2_off"]))
        if res["first_v2_vs_model"]:
            print("    first v2 not as model.py: tick %s uid %s model %s v2 %s" % tuple(res["first_v2_vs_model"]))
    if a.json:
        pathlib.Path(a.json).write_text(json.dumps(results, indent=1))
    bad = [x for x in results if x["ledger_fail"] or x["blocks_fail"] or ("late" in x and not x["late"]["final_equal"])]
    want = {v for v in a.assert_zero.split(",") if v}
    bad += [x for x in results if x["name"] in want and x["v2_off"]]
    same = {v for v in a.assert_model.split(",") if v}
    bad += [x for x in results if x["name"] in same and x["v2_vs_model"]]
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
