"""The belt truth test's comparison (tools/belt_truth.py): the game's items, tick by tick, against what the
windowed client drew, frame by frame (client/scripts/world/belt_truth_log.gd). Pure Python, no numpy.

Inputs
- lanes: the recorder's `<name>_lanes.json`: per transport line [j, unit, line index, region index (1-based),
  length, belt speed (tiles a tick), entity type, entity name, polyline [x, y, ...] in 1/256 tile].
- truth: `<name>_truth.jsonl`: per tick {"t", "l": [j, n, (uid, place in 1/256)...], "u": [uid, name index, stack]
  for ids first seen}, last {"done", "names"}.
- the client's log: per frame {"f", "t" drawn tick, "vr" item view rect, "k": [[name, lattice, shown, [x, z...]]]},
  {"rw": [...]} the simulation's lane rewrites, {"shot": png, "f"}.

What is measured, per region and lane (see GATES and docs/leads/belts.md "Belt truth test"):
- drawn share: game items with a drawn item of the same name within 0.25 tile along their lane (and within
  0.05), one to one; across the lane, within CROSS_TOL (the Zenith pack's lanes sit at 0.16, Factorio's 0.234).
- holes: runs of 2+ consecutive game items along a lane chain with nothing drawn; tracked across frames for
  their duration; length in items and tiles.
- phantoms: drawn items no game item claimed.
- backward steps: a drawn item that moved against its lane between two frames (more than BACK_EPS).
- speed spread: within one lane chain in one frame, the spread (p90 - p10) of drawn items' speeds.
- lag: drawn place against the game's, in ticks (positive: behind).
- rewrites: the simulation's lane list rewrites, by cause and result; those that changed a lane the game kept
  untouched (full, nothing taken or added); holes that start within 2 ticks of a rewrite on their chain.
"""

import base64
import bisect
import collections
import json
import math
import os
import struct

try:  # (the venv has it; the pure-Python path below gives the same answers, slower: the unit tests run both)
    import numpy as np
except ImportError:  # pragma: no cover
    np = None
USE_NP = np is not None

# --- gates (one table; tools/belt_truth.py prints it) --------------------------------------------------
GATES = {
    # region kind: (drawn share within 0.25 tile, %, at least; phantoms %, at most; holes allowed; backward steps
    # allowed; changing rewrites of untouched lanes allowed; holes counted: (min tiles, min ticks))
    "packed": {"drawn_pct": 100.0, "phantom_pct": None, "holes": 0, "backward": 0, "untouched_rewrites": 0,
               "hole_min": (0.0, 0), "frozen_pct": 0.0},
    "other": {"drawn_pct": 97.0, "phantom_pct": 2.0, "holes": 0, "backward": None, "untouched_rewrites": None,
              "hole_min": (1.0, 10), "frozen_pct": None},
}
# Regions of single, sparse items (the Z-drop loop, belt_truth_track.LONE): the "other" gate plus no lone item
# vanishing (nothing of its kind drawn within VANISH_NEAR for VANISH_MIN_TICKS+ ticks after it was once drawn) and no
# item first drawn later than FIRST_LATE ticks after it is on the game's belt. Holes need 2+ items in a row: a single
# sparse item vanishing is not one.
GATES["lone"] = dict(GATES["other"], vanish=0, first_late=0)
LONE_REGIONS = set()  # (belt_truth_run fills it from belt_truth_track.LONE)
VANISH_NEAR = 1.0
VANISH_MIN_TICKS = 10
FIRST_LATE = 45
# Small gaps on full lanes (owner, v2 bus: "small gaps open for a second or two constantly"; "items between belts
# disappear for a second after a lane moves"): a game item on a lane the game shows FULL at that tick, drawn nowhere
# (no drawn item of its kind within NEAR) for JOINT_MIN_FRAMES+ frames. One item is enough (`holes` needs 2+). Each
# gap is tagged at its start: a changing rewrite on its chain within JOINT_AFTER ticks before (`rw`) and on its own
# line (`rwl`), within JOINT_NEAR tile of a joint between two lines of its chain (`joint`, the chain's ends are
# none), within SPLIT_NEAR tiles of a splitter's line (`split`). `gaps` counts all of them (gaps a minute), `joint`
# the ones that are both after a rewrite and at a joint.
JOINT_NEAR = 0.5
JOINT_AFTER = 30
JOINT_MIN_FRAMES = 3
SPLIT_NEAR = 2.0
# The coherent-motion gate (the yardstick for the belt redesign; `--gate new`, the default; `--gate old` = the gates
# above alone): on full-lane regions (the track's packed rows and a --save's region, a bus of full lanes) a lane's
# items must move as the game's do, so on top of the region's own drawn share and holes these FAIL it: any
# split-motion event (a lane standing or running ahead while another in its chain moves, 3+ items for 3+ ticks), any
# group vanish (3+ items in a row missing for 6+ ticks), any backward step (at the frame rates that measure it), more
# than MOTION_FROZEN_PCT of moving items drawn frozen (0 on packed rows, as their gate already had), and any
# simulation rewrite that changed a lane the game left untouched. Thresholds are 0 (frozen near 0: a lane starting or
# stopping is drawn standing for a frame or two).
GATE_MODE = "new"
MOTION_FROZEN_PCT = 0.5
BIG_DROP_MIN_ITEMS = 3
COMPARE_RW_RATIO = 2.0
COMPARE_RW_ABS = 10.0
COMPARE_FRZ_DELTA = 2.0
COMPARE_BIG_DROPS_DELTA = 0
MOTION = {"split_motion": 0, "group_vanish": 0, "backward": 0, "untouched_rewrites": 0, "frozen_pct": MOTION_FROZEN_PCT,
          "joint": 0, "gaps": 0, "big_drops": 0}
COHERENT_SAVE = True  # (a --save region counts as full lanes under the new gate)


def gate_for(kind, reg, packed):
    """The gate a region is judged by: its kind's (packed, lone, other), with the coherent-motion conditions on top
    for full-lane regions under the new gate."""
    G = GATES[kind]
    if GATE_MODE != "old" and (reg in packed or (COHERENT_SAVE and reg.startswith("save"))):
        G = dict(G)
        for k, v in MOTION.items():
            G[k] = v if G.get(k) is None else min(G[k], v)
        G["motion"] = True
    return G


IDEAL = GATES["packed"]   # what a pass is also measured against ("short of ideal: ...")
SETTLE_S = 10.0          # the gates count from this long after a station's first frame
NEAR = 0.25              # tiles: a drawn item this close along the lane is the game item's
STRICT = 0.05
CROSS_TOL = 0.2          # tiles across the lane
BACK_EPS = 0.02          # tiles a frame against the lane: a backward step
SETBACK = 0.05           # tiles a frame short of the game's own step: a set-back
# A frame pair is used for motion only while the game moved its item less than this between them: identical items
# a quarter tile apart can't be told apart further (a window at a low frame rate leaves backward steps, set-backs and
# speed spread unmeasured, "-"); frozen lanes are judged while it moved less than STEP_MAX_FROZEN (a lattice moving a
# whole number of gaps between two frames would look standing).
STEP_MAX_MOTION = 0.0625
# (round 10) the game's step for an item the truth lacks on one of the two ticks: "lane" (default) its lane's speed,
# "zero" = before (counted as standing, so its drawn motion was paired with the item ahead on fast lanes).
# BELT_TRUTH_GAME_STEP=zero in the environment gives the old scoring.
GAME_STEP_UNKNOWN = os.environ.get("BELT_TRUTH_GAME_STEP", "lane")
STEP_MAX_FROZEN = 0.2
# (v2-bus-holes) --frozen-slack <ticks> (opt-in, numpy path only; None = off): `frz_slack%`, the frozen share counting a
# chain's frozen frame only when its drawn lane also stood in every frame within that many ticks either side. A
# stop-go lane whose bursts are drawn a few ticks early or late is frozen by frz% on every burst frame but not here,
# so the two together tell a lane drawn standing from one drawn out of step. frz% stays the gate's.
FROZEN_SLACK = None
# (gem-fix) A frame with no game data for its tick breaks the frame-to-frame chain (backward steps, set-backs, frozen
# share, spread) only with --gap-reset (belt_truth_run.py): off (as before G0) the next frame pairs with the last one
# that had data, so figures stay comparable with earlier runs.
GAP_RESET = False
GROUP_VANISH_MIN_ITEMS = 3
GROUP_VANISH_MIN_TICKS = 6
SPLIT_MOTION_MIN_ITEMS = 3
SPLIT_MOTION_MIN_TICKS = 3
TIERS = {0.03125: "yellow", 0.0625: "red", 0.09375: "blue", 0.125: "turbo"}  # belt speed (tiles a tick) -> tier


def fps_needed(speed):
    """Frames a game second (60 ticks) at which a lane of `speed` tiles a tick still has its motion measured (backward
    steps, set-backs, spread: under STEP_MAX_MOTION a frame) and its frozen share (under STEP_MAX_FROZEN)."""
    return speed * 60.0 / STEP_MAX_MOTION, speed * 60.0 / STEP_MAX_FROZEN


ALL_TIERS_FPS = int(math.ceil(fps_needed(max(TIERS))[0]))  # 120: turbo belts' motion needs 120 frames a game second


# A tier counts as measured when this share of the frame pairs is short enough for it. (Before: when the middle pair was,
# so red at a 60 cap and turbo at 120, right at their limit, came out measured or not from run to run on half the pairs.)
PAIRS_MIN = 0.9


def unmeasured(speeds, fps, steps=None):
    """What a run at `fps` frames a game second can't measure on lanes of these speeds: {"motion": [tiers],
    "frozen": [tiers], "all_motion": bool, "all_frozen": bool} (all_*: no lane there measured at all). steps: the ticks
    between the run's frames, sorted or not: then a tier needs PAIRS_MIN of them short enough, not only the rate."""
    sp = sorted({round(float(s), 5) for s in speeds if s and s > 0})
    if steps:
        # (the same bounds as the measures': motion up to its limit, frozen under it)
        mot = [s for s in sp if sum(x * s <= STEP_MAX_MOTION for x in steps) < PAIRS_MIN * len(steps)]
        frz = [s for s in sp if sum(x * s < STEP_MAX_FROZEN for x in steps) < PAIRS_MIN * len(steps)]
    else:
        mot = [s for s in sp if fps_needed(s)[0] > fps + 1e-6]
        frz = [s for s in sp if fps_needed(s)[1] > fps + 1e-6]
    name = lambda s: TIERS.get(s, "%.3f t/tick" % s)  # noqa: E731
    return {"motion": [name(s) for s in mot], "frozen": [name(s) for s in frz],
            "all_motion": bool(sp) and len(mot) == len(sp), "all_frozen": bool(sp) and len(frz) == len(sp)}


CAUSES = {1: "bs read", 2: "splitter hold", 11: "v2 port", 12: "v2 shift", 13: "v2 whole line", 17: "v2 fate",
          18: "v2 hold", 19: "v2 relabel", 20: "v2 send-back", 21: "v2 piece set"}
RESULTS = {0: "changed", 1: "same after", 2: "skipped same", 3: "split timing"}


def _gap_sample(events):
    """The gap events a report keeps: the 60 longest and 60 spread evenly over the rest, by start tick."""
    ev = sorted(events, key=lambda e: e["t0"])
    longest = sorted(ev, key=lambda e: -e["ticks"])[:60]
    keep = {id(e) for e in longest}
    rest = [e for e in ev if id(e) not in keep]
    step = max(1, len(rest) // 60)
    out = longest + rest[::step][:60]
    return sorted(out, key=lambda e: e["t0"])


class JointTracker:
    """Gaps on full lanes (see JOINT_*): per game item, runs of frames with it unmatched on a lane the game shows full,
    JOINT_MIN_FRAMES+ frames long, tagged at their start (after a rewrite on the chain / the line, at a joint, near a
    splitter). how: back (drawn again) / left (left the view) / open (never back)."""

    def __init__(self, rw_chain, rw_line, split_ranges):
        self.rw_chain = rw_chain    # chain -> sorted ticks of changing rewrites
        self.rw_line = rw_line      # line j -> the same
        self.split = split_ranges   # chain -> [(from offset, to offset)] of splitter lines
        self.open = {}
        self.events = []

    @staticmethod
    def _since(ts, t):
        if not ts:
            return None
        k = bisect.bisect_right(ts, t) - 1
        return t - ts[k] if k >= 0 else None

    def _close(self, uid, how):
        e = self.open.pop(uid)
        if e["frames"] >= JOINT_MIN_FRAMES and e["counted"]:
            e["how"] = how
            e["ticks"] = e["t1"] - e["t0"] + 1
            self.events.append(e)

    def frame(self, t, frame, seg, counted, missing, present):
        """missing: (uid, region, line j, chain, x, y, near a joint, chain offset) for the game items unmatched this
        frame on a full lane; present: set of every game item's uid in view this frame."""
        miss_ids = set()
        for uid, reg, j, chain, x, y, joint, offc in missing:
            miss_ids.add(uid)
            e = self.open.get(uid)
            if e is not None:
                e["frames"] += 1
                e["t1"] = t
                continue
            sc = self._since(self.rw_chain.get(chain), t)
            sl = self._since(self.rw_line.get(j), t)
            e = {"seg": seg, "region": reg, "uid": uid, "t0": t, "t1": t, "frames": 1, "frame": frame, "x": x, "y": y,
                 "line": j, "chain": chain, "counted": counted, "joint": bool(joint),
                 "rw": sc is not None and sc <= JOINT_AFTER, "rwl": sl is not None and sl <= JOINT_AFTER,
                 "since_rw": sc,
                 "split": any(lo - SPLIT_NEAR <= offc <= hi + SPLIT_NEAR for lo, hi in self.split.get(chain, ()))}
            self.open[uid] = e
        for uid in [u for u in self.open if u not in miss_ids]:
            self._close(uid, "back" if uid in present else "left")

    def finish(self):
        for uid in list(self.open):
            self._close(uid, "open")
        return self


class VanishTracker:
    """Lone items vanishing (GATES["lone"]): per game item in the view, the runs of frames with nothing of its kind
    drawn within VANISH_NEAR tile after it had been drawn (matched within NEAR) once; a run of VANISH_MIN_TICKS+ ticks
    is an event: back (drawn again), left (it left the view or the belt unseen) or open (never back by the end).
    Where it went missing: on a splitter's line (`at_splitter`) or not. Also each item that came onto the belt in view
    (not there at the first frame): ticks until it was first drawn."""

    def __init__(self, lanes):
        self.lanes = lanes
        self.st = {}
        self.events = []
        self.first = []  # (seg, region, ticks to first drawn or None, uid, t, the line type it first stood on)
        self.t_first = None

    def _close(self, s, how):
        m = s["miss"]
        if m is not None and m["t1"] - m["t0"] >= VANISH_MIN_TICKS and m["counted"]:
            self.events.append(dict(m, how=how, ticks=m["t1"] - m["t0"]))
        s["miss"] = None

    def frame(self, t, frame, seg, counted, items):
        """items: (uid, region, line j, x, y, matched within NEAR, something of its kind within VANISH_NEAR)."""
        if self.t_first is None:
            self.t_first = t
        here = set()
        for uid, reg, j, x, y, matched, near in items:
            here.add(uid)
            s = self.st.get(uid)
            if s is None:
                s = self.st[uid] = {"t0": t, "born": t - self.t_first > 5, "drawn": False, "miss": None, "reg": reg,
                                    "seg": seg, "counted": counted, "ltype": self.lanes.lines.get(j, {}).get("type")}
            if matched or near:
                if matched and not s["drawn"]:
                    s["drawn"] = True
                    if s["born"] and s["counted"]:
                        self.first.append((s["seg"], reg, t - s["t0"], uid, t, s["ltype"]))
                if s["miss"] is not None:
                    self._close(s, "back")
                continue
            if not s["drawn"]:
                continue
            if s["miss"] is None:
                L = self.lanes.lines.get(j, {})
                s["miss"] = {"seg": seg, "region": reg, "uid": uid, "t0": t, "t1": t, "frame": frame, "x": x, "y": y,
                             "at_splitter": L.get("type") == "splitter", "line_type": L.get("type", "?"),
                             "counted": counted}
            s["miss"]["t1"] = t
        for uid in [u for u in self.st if u not in here]:
            s = self.st.pop(uid)
            if s["born"] and not s["drawn"] and s["counted"]:
                self.first.append((s["seg"], s["reg"], None, uid, None))
            self._close(s, "left")

    def finish(self):
        for uid, s in self.st.items():
            if s["born"] and not s["drawn"] and s["counted"]:
                self.first.append((s["seg"], s["reg"], None, uid, None))
            self._close(s, "open")
        self.st = {}
        return self


class Lanes:
    """The recorded lines: places along a line to world points, chains of lines end to start."""

    def __init__(self, meta, region_names):
        self.lines = {}
        self.max_j = 0
        for m in meta["lines"] if isinstance(meta, dict) else meta:
            j, unit, li, reg, length, speed, typ, name, pts = m[:9]
            self.max_j = max(self.max_j, int(j))
            if typ == "underground-belt" and int(li) > 2:
                continue  # (an underground's lines 3-4: the items under the ground, never drawn)
            # (Factorio's line positions run from the line's front, where items leave, back: the polyline is turned
            # round so places here run with the items, entry to exit; Analysis turns the recorded places too.)
            p = [(pts[k] / 256.0, pts[k + 1] / 256.0) for k in range(0, len(pts) - 1, 2)][::-1]
            if len(p) < 2:
                continue
            self.lines[int(j)] = {"unit": int(unit), "i": int(li), "region": region_names[int(reg) - 1],
                                  "len": float(length), "speed": float(speed), "type": typ, "name": name, "pts": p}
        self.by_key = {l["unit"] * 8 + l["i"]: j for j, l in self.lines.items()}
        self._chains()

    def at(self, j, place):
        """World point and unit tangent of a place (tiles) along line j."""
        L = self.lines[j]
        p = L["pts"]
        n = len(p) - 1
        f = 0.0 if L["len"] <= 0 else max(0.0, min(1.0, place / L["len"])) * n
        k = min(int(f), n - 1)
        a, b = p[k], p[k + 1]
        g = f - k
        x, y = a[0] + (b[0] - a[0]) * g, a[1] + (b[1] - a[1]) * g
        dx, dy = b[0] - a[0], b[1] - a[1]
        d = math.hypot(dx, dy) or 1.0
        return x, y, dx / d, dy / d

    def _chains(self):
        """Each line's chain and offset (tiles from the chain's start): a line follows the one whose end its start
        meets (1/10 tile); a line two lines could follow (a splitter's) takes the nearer. Cycles are cut once."""
        starts = collections.defaultdict(list)
        for j, L in self.lines.items():
            s = L["pts"][0]
            starts[(round(s[0] * 8), round(s[1] * 8))].append(j)
        nxt, has_prev = {}, set()
        for j, L in self.lines.items():
            e = L["pts"][-1]
            best = None
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for k in starts.get((round(e[0] * 8) + dx, round(e[1] * 8) + dy), ()):
                        if k == j or self.lines[k]["region"] != L["region"]:
                            continue
                        s = self.lines[k]["pts"][0]
                        d = math.hypot(s[0] - e[0], s[1] - e[1])
                        if d < 0.1 and (best is None or d < best[0]) and k not in has_prev:
                            best = (d, k)
            if best is not None:
                nxt[j] = best[1]
                has_prev.add(best[1])
        self.chain, self.offset = {}, {}
        order = [j for j in sorted(self.lines) if j not in has_prev] + sorted(self.lines)
        cid = 0
        for j in order:
            if j in self.chain:
                continue
            cid += 1
            off = 0.0
            while j is not None and j not in self.chain:
                self.chain[j] = cid
                self.offset[j] = off
                off += self.lines[j]["len"]
                j = nxt.get(j)


def existing(path):
    """`path`, or its gzip copy (`<path>.gz`, a fixture's) when only that is there."""
    import pathlib
    p = pathlib.Path(path)
    gz = p.with_name(p.name + ".gz")
    return gz if not p.exists() and gz.exists() else p


def open_text(path):
    import gzip
    return gzip.open(path, "rt", encoding="utf-8") if str(path).endswith(".gz") else open(path, encoding="utf-8")


def read_text(path):
    with open_text(path) as f:
        return f.read()


class TickRows:
    """{tick: [(j, uid, place)]} kept as arrays per tick (line int32, uid int64, place float32): a fixture's 90 s of a
    bus is 20-30 million game items, gigabytes as tuples. Reads give the tuples back (get, [], items); `arrays(t)` the
    arrays (NpFrames and Analysis use them as they are)."""

    def __init__(self):
        self._a = {}
        self.entry_places = False  # (Analysis turned the places round, from the entry, and sorted each tick by uid)

    def put(self, t, j, uid, p):
        self._a[t] = (j, uid, p)

    def arrays(self, t):
        return self._a.get(t)

    def get(self, t, default=None):
        a = self._a.get(t)
        if a is None:
            return default
        return list(zip(a[0].tolist(), a[1].tolist(), a[2].astype(np.float64).tolist()))

    def __getitem__(self, t):
        r = self.get(t)
        if r is None:
            raise KeyError(t)
        return r

    def __contains__(self, t):
        return t in self._a

    def __iter__(self):
        return iter(self._a)

    def __len__(self):
        return len(self._a)

    def keys(self):
        return self._a.keys()

    def items(self):
        return ((t, self.get(t)) for t in self._a)

    def values(self):
        return (self.get(t) for t in self._a)

    def count(self, t):
        a = self._a.get(t)
        return 0 if a is None else len(a[0])


def _np_row(js, us, ps):
    if not js:
        return np.zeros(0, np.int32), np.zeros(0, np.int64), np.zeros(0, np.float32)
    return (np.concatenate(js).astype(np.int32), np.concatenate(us).astype(np.int64),
            (np.concatenate(ps) / 256.0).astype(np.float32))


def read_truth(path, compact=False):
    """{tick: [(j, uid, place in tiles), ...]}, {uid: (name, stack)}, names. A `.gz` path is read through gzip.
    compact (numpy only): the ticks as a TickRows (arrays per tick), for long recordings (fixtures)."""
    compact = compact and USE_NP
    ticks, first, names = (TickRows() if compact else {}), {}, []
    chains = []
    state = {}  # (delta format) line -> [(uid, place in 1/256)] (compact: (uids, places) arrays)
    with open_text(path) as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                d = json.loads(line)
            except ValueError:
                continue
            if "done" in d:
                names = d.get("names") or []
                continue
            if "chains" in d and isinstance(d["chains"], list):
                chains = d["chains"]
                continue
            l = d["l"]
            row = []
            i = 0
            if compact:
                L = np.asarray(l, dtype=np.float64) if l else np.zeros(0)
                js, us, ps = [], [], []
                if d.get("d"):
                    while i + 1 < len(l):
                        j, n = int(l[i]), int(l[i + 1])
                        if n == -3:
                            ci, m0, m1, s = j, int(l[i + 2]), int(l[i + 3]), int(l[i + 4])
                            ch = chains[ci - 1]
                            for k in range(m0 - 1, m1):
                                jk, bk = int(ch[k]), int(ch[k + 1])
                                u0, p0 = state.get(jk, (np.zeros(0), np.zeros(0)))
                                ub, pb = state.get(bk, (np.zeros(0), np.zeros(0)))
                                np0 = p0 + s
                                npb = pb + s
                                m_keep = np0 >= 0
                                m_enter = npb < 0
                                if np.any(m_enter):
                                    state[jk] = (np.concatenate((u0[m_keep], ub[m_enter])),
                                                 np.concatenate((np0[m_keep], 256.0 + npb[m_enter])))
                                else:
                                    state[jk] = (u0[m_keep], np0[m_keep])
                            i += 5
                            continue
                        if n < 0:
                            u0, p0 = state.get(j, (np.zeros(0), np.zeros(0)))
                            state[j] = (u0, p0 + int(l[i + 2]))
                            i += 3
                            continue
                        state[j] = (L[i + 2:i + 2 + 2 * n:2], L[i + 3:i + 3 + 2 * n:2])
                        i += 2 + 2 * n
                    for j in sorted(state):
                        u0, p0 = state[j]
                        if len(u0):
                            js.append(np.full(len(u0), j, np.int32))
                            us.append(u0)
                            ps.append(p0)
                else:
                    while i + 1 < len(l):
                        j, n = int(l[i]), int(l[i + 1])
                        js.append(np.full(n, j, np.int32))
                        us.append(L[i + 2:i + 2 + 2 * n:2])
                        ps.append(L[i + 3:i + 3 + 2 * n:2])
                        i += 2 + 2 * n
                ticks.put(int(d["t"]), *_np_row(js, us, ps))
            elif d.get("d"):
                # (the delta format: only the lines that changed; `j, -1, step` shifted; `ci, -3, m0, m1, step` whole chain segment)
                while i + 1 < len(l):
                    j, n = int(l[i]), int(l[i + 1])
                    if n == -3:
                        ci, m0, m1, s = j, int(l[i + 2]), int(l[i + 3]), int(l[i + 4])
                        ch = chains[ci - 1]
                        for k in range(m0 - 1, m1):
                            jk, bk = int(ch[k]), int(ch[k + 1])
                            row_j = [(u, p + s) for u, p in state.get(jk, []) if p + s >= 0]
                            row_j.extend((u, 256 + p + s) for u, p in state.get(bk, []) if p + s < 0)
                            state[jk] = row_j
                        i += 5
                        continue
                    if n < 0:
                        s = int(l[i + 2])
                        state[j] = [(u, p + s) for u, p in state.get(j, [])]
                        i += 3
                        continue
                    state[j] = [(int(l[i + 2 + 2 * k]), int(l[i + 3 + 2 * k])) for k in range(n)]
                    i += 2 + 2 * n
                for j in sorted(state):
                    row.extend((j, u, p / 256.0) for u, p in state[j])
            else:
                while i + 1 < len(l):
                    j, n = int(l[i]), int(l[i + 1])
                    for k in range(n):
                        row.append((j, int(l[i + 2 + 2 * k]), l[i + 3 + 2 * k] / 256.0))
                    i += 2 + 2 * n
            if not compact:
                ticks[int(d["t"])] = row
            u = d.get("u") or []
            for k in range(0, len(u) - 2, 3):
                first[int(u[k])] = (int(u[k + 1]), int(u[k + 2]))
    items = {uid: (names[v[0] - 1] if 0 < v[0] <= len(names) else str(v[0]), v[1]) for uid, v in first.items()}
    fill_ticks(ticks, compact)
    return ticks, items, names


FILL_MAX = 8  # (the longest gap between recorded ticks filled in: a recorder sampling every 2nd or 4th tick)


def fill_ticks(ticks, compact=False):
    """A recorder sampling every n-th tick (--truth-every): the ticks between two recorded ones (gaps up to FILL_MAX)
    filled in by item id, each item's place interpolated where it is on the same line at both ends, else as it was
    at the nearer end. Uniform motion comes out exact; a start, stop or hand-over between them is placed up to a
    sampled interval's travel off (turbo at every 2nd tick: 0.125 tile), items appearing or going within one by up
    to half of it. Recorded every tick: nothing changes."""
    keys = sorted(ticks.keys())
    for t0, t1 in zip(keys, keys[1:]):
        g = t1 - t0
        if g <= 1 or g > FILL_MAX:
            continue
        for t in range(t0 + 1, t1):
            f = (t - t0) / float(g)
            if compact:
                ja, ua, pa = ticks.arrays(t0)
                jb, ub, pb = ticks.arrays(t1)
                near = (ja, ua, pa) if f < 0.5 else (jb, ub, pb)
                _, ia, ib = np.intersect1d(ua, ub, return_indices=True)
                same = ja[ia] == jb[ib]
                ia, ib = ia[same], ib[same]
                p = near[2].astype(np.float32).copy()
                idx = ia if f < 0.5 else ib
                p[idx] = (pa[ia] + (pb[ib] - pa[ia]) * np.float32(f)).astype(np.float32)
                ticks.put(t, near[0].copy(), near[1].copy(), p)  # (own arrays: the analysis turns each tick's round in place)
            else:
                a = {u: (j, p) for j, u, p in ticks[t0]}
                b = {u: (j, p) for j, u, p in ticks[t1]}
                near = a if f < 0.5 else b
                row = []
                for u, (j, p) in near.items():
                    o = b.get(u) if f < 0.5 else a.get(u)
                    if o is not None and o[0] == j:
                        pa_, pb_ = (p, o[1]) if f < 0.5 else (o[1], p)
                        p = pa_ + (pb_ - pa_) * f
                    row.append((j, u, p))
                row.sort()
                ticks[t] = row


def points(xs):
    """A drawn kind's points as the log has them: a list of ints (x, y in 1/256 tile, the JSON log) or "b64:<base64 of
    little-endian int32s>" (the packed log, belt_truth_log.gd: no JSON of every point on the client's main thread)."""
    if isinstance(xs, str):
        raw = base64.b64decode(xs[4:] if xs.startswith("b64:") else xs)
        if USE_NP:
            return np.frombuffer(raw, dtype="<i4")
        return list(struct.unpack("<%di" % (len(raw) // 4), raw))
    return xs


class DrawnPts:
    """A frame's drawn items as arrays (x, y in tiles float32, a name index into DrawnPts.names int16, lattice int8): a
    fixture's 90 s of a bus is tens of millions of drawn points, gigabytes as tuples. Iterating gives the tuples
    (x, y, name, lattice) back; NpFrames.drawn takes the arrays as they are."""
    __slots__ = ("x", "y", "n", "lat")
    names = []
    _ids = {}

    @classmethod
    def name_id(cls, nm):
        i = cls._ids.get(nm)
        if i is None:
            i = cls._ids[nm] = len(cls.names)
            cls.names.append(nm)
        return i

    def __init__(self, kinds):
        xs_l, ys_l, n_l, l_l = [], [], [], []
        for name, lat, shown, xs in kinds:
            xs = points(xs)
            if not shown or len(xs) < 2:
                continue
            a = np.asarray(xs[:len(xs) // 2 * 2], dtype=np.float32) / np.float32(256.0)
            m = len(a) // 2
            xs_l.append(a[0::2])
            ys_l.append(a[1::2])
            n_l.append(np.full(m, DrawnPts.name_id(name), np.int16))
            l_l.append(np.full(m, int(lat), np.int8))
        if xs_l:
            self.x, self.y = np.concatenate(xs_l), np.concatenate(ys_l)
            self.n, self.lat = np.concatenate(n_l), np.concatenate(l_l)
        else:
            self.x = self.y = np.zeros(0, np.float32)
            self.n, self.lat = np.zeros(0, np.int16), np.zeros(0, np.int8)

    def __len__(self):
        return len(self.x)

    def __bool__(self):
        return len(self.x) > 0

    def __iter__(self):
        nm = DrawnPts.names
        return iter([(float(x), float(y), nm[n], int(l)) for x, y, n, l in
                     zip(self.x.tolist(), self.y.tolist(), self.n.tolist(), self.lat.tolist())])


def _read_rw_bin(path):
    """v2's rewrites beside a client log (belt_truth_log.gd, round 14): little-endian int64s, empty if none."""
    import array
    import sys
    a = array.array("q")
    try:
        with open(str(path) + ".rw.bin", "rb") as f:
            a.frombytes(f.read())
    except OSError:
        return a
    if sys.byteorder != "little":
        a.byteswap()
    return a


def read_client(path, t_lo=None, t_hi=None, compact=False, *, point_clocks=None):
    """Frames [(frame, drawn tick, view rect, [(x, y, name, lattice)])], rewrites [entry dicts], shots [(frame, path)],
    switches [(frame, text)]. Drawn items of a kind not shown (model loading) are left out. compact (numpy only): each
    frame's points as a DrawnPts (arrays), for long recordings (fixtures). Optional point_clocks
    records (estimated live tick, actual sampled point tick) without substituting a requested tick."""
    compact = compact and USE_NP
    frames, rws, shots, switches = [], [], [], []
    rw_bin = None
    with open(path, encoding="utf-8") as f:
        for line in f:
            try:
                d = json.loads(line)
            except ValueError:
                continue
            if "k" in d:
                # The drawn-clock experiment preserves the original scorer stamp in tc.
                t = float(d.get("tc", d["t"]) if point_clocks is not None else d["t"])
                if (t_lo is not None and t < t_lo - 1) or (t_hi is not None and t > t_hi + 1):
                    continue
                if point_clocks is not None:
                    point_clocks[int(d["f"])] = (d.get("g"), d.get("points_tick"))
                if compact:
                    frames.append((int(d["f"]), t, d.get("vr"), DrawnPts(d["k"]), d.get("ms", 0)))
                    continue
                pts = []
                for name, lat, shown, xs in d["k"]:
                    if not shown:
                        continue
                    xs = points(xs)
                    for k in range(0, len(xs) - 1, 2):
                        pts.append((xs[k] / 256.0, xs[k + 1] / 256.0, name, int(lat)))
                frames.append((int(d["f"]), t, d.get("vr"), pts, d.get("ms", 0)))
            elif "rw" in d:
                rws.extend(parse_rewrites(d["rw"], d.get("f", 0)))
            elif "rwb" in d:
                # (round 14) the numbers in the side file <log>.rw.bin as raw int64, [offset, count]
                if rw_bin is None:
                    rw_bin = _read_rw_bin(path)
                off, cnt = int(d["rwb"][0]), int(d["rwb"][1])
                rws.extend(parse_rewrites(rw_bin[off:off + cnt], d.get("f", 0)))
            elif "shot" in d:
                shots.append((int(d.get("f", 0)), d["shot"]))
            elif "switch" in d:
                switches.append((int(d.get("f", 0)), d["switch"], d.get("did", "")))
    return frames, rws, shots, switches


def parse_rewrites(flat, frame=0):
    out = []
    origin = None
    i = 0
    while i + 5 < len(flat):
        tick, key, cause, result, nb, na = (int(v) for v in flat[i:i + 6])
        i += 6
        if nb < 0 or na < 0 or i + 2 * (nb + na) > len(flat):
            break  # a record cut short at the end of a frame's chunk (the log's cap): the rest is unreadable
        before = [(int(flat[i + 2 * k]), int(flat[i + 2 * k + 1])) for k in range(nb)]
        i += 2 * nb
        after = [(int(flat[i + 2 * k]), int(flat[i + 2 * k + 1])) for k in range(na)]
        i += 2 * na
        if cause == -1 and result in (1, 2) and not nb and not na:
            origin = (tick, key, "read" if result == 1 else "wall")
            continue
        entry = dict(tick=tick, key=key, cause=cause, result=result, before=before, after=after, frame=frame)
        if origin and origin[0] == tick and cause in (11, 12, 13) and result == 0:
            entry.update(source_key=origin[1], source_type=origin[2])
        else:
            origin = None
        out.append(entry)
    return out


def game_at(ticks, t, lanes=None):
    """The game's items at a drawn (fractional) tick: places interpolated by id between the two ticks either side."""
    t0 = math.floor(t)
    a = ticks.get(t0)
    b = ticks.get(t0 + 1)
    g = t - t0
    if a is None and b is None:
        return None
    if a is None:
        return b
    if b is None or g <= 0.0:
        return a
    bb = {(uid): (j, p) for j, uid, p in b}
    out = []
    for j, uid, p in a:
        q = bb.get(uid)
        if q is not None and q[0] == j:
            out.append((j, uid, p + (q[1] - p) * g))
        elif q is not None and lanes is not None and j in lanes.lines:
            out.append((j, uid, p + lanes.lines[j]["speed"] * g))  # (onto the next line by the next tick)
        else:
            out.append((j, uid, p))
    return out


def _grid(pts, cell=0.5):
    g = collections.defaultdict(list)
    for i, p in enumerate(pts):
        g[(math.floor(p[0] / cell), math.floor(p[1] / cell))].append(i)
    return g


def match_frame(lanes, game, drawn, items, regions, vrect=None):
    """One frame: every game item in a region (and inside the shaders' view rect) against the drawn items. Returns
    per game item (j, uid, x, y, tx, ty, chain offset, region, matched drawn index or -1, along offset), and the drawn
    items' claimed flags."""
    grid = _grid(drawn)
    used = [False] * len(drawn)
    rows = []
    pairs = []
    for j, uid, place in game:
        L = lanes.lines.get(j)
        if L is None or L["region"] not in regions:
            continue
        x, y, tx, ty = lanes.at(j, place)
        if vrect and not (vrect[0] <= x <= vrect[2] and vrect[1] <= y <= vrect[3]):
            continue
        name = items.get(uid, ("?", 1))[0]
        gi = len(rows)
        rows.append([j, uid, x, y, tx, ty, lanes.offset.get(j, 0.0) + place, L["region"], -1, None])
        cx, cy = math.floor(x / 0.5), math.floor(y / 0.5)
        for gx in (cx - 1, cx, cx + 1):
            for gy in (cy - 1, cy, cy + 1):
                for i in grid.get((gx, gy), ()):
                    d = drawn[i]
                    if d[2] != name:
                        continue
                    ex, ey = d[0] - x, d[1] - y
                    along = ex * tx + ey * ty
                    cross = -ex * ty + ey * tx
                    if abs(cross) > CROSS_TOL or abs(along) >= NEAR:
                        continue
                    pairs.append((abs(along) + 0.25 * abs(cross), gi, i, along))
    # One to one, the closest pairs first (a greedy pass along the lane would let a hole's edge items take
    # their neighbours' drawn items and shift the hole).
    pairs.sort()
    for _, gi, i, along in pairs:
        if used[i] or rows[gi][8] >= 0:
            continue
        used[i] = True
        rows[gi][8] = i
        rows[gi][9] = along
    rows = [tuple(r) for r in rows]
    return rows, used


def region_of_point(x, y, rects):
    for name, (x0, y0, x1, y1) in rects.items():
        if x0 <= x <= x1 + 1 and y0 <= y <= y1 + 1:
            return name
    return None


def holes_in(rows, lanes, min_items=2):
    """Runs of `min_items`+ consecutive game items on one chain with nothing drawn: [(chain, region, [rows])]."""
    out = []
    by_chain = collections.defaultdict(list)
    for r in rows:
        by_chain[lanes.chain.get(r[0], 0)].append(r)
    for c, rs in by_chain.items():
        rs.sort(key=lambda r: r[6])
        run = []
        for r in rs + [None]:
            if r is not None and r[8] < 0:
                run.append(r)
                continue
            if len(run) >= min_items:
                out.append((c, run[0][7], run))
            run = []
    return out


def _track_group_vanish(open_gv, gv_events, chain, region, ids, off0, tiles, x, y, n, t, frame, seg, line):
    """Track a run of >= GROUP_VANISH_MIN_ITEMS consecutive missing items on one chain, accumulating per-frame item-ticks."""
    key = (seg, chain)
    for g in open_gv.get(key, ()):
        if t - g["t1"] <= 4 and (g["ids"] & ids or abs(g["last_off"] - off0) < 0.5):
            dt = max(0.0, t - g["t1"])
            g["t1"] = t
            g["ids"] |= ids
            g["frames"] += 1
            g["last_off"] = off0
            g["item_ticks"] += float(n) * dt
            if n > g["items"]:
                g.update(items=n, x=x, y=y, at_t=t, at_frame=frame)
            if tiles > g["tiles"]:
                g["tiles"] = tiles
            return g
    g = {"chain": chain, "region": region, "seg": seg, "t0": t, "t1": t, "ids": set(ids), "items": n,
         "tiles": tiles, "item_ticks": 0.0, "x": x, "y": y, "at_t": t, "at_frame": frame, "frames": 1,
         "line": line, "counted": True, "last_off": off0}
    open_gv.setdefault(key, []).append(g)
    gv_events.append(g)
    return g


def _expire_group_vanish(open_gv, t):
    for k in list(open_gv):
        open_gv[k] = [g for g in open_gv[k] if t - g["t1"] <= 4]
        if not open_gv[k]:
            del open_gv[k]


def track_hole(open_holes, holes, chain, region, ids, off0, tiles, x, y, n, t, frame, seg, line, counted):
    """One frame's hole (a run of unmatched game items) joined to a hole seen on its chain in the last 4 ticks that
    shares an item or starts within half a tile of it, else a new one. open_holes: chain -> [hole]."""
    for h in open_holes.get(chain, ()):
        if t - h["t1"] <= 4 and (h["ids"] & ids or abs(h["last_off"] - off0) < 0.5):
            h["t1"] = t
            h["ids"] |= ids
            h["frames"] += 1
            h["last_off"] = off0
            if n > h["items"]:
                h.update(items=n, tiles=tiles, x=x, y=y, at_t=t, at_frame=frame)
            return h
    h = {"chain": chain, "region": region, "seg": seg, "t0": t, "t1": t, "ids": set(ids), "items": n, "tiles": tiles,
         "x": x, "y": y, "at_t": t, "at_frame": frame, "frames": 1, "line": line, "counted": counted, "last_off": off0}
    open_holes.setdefault(chain, []).append(h)
    holes.append(h)
    return h


def expire_holes(open_holes, t):
    for c in list(open_holes):
        open_holes[c] = [h for h in open_holes[c] if t - h["t1"] <= 4]
        if not open_holes[c]:
            del open_holes[c]


class Analysis:
    """The whole comparison of one station's recording against the client's frames."""

    motion_materials = None  # Optional diagnostic, per analysis. Keep the normal gate allocation-free here.

    def __init__(self, lanes, ticks, items, frames, rewrites, rects, regions, packed=(), settle_s=SETTLE_S,
                 every=1, segments=None):
        self.lanes, self.items = lanes, items
        # Places from the entry, growing as items move (the game counts from the front).
        L = lanes.lines
        if isinstance(ticks, TickRows):
            # (in place: a fixture's truth is too big for a second copy; sorted by uid as NpFrames wants it)
            if not ticks.entry_places:
                lens = np.zeros(max(L) + 2 if L else 1, np.float32)
                known = np.zeros(len(lens), bool)
                for j, l in L.items():
                    lens[j], known[j] = l["len"], True
                for t in list(ticks.keys()):
                    j, u, p = ticks.arrays(t)
                    ok = (j < len(lens)) & known[np.minimum(j, len(lens) - 1)]
                    p = np.where(ok, lens[np.minimum(j, len(lens) - 1)] - p, p).astype(np.float32)
                    o = np.argsort(u, kind="stable")
                    ticks.put(t, j[o], u[o], p[o])
                ticks.entry_places = True
            self.ticks = ticks
        else:
            self.ticks = {t: [(j, u, (L[j]["len"] - p) if j in L else p) for j, u, p in row] for t, row in ticks.items()}
        ticks = self.ticks
        self.rects = {n: rects[n] for n in regions}
        self.regions = list(regions)
        self.packed = set(packed)
        self.every = max(1, int(every))
        self.segments = segments or [("all", -1e18)]  # (label, from tick)
        t_lo, t_hi = (min(ticks), max(ticks)) if ticks else (0, 0)
        self.t_lo, self.t_hi = t_lo, t_hi
        frames = [f for f in frames if t_lo <= f[1] <= t_hi - 1]
        self.first_t = frames[0][1] if frames else t_lo
        self.frames = frames
        self.rewrites = rewrites
        self.settle_ticks = settle_s * 60.0

    def seg_of(self, t):
        label = self.segments[0][0]
        for lab, t0 in self.segments:
            if t >= t0:
                label = lab
        return label

    def run_np(self):
        F = NpFrames(self.lanes, self.ticks, self.items, self.regions)
        S = collections.defaultdict(lambda: collections.Counter())
        lag = collections.defaultdict(list)
        spread = collections.defaultdict(list)
        open_holes, holes, backs = {}, [], []
        open_gv, gv_events = {}, []
        open_sm, sm_events = {}, []
        prev = None
        self.worst = None
        lone_ri = [ri for ri, n in enumerate(self.regions) if n in LONE_REGIONS]
        self.vanish = VanishTracker(self.lanes)
        rw_ticks, rw_lines = collections.defaultdict(list), collections.defaultdict(list)
        for e in self.rewrites:
            jj = self.lanes.by_key.get(e["key"])
            if jj is not None and e["result"] == 0:
                rw_ticks[self.lanes.chain.get(jj, 0)].append(e["tick"])
                rw_lines[jj].append(e["tick"])
        for d in (rw_ticks, rw_lines):
            for c in d:
                d[c].sort()
        split_ranges = collections.defaultdict(list)
        for jj, Ln in self.lanes.lines.items():
            if Ln.get("type") == "splitter":
                o0 = self.lanes.offset.get(jj, 0.0)
                split_ranges[self.lanes.chain.get(jj, 0)].append((o0, o0 + Ln["len"]))
        self.joint = JointTracker(rw_ticks, rw_lines, split_ranges)
        full_need = np.round(F.length / 0.25 + 0.01)
        ch_lo, ch_hi = {}, {}
        for jj, Ln in self.lanes.lines.items():
            c = self.lanes.chain.get(jj, 0)
            o0 = self.lanes.offset.get(jj, 0.0)
            ch_lo[c] = min(ch_lo.get(c, 1e18), o0)
            ch_hi[c] = max(ch_hi.get(c, -1e18), o0 + Ln["len"])
        rect_list = [(n, self.rects[n]) for n in self.regions]
        for fi, (frame, t, vr, drawn, ms) in enumerate(self.frames):
            if fi % self.every:
                continue
            vrect = (vr[0], vr[1], vr[2], vr[3]) if vr else None
            da = F.drawn(drawn)
            rows, used = match_np(F, t, da, vrect)
            if rows is None:
                if GAP_RESET:
                    prev = None
                continue
            counted = t - self.first_t >= self.settle_ticks
            seg = self.seg_of(t)
            j, uid, x, y, tx, ty, off, reg, match, along, step = rows
            jmiss = []
            ga = F.ticks.get(int(math.floor(t)))
            full_j = None
            if ga is not None:
                ga_j = ga[0]
                ga_j = ga_j[(ga_j >= 0) & (ga_j < len(F.length))]
                full_j = np.bincount(ga_j, minlength=len(F.length))[:len(F.length)] >= full_need
            for i in (np.nonzero(match < 0)[0].tolist() if full_j is not None else ()):
                jj = int(j[i])
                if not full_j[jj]:
                    continue
                c = int(F.chain[jj])
                pl = float(off[i] - F.off[jj])
                o0 = float(F.off[jj])
                joint = (pl <= JOINT_NEAR and o0 > ch_lo.get(c, o0) + 1e-6) or \
                        (pl >= F.length[jj] - JOINT_NEAR and o0 + F.length[jj] < ch_hi.get(c, 0.0) - 1e-6)
                jmiss.append((int(uid[i]), self.regions[int(reg[i])], jj, c, float(x[i]), float(y[i]), joint,
                              float(off[i])))
            self.joint.frame(t, frame, seg, counted, jmiss, set(uid.tolist()))
            if lone_ri:
                dxa, dya, dna = da[0], da[1], da[2]
                vit = []
                for i in np.nonzero(np.isin(reg, lone_ri))[0].tolist():
                    if match[i] >= 0:
                        near = True
                    else:
                        nm = F.item_name.get(int(uid[i]), -1)
                        near = bool(len(dxa)) and bool((((dxa - x[i]) ** 2 + (dya - y[i]) ** 2 <= VANISH_NEAR ** 2)
                                                        & (dna == nm)).any())
                    vit.append((int(uid[i]), self.regions[int(reg[i])], int(j[i]), float(x[i]), float(y[i]),
                                bool(match[i] >= 0), near))
                self.vanish.frame(t, frame, seg, counted, vit)
            if counted:
                for ri, rname in enumerate(self.regions):
                    m = reg == ri
                    if not m.any():
                        continue
                    c = S[(seg, rname)]
                    c["game"] += int(m.sum())
                    mm = m & (match >= 0)
                    c["near"] += int(mm.sum())
                    c["strict"] += int((mm & (np.abs(along) <= STRICT)).sum())
                    sp = F.speed[j[mm]]
                    ok = sp > 0
                    lag[(seg, rname)].extend((-along[mm][ok] / sp[ok]).tolist())
                dx, dy, dn, dl = da
                inv = np.ones(len(dx), bool)
                if vrect:
                    inv = (dx >= vrect[0]) & (dx <= vrect[2]) & (dy >= vrect[1]) & (dy <= vrect[3])
                for rname, (x0, y0, x1, y1) in rect_list:
                    m = inv & (dx >= x0) & (dx <= x1 + 1) & (dy >= y0) & (dy <= y1 + 1)
                    if not m.any():
                        continue
                    c = S[(seg, rname)]
                    c["drawn"] += int(m.sum())
                    c["drawn lattice"] += int((m & (dl == 1)).sum())
                    c["drawn records"] += int((m & (dl == 0)).sum())
                    c["phantoms"] += int((m & ~used).sum())
                    inv = inv & ~m
            # Holes: runs of 2+ unmatched consecutive items along a chain.
            o = np.lexsort((off, F.chain[j]))
            ch, un = F.chain[j][o], match[o] < 0
            now = []
            if un.any():
                k = 0
                n = len(o)
                ol, ul, chl = o.tolist(), un.tolist(), ch.tolist()
                while k < n:
                    if not ul[k]:
                        k += 1
                        continue
                    e = k
                    while e + 1 < n and ul[e + 1] and chl[e + 1] == chl[k]:
                        e += 1
                    if e > k:
                        idx = ol[k:e + 1]
                        now.append((chl[k], self.regions[int(reg[idx[0]])], idx))
                    k = e + 1
            for c, rname, idx in now:
                tiles = float(off[idx[-1]] - off[idx[0]]) + 0.25
                ids = set(uid[idx].tolist())
                track_hole(open_holes, holes, c, rname, ids, float(off[idx[0]]),
                           tiles, float(x[idx[0]]), float(y[idx[0]]), len(idx), t,
                           frame, seg, int(j[idx[0]]), counted)
                if counted and len(idx) >= GROUP_VANISH_MIN_ITEMS:
                    _track_group_vanish(open_gv, gv_events, c, rname, ids, float(off[idx[0]]),
                                        tiles, float(x[idx[0]]), float(y[idx[0]]), len(idx), t,
                                        frame, seg, int(j[idx[0]]))
                if counted and (self.worst is None or len(idx) > self.worst[0]):
                    run = [(int(j[i]), int(uid[i]), float(x[i]), float(y[i]), float(tx[i]), float(ty[i]), float(off[i]),
                            rname, -1, None) for i in idx]
                    self.worst = (len(idx), frame, t, rname, run)
            expire_holes(open_holes, t)
            if counted:
                _expire_group_vanish(open_gv, t)
            cur = {"t": t, "rows": rows, "drawn": da}
            if prev is not None and 0 < t - prev["t"] <= 3 and counted:
                dt = t - prev["t"]
                ri, disp, st = motion_np(F, prev, cur, dt)
                # Frozen: a chain whose game items moved this frame (over 0.01 tile) and most of whose drawn
                # items stand exactly where they stood (a frozen lattice still lies within 0.25 of every item).
                if len(ri):
                    stood = stood_np(prev["drawn"], cur["drawn"], rows[8][ri])
                    # Compare both clocks over the same pair of frames. The
                    # interpolator's derivative at t can be the next burst.
                    # Keep the existing step estimate at transitions or when
                    # the prior frame has no matching UID on this piece.
                    elapsed = st.copy()
                    prior = prev["rows"]
                    if len(prior[1]):
                        at = np.minimum(np.searchsorted(prior[1], uid[ri]), len(prior[1]) - 1)
                        same = (prior[1][at] == uid[ri]) & (prior[0][at] == j[ri])
                        elapsed[same] = off[ri[same]] - prior[6][at[same]]
                    mv = (elapsed > 0.01) & (elapsed < STEP_MAX_FROZEN)
                    chs_all = F.chain[j[ri]]
                    if FROZEN_SLACK is not None:
                        dmv = getattr(self, "_frz_dmove", None)
                        if dmv is None:
                            dmv = self._frz_dmove = collections.defaultdict(list)
                        for c in np.unique(chs_all).tolist():
                            mm = chs_all == c
                            if int(mm.sum()) >= 4:
                                dmv[(seg, c)].append((t, float(stood[mm].mean()) <= 0.5))
                    for c in np.unique(chs_all[mv]).tolist():
                        m = mv & (chs_all == c)
                        n = int(m.sum())
                        if n >= 4:
                            self._frozen_add(seg, self.regions[int(reg[ri[m][0]])], float(stood[m].mean()), n)
                            if self.motion_materials is not None:
                                self._material_counts(uid[ri[m]].tolist(), float(stood[m].mean()) > 0.5)
                            self._frozen_chain(seg, c, float(stood[m].mean()), n, t, j[ri[m]])
                            if FROZEN_SLACK is not None:
                                ev = getattr(self, "_frz_events", None)
                                if ev is None:
                                    ev = self._frz_events = []
                                ev.append((seg, self.regions[int(reg[ri[m][0]])], c, t, n, float(stood[m].mean()) > 0.5))
                    ok_sm = ~np.isnan(disp) & (dt * F.speed[j[ri]] < STEP_MAX_FROZEN)
                    if ok_sm.any():
                        per = {}
                        for jj_i, g_i, d_i in zip(j[ri[ok_sm]].tolist(), st[ok_sm].tolist(), disp[ok_sm].tolist()):
                            e = per.get(jj_i)
                            if e is None:
                                per[jj_i] = [1, g_i, d_i]
                            else:
                                e[0] += 1
                                e[1] += g_i
                                e[2] += d_i
                        self._record_split_motion(per, t, dt, seg, open_sm, sm_events)
                ok = ~np.isnan(disp) & (st <= STEP_MAX_MOTION)
                for kind, m in (("backward", ok & (disp < -BACK_EPS)), ("setback", ok & (disp >= -BACK_EPS) & (disp - st < -SETBACK))):
                    for i in np.nonzero(m)[0].tolist():
                        r = ri[i]
                        backs.append({"seg": seg, "region": self.regions[int(reg[r])], "t": t, "x": float(x[r]),
                                      "y": float(y[r]), "tiles": float(disp[i]), "line": int(j[r]), "kind": kind})
                # speed spread per chain
                if ok.any():
                    rr = ri[ok]
                    v = disp[ok] / dt
                    chs = F.chain[j[rr]]
                    for c in np.unique(chs).tolist():
                        vv = np.sort(v[chs == c])
                        if len(vv) < 4:
                            continue
                        sp = F.speed[j[rr[chs == c][0]]]
                        if sp <= 0:
                            continue
                        lo, hi = vv[int(0.1 * (len(vv) - 1))], vv[int(0.9 * (len(vv) - 1))]
                        spread[(seg, self.regions[int(reg[rr[chs == c][0]])])].append(float((hi - lo) / sp))
            prev = cur
        for h in holes:
            h["ticks"] = h["t1"] - h["t0"]
            h["ids"] = len(h["ids"])
        self.vanish.finish()
        self.joint.finish()
        self._finalize_g0_metrics(gv_events, sm_events)
        self.S, self.lane_stat, self.lag, self.spread, self.holes, self.backs = S, {}, lag, spread, holes, backs
        self._rewrites()
        return self

    def run(self):
        if USE_NP:
            return self.run_np()
        S = collections.defaultdict(lambda: collections.Counter())  # (seg, region) -> counts
        lane_stat = collections.defaultdict(lambda: collections.Counter())  # (seg, region, chain) -> counts
        lag = collections.defaultdict(list)
        spread = collections.defaultdict(list)
        open_holes = {}  # chain -> hole dict
        holes = []
        open_gv, gv_events = {}, []
        open_sm, sm_events = {}, []
        backs = []
        prev = None  # (t, drawn, rows)
        self.worst = None
        self.vanish = VanishTracker(self.lanes)
        for fi, (frame, t, vr, drawn, ms) in enumerate(self.frames):
            if fi % self.every:
                continue
            game = game_at(self.ticks, t, self.lanes)
            if game is None:
                if GAP_RESET:
                    prev = None
                continue
            vrect = (vr[0], vr[1], vr[2], vr[3]) if vr else None
            rows, used = match_frame(self.lanes, game, drawn, self.items, self.regions, vrect)
            counted = t - self.first_t >= self.settle_ticks
            seg = self.seg_of(t)
            if LONE_REGIONS & set(self.regions):
                vit = []
                for r in rows:
                    if r[7] not in LONE_REGIONS:
                        continue
                    nm = self.items.get(r[1], ("?", 1))[0]
                    near = r[8] >= 0 or any(d[2] == nm and (d[0] - r[2]) ** 2 + (d[1] - r[3]) ** 2 <= VANISH_NEAR ** 2
                                            for d in drawn)
                    vit.append((r[1], r[7], r[0], r[2], r[3], r[8] >= 0, near))
                self.vanish.frame(t, frame, seg, counted, vit)
            for r in rows:
                key = (seg, r[7])
                if not counted:
                    continue
                c = S[key]
                c["game"] += 1
                if r[8] >= 0:
                    c["near"] += 1
                    if abs(r[9]) <= STRICT:
                        c["strict"] += 1
                    sp = self.lanes.lines[r[0]]["speed"]
                    if sp > 0:
                        lag[key].append(-r[9] / sp)
                lane_stat[(seg, r[7], self.lanes.chain.get(r[0], 0))]["game"] += 1
            for i, d in enumerate(drawn):
                reg = region_of_point(d[0], d[1], self.rects)
                if reg is None or not counted:
                    continue
                if vrect and not (vrect[0] <= d[0] <= vrect[2] and vrect[1] <= d[1] <= vrect[3]):
                    continue
                S[(seg, reg)]["drawn"] += 1
                S[(seg, reg)]["drawn lattice" if d[3] else "drawn records"] += 1
                if not used[i]:
                    S[(seg, reg)]["phantoms"] += 1
            # Holes, tracked across frames by the ids in them.
            now = holes_in(rows, self.lanes)
            for c, reg, run in now:
                tiles = run[-1][6] - run[0][6] + 0.25
                ids = {r[1] for r in run}
                track_hole(open_holes, holes, c, reg, ids, run[0][6], tiles,
                           run[0][2], run[0][3], len(run), t, frame, seg, run[0][0], counted)
                if counted and len(run) >= GROUP_VANISH_MIN_ITEMS:
                    _track_group_vanish(open_gv, gv_events, c, reg, ids, run[0][6], tiles,
                                        run[0][2], run[0][3], len(run), t, frame, seg, run[0][0])
            expire_holes(open_holes, t)
            if counted:
                _expire_group_vanish(open_gv, t)
            # Backward steps and speed spread: each drawn item against where it was a frame ago (searched
            # where the game's motion says it was), along its lane's tangent.
            if prev is not None and 0 < t - prev[0] <= 3:
                self._motion(prev, (t, drawn, rows), seg, counted, backs, spread)
                if counted:
                    self._split_motion_pure(prev, (t, drawn, rows), seg, open_sm, sm_events)
            prev = (t, drawn, rows)
            if counted:
                for c, reg, run in now:
                    if self.worst is None or len(run) > self.worst[0]:
                        self.worst = (len(run), frame, t, reg, run)
        for h in holes:
            h["ticks"] = h["t1"] - h["t0"]
            h["ids"] = len(h["ids"])
        self.vanish.finish()
        self._finalize_g0_metrics(gv_events, sm_events)
        self.S, self.lane_stat, self.lag, self.spread, self.holes, self.backs = S, lane_stat, lag, spread, holes, backs
        self._rewrites()
        return self

    def _finalize_g0_metrics(self, gv_events, sm_events):
        self.group_vanish = []
        for g in gv_events:
            ticks = g["t1"] - g["t0"]
            if ticks >= GROUP_VANISH_MIN_TICKS:
                g["ticks"] = ticks
                g["ids"] = len(g["ids"])
                self.group_vanish.append(g)
        self.split_motion = []
        for s in sm_events:
            ticks = s["t1"] - s["t0"]
            if ticks >= SPLIT_MOTION_MIN_TICKS:
                s["ticks"] = ticks
                self.split_motion.append(s)

    def _record_split_motion(self, per, t, dt, seg, open_sm, sm_events):
        """Classify lanes with >= SPLIT_MOTION_MIN_ITEMS matched items and track split-motion events per chain."""
        state = {}
        for j_line, (n_items, g_sum, d_sum) in per.items():
            if n_items < SPLIT_MOTION_MIN_ITEMS:
                continue
            g_step = g_sum / n_items
            d_step = d_sum / n_items
            if g_step > 0.01:
                state[j_line] = ("stand" if abs(d_step) < 0.25 * g_step else "move", n_items)
            elif g_step <= 0.005 and d_step > 0.02:
                state[j_line] = ("ahead", n_items)
        by_c = collections.defaultdict(dict)
        for j_line, st_pair in state.items():
            by_c[self.lanes.chain.get(j_line, 0)][j_line] = st_pair
        for c, d in by_c.items():
            kinds = {s[0] for s in d.values()}
            if "move" in kinds and ("stand" in kinds or "ahead" in kinds):
                for j_line, (kind, n_items) in d.items():
                    if kind == "move":
                        continue
                    ek = (seg, j_line, kind)
                    ev = open_sm.get(ek)
                    if ev is not None and t - ev["t1"] <= 3:
                        ev["t1"] = t
                        ev["item_ticks"] += float(n_items) * dt
                        ev["frames"] += 1
                        if n_items > ev["items"]:
                            ev["items"] = n_items
                    else:
                        L = self.lanes.lines[j_line]
                        ev = {"seg": seg, "region": L["region"], "chain": c, "line": int(j_line), "kind": kind,
                              "t0": t, "t1": t, "item_ticks": float(n_items) * dt, "items": n_items, "frames": 1,
                              "x": float(L["pts"][0][0]), "y": float(L["pts"][0][1])}
                        open_sm[ek] = ev
                        sm_events.append(ev)

    def _split_motion_pure(self, prev, cur, seg, open_sm, sm_events):
        """Pure-Python equivalent of motion_np's displacement matching for split-motion (up to STEP_MAX_FROZEN)."""
        t0, d0, _ = prev
        t1, d1, rows = cur
        dt = t1 - t0
        if not d0:
            return
        g0 = _grid(d0, 0.25)
        per = {}
        for r in rows:
            if r[8] < 0:
                continue
            j_line = r[0]
            sp = self.lanes.lines[j_line]["speed"]
            if dt * sp >= STEP_MAX_FROZEN:
                continue
            d = d1[r[8]]
            step = self._game_step_at(r[1], j_line, t1) * dt
            ex, ey = d[0] - r[4] * step, d[1] - r[5] * step
            best, bd = None, 0.125
            cx, cy = math.floor(ex / 0.25), math.floor(ey / 0.25)
            for gx in (cx - 1, cx, cx + 1):
                for gy in (cy - 1, cy, cy + 1):
                    for k in g0.get((gx, gy), ()):
                        q = d0[k]
                        if q[2] != d[2]:
                            continue
                        dd = math.hypot(q[0] - ex, q[1] - ey)
                        if dd < bd:
                            best, bd = q, dd
            if best is None:
                continue
            disp = (d[0] - best[0]) * r[4] + (d[1] - best[1]) * r[5]
            e = per.get(j_line)
            if e is None:
                per[j_line] = [1, step, disp]
            else:
                e[0] += 1
                e[1] += step
                e[2] += disp
        if per:
            self._record_split_motion(per, t1, dt, seg, open_sm, sm_events)

    def _game_step_at(self, uid, j, t):
        """Tiles a tick the game moved this item over [floor(t), floor(t)+1], matching NpFrames.game(t)."""
        t0 = math.floor(t)
        a = self._by_uid(t0)
        b = self._by_uid(t0 + 1)
        p, q = a.get(uid), b.get(uid)
        if p is None or q is None:
            L = self.lanes.lines.get(j) if GAME_STEP_UNKNOWN == "lane" else None  # (round 10, as _game_speed)
            return max(0.0, L["speed"]) if L else 0.0
        if p[0] == q[0]:
            return max(0.0, q[1] - p[1])
        L = self.lanes.lines.get(p[0])
        return max(0.0, L["speed"]) if L else 0.0

    def _motion(self, prev, cur, seg, counted, backs, spread):
        """Each claimed drawn item against the drawn item of its kind nearest to where the game's motion says it
        was a frame ago (within half a gap: identical items can't be told apart further, nor by the eye).
        displacement < -BACK_EPS: a backward step; displacement short of the game's own by over SETBACK: a set-back
        (the stretch drawn behind where it was going: the "replaying" motion). Speeds per chain: the spread."""
        t0, d0, _ = prev
        t1, d1, rows = cur
        dt = t1 - t0
        g0 = _grid(d0, 0.25)
        per_chain = collections.defaultdict(list)
        for r in rows:
            if r[8] < 0:
                continue
            d = d1[r[8]]
            sp = self.lanes.lines[r[0]]["speed"]
            step = self._game_speed(r[1], r[0], t1) * dt
            if step > STEP_MAX_MOTION:
                continue
            ex, ey = d[0] - r[4] * step, d[1] - r[5] * step
            best, bd = None, 0.125
            cx, cy = math.floor(ex / 0.25), math.floor(ey / 0.25)
            for gx in (cx - 1, cx, cx + 1):
                for gy in (cy - 1, cy, cy + 1):
                    for k in g0.get((gx, gy), ()):
                        q = d0[k]
                        if q[2] != d[2]:
                            continue
                        dd = math.hypot(q[0] - ex, q[1] - ey)
                        if dd < bd:
                            best, bd = q, dd
            if best is None:
                continue
            along = (d[0] - best[0]) * r[4] + (d[1] - best[1]) * r[5]
            per_chain[(r[7], self.lanes.chain.get(r[0], 0), sp)].append(along / dt)
            if counted and along < -BACK_EPS:
                backs.append({"seg": seg, "region": r[7], "t": t1, "x": d[0], "y": d[1], "tiles": along,
                              "line": r[0], "kind": "backward"})
            elif counted and along - step < -SETBACK:
                backs.append({"seg": seg, "region": r[7], "t": t1, "x": d[0], "y": d[1], "tiles": along - step,
                              "line": r[0], "kind": "setback"})
        if not counted:
            return
        prev_pos = {(r[0], r[1]): r[6] for r in prev[2]}
        stood_by = collections.defaultdict(list)
        g_same = _grid(d0, 0.25)
        for r in rows:
            if r[8] < 0:
                continue
            before = prev_pos.get((r[0], r[1]))
            elapsed = r[6] - before if before is not None else self._game_speed(r[1], r[0], t1) * dt
            if not 0.01 < elapsed < STEP_MAX_FROZEN:
                continue
            d = d1[r[8]]
            hit = any(abs(d0[k][0] - d[0]) < 0.004 and abs(d0[k][1] - d[1]) < 0.004 and d0[k][2] == d[2]
                      for k in g_same.get((math.floor(d[0] / 0.25), math.floor(d[1] / 0.25)), ()))
            stood_by[(r[7], self.lanes.chain.get(r[0], 0))].append(1.0 if hit else 0.0)
        for (reg, chain), v in stood_by.items():
            if len(v) >= 4:
                self._frozen_add(seg, reg, sum(v) / len(v), len(v))
        for (reg, chain, sp), v in per_chain.items():
            if len(v) < 4 or sp <= 0:
                continue
            v.sort()
            lo, hi = v[int(0.1 * (len(v) - 1))], v[int(0.9 * (len(v) - 1))]
            spread[(seg, reg)].append((hi - lo) / sp)

    def _frozen_chain(self, seg, chain, stood_share, n, t, lines):
        """(v2s-frz diagnostic) per lane chain: moving/frozen items and the frozen frames' ticks (report only; the gate
        counts are _frozen_add's)."""
        d = getattr(self, "frz_chain", None)
        if d is None:
            d = self.frz_chain = {}
        e = d.setdefault((seg, int(chain)), {"moving": 0, "frozen": 0, "ticks": [], "line": int(lines[0])})
        e["moving"] += n
        if stood_share > 0.5:
            e["frozen"] += n
            e["ticks"].append(float(t))

    def frozen_slack(self, seg, reg):
        """(--frozen-slack) the share of moving items frozen with no drawn motion within FROZEN_SLACK ticks either side."""
        if FROZEN_SLACK is None or not getattr(self, "_frz_events", None):
            return None
        import bisect
        dmv = self._frz_dmove
        keys = {}
        moving = frozen = 0
        for (sg, rg, c, t, n, fz) in self._frz_events:
            if sg != seg or rg != reg:
                continue
            moving += n
            if not fz:
                continue
            tl = dmv.get((sg, c), [])
            ts = keys.get((sg, c))
            if ts is None:
                ts = keys[(sg, c)] = [e[0] for e in tl]
            lo = bisect.bisect_left(ts, t - FROZEN_SLACK)
            hi = bisect.bisect_right(ts, t + FROZEN_SLACK)
            if not any(tl[k][1] for k in range(lo, hi)):
                frozen += n
        return (100.0 * frozen / moving) if moving else None

    def _material_counts(self, uids, frozen):
        # Attribute the chain's verdict to its eligible items, without changing the chain threshold.
        for uid in uids:
            bucket = self.motion_materials[self.items.get(uid, ("unknown", 0))[0]]
            bucket["moving"] += 1
            bucket["frozen"] += int(frozen)

    def _frozen_add(self, seg, reg, stood_share, n):
        """A lane chain's frame in which the game moved its items: frozen when over half its drawn items stand exactly
        where they stood the frame before (a lane drawn standing while the game moves it)."""
        if not hasattr(self, "frozen"):
            self.frozen = collections.defaultdict(collections.Counter)
        c = self.frozen[(seg, reg)]
        c["moving"] += n
        if stood_share > 0.5:
            c["frozen"] += n

    def _game_speed(self, uid, j, t):
        """Tiles a tick the game moved this item over the tick before t (0 standing)."""
        a = self._by_uid(math.floor(t) - 1)
        b = self._by_uid(math.floor(t))
        p, q = a.get(uid), b.get(uid)
        if p is None or q is None:
            # (round 10) not in the truth on one side: its lane's speed (NpFrames.game), not standing
            L = self.lanes.lines.get(j) if GAME_STEP_UNKNOWN == "lane" else None
            return L["speed"] if L else 0.0
        if p[0] == q[0]:
            return max(0.0, q[1] - p[1])
        L = self.lanes.lines.get(p[0]) or self.lanes.lines.get(q[0])  # a line outside the recorded set
        return L["speed"] if L else 0.0

    _uid_cache = None

    def _by_uid(self, t):
        if self._uid_cache is None:
            self._uid_cache = collections.OrderedDict()
        c = self._uid_cache.get(t)
        if c is None:
            c = {uid: (j, p) for j, uid, p in self.ticks.get(t, ())}
            self._uid_cache[t] = c
            if len(self._uid_cache) > 8:
                self._uid_cache.popitem(last=False)
        return c

    def _rewrites(self):
        """By region and cause; changing rewrites of untouched lanes (the game's lane full and its ids unchanged in
        number over the 2 ticks either side); holes that start within 2 ticks of a rewrite on their chain."""
        R = collections.defaultdict(collections.Counter)
        near = collections.defaultdict(list)
        count_at = {}

        def counts(t):
            # (per line, only for the ticks round a rewrite: a fixture has thousands of ticks of thousands of items)
            if t not in count_at:
                if isinstance(self.ticks, TickRows):
                    a = self.ticks.arrays(t)
                    if a is None:
                        count_at[t] = {}
                    else:
                        v, n = np.unique(a[0], return_counts=True)
                        count_at[t] = dict(zip(v.tolist(), n.tolist()))
                else:
                    row = self.ticks.get(t)
                    count_at[t] = {} if row is None else collections.Counter(j for j, _, _ in row)
            return count_at[t]
        for e in self.rewrites:
            if not self.t_lo <= e["tick"] <= self.t_hi:
                continue  # (another station's: the log has the whole run's)
            j = self.lanes.by_key.get(e["key"])
            if j is None:
                continue
            L = self.lanes.lines[j]
            reg = L["region"]
            seg = self.seg_of(e["tick"])
            key = (seg, reg)
            R[key]["all"] += 1
            R[key]["%s / %s" % (CAUSES.get(e["cause"], e["cause"]), RESULTS.get(e["result"], e["result"]))] += 1
            if e["result"] == 0:
                R[key]["changed"] += 1
                if len(e["before"]) >= BIG_DROP_MIN_ITEMS and len(e["after"]) == 0:
                    R[key]["big_drops"] += 1
                full = round(L["len"] / 0.25 + 0.01)
                near_counts = [(counts(e["tick"] + d).get(j) if (e["tick"] + d) in self.ticks else None)
                               for d in (-2, -1, 0, 1, 2)]
                untouched = all(c is not None and c >= full for c in near_counts) and full > 0
                if untouched:
                    R[key]["changed untouched"] += 1
                near[self.lanes.chain.get(j, 0)].append(e["tick"])
        for c in near:
            near[c].sort()
        for h in self.holes:
            ts = near.get(h["chain"], [])
            k = bisect.bisect_left(ts, h["t0"] - 2)
            h["after_rewrite"] = k < len(ts) and ts[k] <= h["t0"] + 2
        self.R = R

    # --- the summary -----------------------------------------------------------------------------

    def table(self):
        """Per (segment, region): the numbers and the gate's verdict."""
        out = []
        ticks = max(1.0, (self.t_hi - self.t_lo - self.settle_ticks))
        segs = []
        for lab, _ in self.segments:
            if lab not in segs:
                segs.append(lab)
        for seg in segs:
            for reg in self.regions:
                c = self.S.get((seg, reg), collections.Counter())
                kind = "packed" if reg in self.packed else ("lone" if reg in LONE_REGIONS else "other")
                G = gate_for(kind, reg, self.packed)
                hs = [h for h in self.holes if h["region"] == reg and h["seg"] == seg and h["counted"]
                      and h["tiles"] >= G["hole_min"][0] and h["ticks"] >= G["hole_min"][1]]
                hs_all = [h for h in self.holes if h["region"] == reg and h["seg"] == seg and h["counted"]]
                bk = [b for b in self.backs if b["region"] == reg and b["seg"] == seg and b["kind"] == "backward"]
                sb = [b for b in self.backs if b["region"] == reg and b["seg"] == seg and b["kind"] == "setback"]
                lg = sorted(self.lag.get((seg, reg), []))
                sp = self.spread.get((seg, reg), [])
                rw = self.R.get((seg, reg), collections.Counter())
                fz = getattr(self, "frozen", {}).get((seg, reg), collections.Counter())
                gvs = [g for g in getattr(self, "group_vanish", ()) if g["region"] == reg and g["seg"] == seg]
                sms = [s for s in getattr(self, "split_motion", ()) if s["region"] == reg and s["seg"] == seg]
                jes = [e for e in (self.joint.events if getattr(self, "joint", None) else ())
                       if e["region"] == reg and e["seg"] == seg]
                jd = sorted(e["ticks"] for e in jes)
                row = {
                    "gaps": len(jes), "gaps_min": len(jes) / (ticks / 3600.0),
                    "gaps_ticks_med": jd[len(jd) // 2] if jd else 0, "gaps_ticks_max": jd[-1] if jd else 0,
                    "gaps_rw": sum(1 for e in jes if e["rw"]), "gaps_rwl": sum(1 for e in jes if e["rwl"]),
                    "gaps_joint": sum(1 for e in jes if e["joint"]), "gaps_split": sum(1 for e in jes if e["split"]),
                    "gaps_left_open": sum(1 for e in jes if e["how"] != "back"),
                    "joint": sum(1 for e in jes if e["rw"] and e["joint"]),
                    "joint_ticks_max": max((e["ticks"] for e in jes if e["rw"] and e["joint"]), default=0),
                    "gap_events": _gap_sample(jes),
                    "segment": seg, "region": reg, "kind": kind,
                    "game_items": c["game"], "drawn": c["drawn"],
                    "drawn_pct": 100.0 * c["near"] / c["game"] if c["game"] else None,
                    "strict_pct": 100.0 * c["strict"] / c["game"] if c["game"] else None,
                    "phantom_pct": 100.0 * c["phantoms"] / c["drawn"] if c["drawn"] else None,
                    "lattice_pct": 100.0 * c["drawn lattice"] / c["drawn"] if c["drawn"] else None,
                    "holes": len(hs), "holes_any": len(hs_all),
                    "hole_items_max": max((h["items"] for h in hs_all), default=0),
                    "hole_tiles_max": max((h["tiles"] for h in hs_all), default=0.0),
                    "hole_ticks_max": max((h["ticks"] for h in hs_all), default=0.0),
                    "holes_after_rewrite": sum(1 for h in hs_all if h.get("after_rewrite")),
                    "group_vanish": len(gvs),
                    "group_vanish_items_max": max((g["items"] for g in gvs), default=0),
                    "group_vanish_tiles_max": max((g["tiles"] for g in gvs), default=0.0),
                    "group_vanish_ticks_max": max((g["ticks"] for g in gvs), default=0.0),
                    "group_vanish_item_ticks": sum(g["item_ticks"] for g in gvs),
                    "backward": len(bk),
                    "setbacks": len(sb),
                    "spread_max": max(sp) if sp else None,
                    "frozen_pct": (100.0 * fz["frozen"] / fz["moving"]) if fz["moving"] else None,
                    "frozen_slack_pct": self.frozen_slack(seg, reg),
                    "split_motion": len(sms),
                    "split_motion_stand": sum(1 for s in sms if s["kind"] == "stand"),
                    "split_motion_ahead": sum(1 for s in sms if s["kind"] == "ahead"),
                    "split_motion_item_ticks": sum(s["item_ticks"] for s in sms),
                    "spread_frames_over_25pct": sum(1 for v in sp if v > 0.25),
                    "lag_median": lg[len(lg) // 2] if lg else None,
                    "lag_p95": lg[int(0.95 * (len(lg) - 1))] if lg else None,
                    "rewrites_s": 60.0 * rw["all"] / ticks,
                    "rewrites_changed_s": 60.0 * rw["changed"] / ticks,
                    "untouched_rewrites": rw["changed untouched"],
                    "big_drops": rw["big_drops"],
                    "rewrites_by_cause": {k: v for k, v in rw.items() if " / " in k},
                }
                vt0 = getattr(self, "vanish", None)
                sp_first = [f[2] for f in (vt0.first if vt0 else ()) if f[1] == reg and f[0] == seg and len(f) > 5
                            and f[5] == "splitter" and f[2] is not None]
                row.update({
                    "split_first_n": len(sp_first),
                    "split_first_late1": sum(1 for d in sp_first if d >= 1),
                    "split_first_late3": sum(1 for d in sp_first if d >= 3),
                    "split_first_late6": sum(1 for d in sp_first if d >= 6),
                    "split_first_med": sorted(sp_first)[len(sp_first) // 2] if sp_first else None,
                })
                if reg in LONE_REGIONS:
                    vt = getattr(self, "vanish", None)
                    ves = [e for e in (vt.events if vt else ()) if e["region"] == reg and e["seg"] == seg]
                    fs = [f for f in (vt.first if vt else ()) if f[1] == reg and f[0] == seg]
                    row.update({
                        "vanish": len(ves),
                        "vanish_back": sum(1 for e in ves if e["how"] == "back"),
                        "vanish_splitter": sum(1 for e in ves if e["at_splitter"]),
                        "vanish_ticks_max": max((e["ticks"] for e in ves), default=0),
                        "vanish_events": sorted(ves, key=lambda e: e["t0"])[:40],
                        "first_n": len(fs),
                        "first_late": sum(1 for f in fs if f[2] is None or f[2] > FIRST_LATE),
                        "first_max": max((f[2] for f in fs if f[2] is not None), default=None),
                    })
                row["verdict"] = verdict(row, G)
                out.append(row)
        dump = os.environ.get("ZENITH_FRZ_DUMP")
        if dump and getattr(self, "frz_chain", None):
            with open(dump, "w") as fh:
                json.dump([{"seg": k[0], "chain": k[1], **v} for k, v in self.frz_chain.items()], fh)
        return out


# No verdict without these (DrawnGate; a run that misses one is INVALID, never PASS). Chosen from kept window recordings of
# the release test (30 s, 1920x1080, this desktop; 18 states): 99.0-99.4 % of their seconds judged, 0.02-0.23 s the longest
# stretch without a new drawn moment, 61-86 frames a second. None of a slower PC yet.
JUDGED_MIN = 0.90      # of the recorded seconds must have been compared
STALL_MAX_S = 0.5      # longest stretch (s) in which the drawn tick passed no new moment
FRAMES_MIN = 20.0      # compared frames a recorded second


class DrawnGate:
    """Did the picture keep moving, and was nearly all of the recording compared? The client's frames one by one, whether they
    could be compared or not; only those drawing a moment inside the game's record (first..last tick) are looked at."""

    def __init__(self):
        self.judged, self.frames, self.skipped, self.stall = 0.0, 0, 0, 0.0
        self.best, self.since, self.last_t = None, None, None

    def add(self, t, clock, compared=True):
        """t: the drawn tick; clock: seconds on a clock that runs whether the picture does or not (the frame's wall time, or
        the live game tick / 60), None: there is none; compared: the frame was compared with the game."""
        if clock is None:
            clock = t / 60.0  # (only jumps can be told; a stopped picture shows in the seconds judged)
        if self.since is not None:
            self.stall = max(self.stall, clock - self.since)
        if self.best is None or t > self.best + 1e-3:
            self.best, self.since = t, clock
        if not compared:
            self.skipped += 1
            return
        self.judged += 1.0 if self.last_t is None else min(4.0, max(0.0, t - self.last_t))
        self.last_t = t
        self.frames += 1

    def numbers(self, recorded_s):
        rec = max(recorded_s or 0.0, 1e-9)
        return {"recorded_s": round(recorded_s or 0.0, 1), "judged_s": round(self.judged / 60.0, 1),
                "judged_share": round(self.judged / 60.0 / rec, 3), "stall_s": round(self.stall, 2),
                "frames_judged": self.frames, "frames_skipped": self.skipped, "frames_s": round(self.frames / rec, 1)}


def drawn_why(n):
    """Why DrawnGate.numbers() allow no verdict ([]: they do)."""
    why = []
    if not n["recorded_s"] or n["judged_share"] < JUDGED_MIN:
        why.append("only %.1f of %.1f recorded seconds were judged (at least %.0f %%)" % (n["judged_s"], n["recorded_s"], 100 * JUDGED_MIN))
    if n["stall_s"] > STALL_MAX_S:
        why.append("the drawn moment stood still for %.2f s (at most %g s)" % (n["stall_s"], STALL_MAX_S))
    if n["frames_s"] < FRAMES_MIN:
        why.append("%.1f frames a recorded second were judged (at least %g)" % (n["frames_s"], FRAMES_MIN))
    return why


def drawn_text(n, ups=None, fps=None):
    """The numbers said beside every verdict."""
    return ("seconds recorded %.1f, judged %.1f; longest stretch without a new drawn moment %.2f s; frames judged %d; UPS %s; fps %s" % (
        n["recorded_s"], n["judged_s"], n["stall_s"], n["frames_judged"], "?" if ups is None else "%.1f" % ups,
        "?" if fps is None else "%.0f" % fps))


def verdict(row, G):
    """PASS / FAIL (with why) of one row against its gate; "NO DATA" when the game had nothing there."""
    if not row["game_items"]:
        return "NO DATA"
    why = []
    if G["drawn_pct"] is not None and (row["drawn_pct"] or 0.0) < G["drawn_pct"] - 1e-9:
        why.append("drawn %.2f%% < %g%%" % (row["drawn_pct"] or 0.0, G["drawn_pct"]))
    if G["phantom_pct"] is not None and (row["phantom_pct"] or 0.0) > G["phantom_pct"]:
        why.append("phantoms %.2f%% > %g%%" % (row["phantom_pct"], G["phantom_pct"]))
    if G["holes"] is not None and row["holes"] > G["holes"]:
        why.append("%d holes" % row["holes"])
    if G["backward"] is not None and row["backward"] is not None and row["backward"] > G["backward"]:
        why.append("%d backward steps" % row["backward"])
    if G.get("frozen_pct") is not None and (row.get("frozen_pct") or 0.0) > G["frozen_pct"]:
        why.append("%.2f%% of moving items drawn frozen" % row["frozen_pct"])
    if G["untouched_rewrites"] is not None and row["untouched_rewrites"] > G["untouched_rewrites"]:
        why.append("%d rewrites changed untouched lanes" % row["untouched_rewrites"])
    if G.get("big_drops") is not None and (row.get("big_drops") or 0) > G["big_drops"]:
        why.append("%d big-drop lane wipes (>=%d items -> [])" % (row["big_drops"], BIG_DROP_MIN_ITEMS))
    if G.get("split_motion") is not None and (row.get("split_motion") or 0) > G["split_motion"]:
        why.append("%d split-motion events" % row["split_motion"])
    if G.get("gaps") is not None and (row.get("gaps") or 0) > G["gaps"]:
        why.append("%d gaps on full lanes (%.1f a minute, longest %d ticks)" % (row["gaps"], row.get("gaps_min", 0.0),
                                                                              row.get("gaps_ticks_max", 0)))
    if G.get("joint") is not None and (row.get("joint") or 0) > G["joint"]:
        why.append("%d items gone at a joint after a rewrite (longest %d ticks)" % (row["joint"], row.get("joint_ticks_max", 0)))
    if G.get("group_vanish") is not None and (row.get("group_vanish") or 0) > G["group_vanish"]:
        why.append("%d group vanishes" % row["group_vanish"])
    if G.get("vanish") is not None and row.get("vanish", 0) > G["vanish"]:
        why.append("%d lone items vanished (%d came back, %d at the splitter, longest %d ticks)" % (
            row["vanish"], row.get("vanish_back", 0), row.get("vanish_splitter", 0), row.get("vanish_ticks_max", 0)))
    if G.get("first_late") is not None and row.get("first_late", 0) > G["first_late"]:
        why.append("%d of %d items first drawn over %d ticks after the game had them" % (
            row["first_late"], row.get("first_n", 0), FIRST_LATE))
    if why:
        return "FAIL: " + ", ".join(why)
    # The owner's pass mark is the gate; the ideal is the packed gate (100% drawn, nothing wrong): say how far.
    if G is IDEAL:
        return "PASS (ideal)"
    short = verdict(row, IDEAL)
    return "PASS (ideal)" if short.startswith("PASS") else "PASS; short of ideal: " + short[len("FAIL: "):]


def matched_bus_diagnostic(an, ticks, clocks, *, detailed=False):
    """Rescore a stationary, single-region recording on identical frames. Never changes the gate.
    Pass the original truth to avoid converting noncompact lane positions twice.
    """
    if detailed and not USE_NP:
        raise ValueError("NumPy required for full-lane gap diagnostics")
    if len(an.regions) != 1 or len(an.segments) != 1:
        return None
    rect = an.rects[an.regions[0]]
    full, inner, drawn, aligned = [], [], [], []
    for frame in an.frames:
        f, t, view, points, ms = frame
        draw_t = clocks.get(f, (None, None))[1]
        if draw_t is None or not an.t_lo <= draw_t <= an.t_hi - 1:
            continue
        x0, y0, x1, y1 = view[:4] if view else rect
        cut = (max(x0, rect[0]), max(y0, rect[1]), min(x1, rect[2]), min(y1, rect[3]))
        if cut[0] >= cut[2] or cut[1] >= cut[3]:
            continue
        full.append(frame)
        inner.append((f, t, cut, points, ms))
        drawn.append((f, draw_t, cut, points, ms))
        if detailed:
            aligned.append((f, draw_t, view, points, ms))
    if not full:
        return None

    def score(frames):
        check = Analysis(an.lanes, ticks, an.items, frames, an.rewrites, an.rects, an.regions,
                         packed=an.packed, every=an.every, settle_s=an.settle_ticks / 60)
        if detailed:
            check.motion_materials = collections.defaultdict(collections.Counter)
        check.run()
        row = check.table()[0]
        counts = collections.Counter(h["items"] for h in check.holes)
        if detailed:
            for event in check.joint.events:
                name = an.items.get(event["uid"], ("unknown", 0))[0]
                check.motion_materials[name]["gaps"] += 1
            return {**{k: row[k] for k in ("game_items", "strict_pct", "drawn_pct", "phantom_pct",
                                           "gaps", "gaps_joint", "gaps_ticks_max", "holes", "holes_any",
                                           "backward", "frozen_pct", "group_vanish", "untouched_rewrites")},
                    "materials": dict(check.motion_materials)}
        return {**{k: row[k] for k in ("game_items", "gaps", "gaps_joint", "holes", "holes_any", "frozen_pct")},
                "hole_sizes": dict(sorted(counts.items()))}

    result = {"frames": len(full), "view": score(full), "inner": score(inner), "draw": score(drawn)}
    if detailed:
        result["aligned"] = score(aligned)
    result["outside_item_frames"] = result["view"]["game_items"] - result["inner"]["game_items"]
    return result


def draw_clock_offset_stats(frames, clocks):
    """Strictly informational stats for (t - t2[0]) draw-clock lag across frames carrying v2 t2[0] timestamps."""
    diffs = []
    for f in frames:
        c = clocks.get(int(f[0]))
        if c is not None and c[1] is not None:
            diffs.append(float(f[1]) - float(c[1]))
    if not diffs:
        return None
    diffs.sort()
    n = len(diffs)
    return {
        "lag_med": round(diffs[n // 2], 3),
        "lag_p95": round(diffs[min(n - 1, int(n * 0.95))], 3),
        "n": n,
    }


def fmt(v, f="%.1f"):
    return "-" if v is None else (f % v)


def format_table(rows, title=""):
    lines = []
    if title:
        lines.append(title)
    hdr = ("%-10s %-26s %7s %7s %7s %6s %5s %10s %5s %6s %6s %6s %5s %5s %8s %8s %7s %6s %5s %6s %9s %9s  %s" % (
        "segment", "region", "drawn%", "strict%", "phant%", "lat%", "holes", "worst", "gvan", "backs", "setbk", "spread", "frz%",
        "splt", "lag50/95", "rw/s", "rwchg/s", "untch", "bdrop", "bsKB/s", "UPS av/lo", "fps av/1%", "verdict"))
    lines.append(hdr)
    lines.append("-" * len(hdr))
    for r in rows:
        worst = "%di/%.1ft/%dt" % (r["hole_items_max"], r["hole_tiles_max"], r["hole_ticks_max"]) if r["holes_any"] else "-"
        lines.append("%-10s %-26s %7s %7s %7s %6s %5s %10s %5s %6s %6s %6s %5s %5s %8s %8s %7s %6d %5s %6s %9s %9s  %s" % (
            r["segment"].split(" ")[0][:10], r["region"], fmt(r["drawn_pct"], "%.2f"), fmt(r["strict_pct"], "%.1f"),
            fmt(r["phantom_pct"], "%.2f"), fmt(r["lattice_pct"], "%.0f"), "%d/%d" % (r["holes"], r["holes_any"]),
            worst, fmt(r.get("group_vanish"), "%d"), fmt(r["backward"], "%d"), fmt(r["setbacks"], "%d"),
            fmt(r["spread_max"], "%.2f"), fmt(r.get("frozen_pct"), "%.1f"), fmt(r.get("split_motion"), "%d"),
            "%s/%s" % (fmt(r["lag_median"]), fmt(r["lag_p95"])), fmt(r["rewrites_s"]), fmt(r["rewrites_changed_s"]),
            r["untouched_rewrites"], fmt(r.get("big_drops"), "%d"), fmt(r.get("bs_kb_s")),
            "%s/%s" % (fmt(r.get("ups_avg"), "%.0f"), fmt(r.get("ups_min"), "%.0f")),
            "%s/%s" % (fmt(r.get("fps_avg"), "%.0f"), fmt(r.get("fps_low1"), "%.0f")), r["verdict"]))
    for r in rows:
        if r.get("split_first_n"):
            lines.append("splitter-line items first drawn (%s %s): n %d, late >=1 tick %d, >=3 %d, >=6 %d, median %s ticks" % (
                r.get("segment", r.get("seg", "")), r.get("region", ""), r["split_first_n"], r["split_first_late1"],
                r["split_first_late3"], r["split_first_late6"], r["split_first_med"]))
    lines.append("holes: counted by the gate / all (2+ items); worst: items/tiles/ticks; gvan: group vanishes (%d+ consecutive "
                 "missing items for %d+ ticks); backs: drawn items moving against the belt between frames; setbk: falling over "
                 "%.2f tile behind the game's step in one frame; spread: p90-p10 of a lane's drawn speeds over belt speed (max "
                 "frame); frz%%: moving items on lanes drawn at under half the game's speed; splt: split-motion lane events (a "
                 "lane standing or running ahead while another in its chain moves); lag in ticks (+ behind; packed lanes only "
                 "modulo one gap); rw: the simulation's lane rewrites a second, all / changing; untch: changing rewrites of "
                 "untouched lanes; bdrop: rewrites wiping >= %d items to empty"
                 % (GROUP_VANISH_MIN_ITEMS, GROUP_VANISH_MIN_TICKS, SETBACK, BIG_DROP_MIN_ITEMS))
    for r in rows:
        if r.get("frozen_slack_pct") is not None:
            lines.append("%s %s: frz_slack%% %.1f (frozen with the drawn lane standing within %s ticks either side; frz%% %s)" % (
                r["segment"].split(" ")[0], r["region"], r["frozen_slack_pct"], FROZEN_SLACK,
                "-" if r.get("frozen_pct") is None else "%.1f" % r["frozen_pct"]))
    for r in rows:
        if r.get("gaps"):
            lines.append("%s %s: gaps on full lanes (an item drawn nowhere %d+ frames): %d, %.1f a minute, median %d "
                         "longest %d ticks; %d within %d ticks after a rewrite on the chain (%d on the line), %d at a joint, "
                         "%d near a splitter, %d not back; joint+rewrite %d (longest %d ticks)" % (
                             r["segment"].split(" ")[0], r["region"], JOINT_MIN_FRAMES, r["gaps"], r["gaps_min"],
                             r["gaps_ticks_med"], r["gaps_ticks_max"], r["gaps_rw"], JOINT_AFTER, r["gaps_rwl"],
                             r["gaps_joint"], r["gaps_split"], r["gaps_left_open"], r["joint"], r["joint_ticks_max"]))
    for r in rows:
        if "vanish" not in r:
            continue
        lines.append("%s %s: lone items vanished %d (back %d, at the splitter %d, longest %d ticks; nothing of its kind "
                     "drawn within %.1f tile for %d+ ticks after it was drawn), items onto the belt %d, first drawn late "
                     "(over %d ticks or never) %d, slowest %s ticks" % (
                         r["segment"].split(" ")[0], r["region"], r["vanish"], r["vanish_back"], r["vanish_splitter"],
                         r["vanish_ticks_max"], VANISH_NEAR, VANISH_MIN_TICKS, r["first_n"], FIRST_LATE,
                         r["first_late"], fmt(r["first_max"], "%d")))
    return "\n".join(lines)


def gates_text():
    lines = ["Gates (after a %g s settle; gate %s):" % (SETTLE_S, GATE_MODE)]
    if GATE_MODE != "old":
        lines.append("  coherent motion (new gate) on full-lane regions (packed rows, a --save region) on top of their "
                     "own: split-motion events 0, group vanishes 0, backward steps 0, frozen <= %g%% (packed 0), "
                     "rewrites changing untouched lanes 0, big-drop lane wipes 0 (--gate old: without these)"
                     % MOTION_FROZEN_PCT)
    for k, G in GATES.items():
        if k == "lone":
            lines.append("  lone   as other, plus no lone item vanishing (nothing of its kind within %.1f tile for %d+ "
                         "ticks after it was drawn) and none first drawn over %d ticks after the game had it" % (
                             VANISH_NEAR, VANISH_MIN_TICKS, FIRST_LATE))
            continue
        lines.append("  %-6s drawn >= %s%% within %.2f tile, phantoms <= %s%%, holes %s (counted from %g tiles, %d ticks),"
                     " backward steps %s, frozen %s%%, rewrites changing untouched lanes %s" % (
                         k, G["drawn_pct"], NEAR, "any" if G["phantom_pct"] is None else G["phantom_pct"],
                         G["holes"], G["hole_min"][0], G["hole_min"][1],
                         "any" if G["backward"] is None else G["backward"],
                         "any " if G.get("frozen_pct") is None else G["frozen_pct"],
                         "any" if G["untouched_rewrites"] is None else G["untouched_rewrites"]))
    return "\n".join(lines)


def compare_regressions(rows_a, rows_b, *, valid_a=True, valid_b=True,
                        rw_ratio=COMPARE_RW_RATIO, rw_abs=COMPARE_RW_ABS,
                        frz_delta=COMPARE_FRZ_DELTA, big_drops_delta=COMPARE_BIG_DROPS_DELTA):
    """Side-by-side regression gate for A vs B rows (catches PASS->FAIL, rw/s spikes, big_drops wipes, frz% jumps, and INVALID sides)."""
    def row_key(r):
        return (str(r.get("segment", "all")).split(" ")[0], str(r.get("region", "")))

    def is_row_invalid(r):
        if r is None:
            return False
        return r.get("valid") is False or str(r.get("verdict", "")).startswith("INVALID")

    def base_verdict(r):
        v = str(r.get("verdict", ""))
        if v.startswith("INVALID") and r.get("verdict_gates"):
            return str(r["verdict_gates"])
        return v

    by_a = {row_key(r): r for r in rows_a}
    by_b = {row_key(r): r for r in rows_b}
    keys = list(by_a.keys())
    for k in by_b:
        if k not in by_a:
            keys.append(k)

    invalid_reasons = []
    if not valid_a:
        invalid_reasons.append("side A marked invalid (the game or the client was too slow)")
    if not valid_b:
        invalid_reasons.append("side B marked invalid (the game or the client was too slow)")
    for side, rs in (("A", rows_a), ("B", rows_b)):
        bad_rs = [str(r.get("verdict", "INVALID")) for r in rs if is_row_invalid(r)]
        if bad_rs:
            invalid_reasons.append("%s invalid station row: %s" % (side, bad_rs[0]))

    out_rows = []
    regressions = []
    any_b_fail = False
    for seg, reg in keys:
        ra = by_a.get((seg, reg))
        rb = by_b.get((seg, reg))
        va = base_verdict(ra) if ra else "MISSING"
        vb = base_verdict(rb) if rb else "MISSING"
        rw_a = float((ra or {}).get("rewrites_s") or 0.0)
        rw_b = float((rb or {}).get("rewrites_s") or 0.0)
        bd_a = int((ra or {}).get("big_drops") or 0)
        bd_b = int((rb or {}).get("big_drops") or 0)
        fz_a = (ra or {}).get("frozen_pct")
        fz_b = (rb or {}).get("frozen_pct")
        row_regs = []
        if rb and va.startswith("PASS") and vb.startswith("FAIL"):
            row_regs.append("PASS -> FAIL (%s)" % vb)
        if rb and rw_b >= max(rw_a * rw_ratio, rw_a + rw_abs) and rw_b >= rw_abs:
            row_regs.append("rw/s %.1f -> %.1f" % (rw_a, rw_b))
        if rb and bd_b > bd_a + big_drops_delta:
            row_regs.append("big_drops %d -> %d" % (bd_a, bd_b))
        if ra and rb and fz_a is not None and fz_b is not None and (float(fz_b) - float(fz_a)) >= frz_delta:
            row_regs.append("frz%% %.1f -> %.1f" % (float(fz_a), float(fz_b)))
        if vb.startswith("FAIL"):
            any_b_fail = True
        row_invalid = is_row_invalid(ra) or is_row_invalid(rb) or (not valid_a) or (not valid_b)
        for msg in row_regs:
            regressions.append("%s %s: %s" % (seg, reg, msg))
        status = "INVALID" if row_invalid else ("REGRESSION: " + "; ".join(row_regs) if row_regs else ("FAIL" if vb.startswith("FAIL") else "OK"))
        out_rows.append({
            "segment": seg, "region": reg,
            "drawn_a": (ra or {}).get("drawn_pct"), "drawn_b": (rb or {}).get("drawn_pct"),
            "frozen_a": fz_a, "frozen_b": fz_b,
            "rw_s_a": rw_a, "rw_s_b": rw_b,
            "big_drops_a": bd_a, "big_drops_b": bd_b,
            "verdict_a": va, "verdict_b": vb,
            "regressions": row_regs, "status": status,
        })

    valid = bool(valid_a and valid_b and not invalid_reasons and (rows_a or rows_b))
    if not rows_a and not rows_b:
        valid = False
        invalid_reasons.append("no comparison rows")
    if not valid:
        status, passed, code = "INVALID", None, 2
    elif regressions:
        status, passed, code = "FAIL (REGRESSION)", False, 1
    elif any_b_fail:
        status, passed, code = "FAIL", False, 1
    else:
        status, passed, code = "PASS", True, 0
    return {
        "valid": valid, "pass": passed, "status": status, "exit_code": code,
        "regressions": regressions, "invalid_reasons": invalid_reasons, "rows": out_rows,
    }


def format_compare_summary(cmp_res, label_a="A", label_b="B"):
    """Prominent side-by-side compare summary highlighting rw/s, big_drops, frz%, PASS->FAIL, and INVALID."""
    title = "COMPARE REGRESSION GATE (%s -> %s)" % (label_a, label_b)
    hdr = "%-10s %-26s %13s %11s %13s %9s  %-14s  %s" % (
        "segment", "region", "drawn% A->B", "frz% A->B", "rw/s A->B", "bdrop A->B", "verdict A->B", "gate")
    lines = [title, "-" * len(hdr), hdr, "-" * len(hdr)]
    for r in cmp_res.get("rows", ()):
        da = fmt(r.get("drawn_a"), "%.1f")
        db = fmt(r.get("drawn_b"), "%.1f")
        fa = fmt(r.get("frozen_a"), "%.1f")
        fb = fmt(r.get("frozen_b"), "%.1f")
        rwa = "%.1f" % r["rw_s_a"]
        rwb = "%.1f" % r["rw_s_b"]
        bda = "%d" % r["big_drops_a"]
        bdb = "%d" % r["big_drops_b"]
        va = str(r.get("verdict_a", "")).split(":", 1)[0].split(";", 1)[0][:6]
        vb = str(r.get("verdict_b", "")).split(":", 1)[0].split(";", 1)[0][:6]
        lines.append("%-10s %-26s %13s %11s %13s %9s  %-14s  %s" % (
            r["segment"][:10], r["region"][:26], "%s->%s" % (da, db), "%s->%s" % (fa, fb),
            "%s->%s" % (rwa, rwb), "%s->%s" % (bda, bdb), "%s->%s" % (va, vb), r["status"]))
    for msg in cmp_res.get("invalid_reasons", ()):
        lines.append("  INVALID: " + msg)
    for msg in cmp_res.get("regressions", ()):
        lines.append("  REGRESSION: " + msg)
    lines.append("COMPARE VERDICT: %s" % cmp_res.get("status", "INVALID"))
    return "\n".join(lines)


def drawn_only(frames, rects, lanes_hint=None, every=1):
    """A replay's report (no game truth): per region, holes in packed rows seen from the drawn items alone (gaps over
    0.4 tile between neighbours along a row, away from its ends), backward steps (a drawn item that moved west on
    an east-going row between frames: rows are found from the drawn points), speed spread per row. Rows are runs of
    drawn points with the same rounded y (the track's belts run east; for a save, any)."""
    out = collections.defaultdict(collections.Counter)
    prev = None
    for fi, (frame, t, vr, drawn, ms) in enumerate(frames):
        if every > 1 and fi % every not in (0, 1):
            prev = None if fi % every else prev
            continue
        if every > 1 and fi % every == 0:
            prev = None  # (a pair is this frame and the next: backward steps need consecutive frames)
        rows = collections.defaultdict(list)
        for d in drawn:
            reg = region_of_point(d[0], d[1], rects) if rects else "all"
            if reg is None:
                continue
            rows[(reg, round(d[1] * 8))].append(d[0])
        for (reg, _), xs in rows.items():
            xs.sort()
            out[reg]["rows"] += 1
            out[reg]["items"] += len(xs)
            for a, b in zip(xs, xs[1:]):
                if b - a > 0.4:
                    out[reg]["gaps"] += 1
        if prev is not None:
            pr = collections.defaultdict(list)
            for d in prev:
                reg = region_of_point(d[0], d[1], rects) if rects else "all"
                if reg is not None:
                    pr[(reg, round(d[1] * 8))].append(d[0])
            for key, xs in rows.items():
                ps = sorted(pr.get(key, []))
                if not ps:
                    continue
                for x in xs:
                    k = bisect.bisect_left(ps, x - 0.06)
                    if k < len(ps) and ps[k] < x + 0.06 and ps[k] - x > BACK_EPS:
                        out[key[0]]["backward"] += 1
        prev = drawn
    return out


# --- numpy path (the same matching, a frame at a time in arrays) ----------------------------------------

def _cell_pairs(ax, ay, bx, by, cell):
    """Index pairs (i in a, k in b) whose points share or neighbour a cell of `cell` tiles."""
    ka = np.floor(ax / cell).astype(np.int64)
    la = np.floor(ay / cell).astype(np.int64)
    kb = np.floor(bx / cell).astype(np.int64) * 1000003 + np.floor(by / cell).astype(np.int64)
    order = np.argsort(kb, kind="stable")
    kbs = kb[order]
    out_i, out_k = [], []
    idx = np.arange(len(ax))
    for dx in (-1, 0, 1):
        for dy in (-1, 0, 1):
            key = (ka + dx) * 1000003 + (la + dy)
            lo = np.searchsorted(kbs, key, "left")
            hi = np.searchsorted(kbs, key, "right")
            cnt = hi - lo
            if len(cnt) == 0:
                continue
            for k in range(int(cnt.max())):
                m = cnt > k
                out_i.append(idx[m])
                out_k.append(order[lo[m] + k])
    if not out_i:
        return np.zeros(0, np.int64), np.zeros(0, np.int64)
    return np.concatenate(out_i), np.concatenate(out_k)


class NpFrames:
    """The game's items per tick as arrays (place along line -> world point and tangent), the drawn per frame."""

    def __init__(self, lanes, ticks, items, regions):
        self.lanes = lanes
        self.regions = list(regions)
        self.names = {}
        self.item_name = {}
        for uid, (nm, _) in items.items():
            self.item_name[uid] = self.name_id(nm)
        self.ticks = {}
        max_tick_j = 0
        if isinstance(ticks, TickRows):
            for t in ticks.keys():
                j, uid, p = ticks.arrays(t)  # (sorted by uid already, Analysis)
                if len(j):
                    self.ticks[t] = (j, uid, p)
                    mj = int(j.max())
                    if mj > max_tick_j:
                        max_tick_j = mj
        else:
            for t, row in ticks.items():
                if not row:
                    continue
                a = np.array(row, dtype=np.float64)
                j = a[:, 0].astype(np.int64)
                uid = a[:, 1].astype(np.int64)
                o = np.argsort(uid)
                self.ticks[t] = (j[o], uid[o], a[o, 2])
                mj = int(j.max())
                if mj > max_tick_j:
                    max_tick_j = mj
        js = sorted(lanes.lines)
        jmax = max(max(js) if js else 0, getattr(lanes, "max_j", 0), max_tick_j) + 1
        self.base = np.zeros(jmax, np.int64)
        self.nseg = np.ones(jmax, np.int64)
        self.length = np.ones(jmax)
        self.speed = np.zeros(jmax)
        self.chain = np.zeros(jmax, np.int64)
        self.off = np.zeros(jmax)
        self.reg = np.full(jmax, -1, np.int64)
        px, py = [], []
        b = 0
        for j in js:
            L = lanes.lines[j]
            pts = L["pts"]
            self.base[j] = b
            self.nseg[j] = len(pts) - 1
            self.length[j] = L["len"] if L["len"] > 0 else 1.0
            self.speed[j] = L["speed"]
            self.chain[j] = lanes.chain.get(j, 0)
            self.off[j] = lanes.offset.get(j, 0.0)
            self.reg[j] = self.regions.index(L["region"]) if L["region"] in self.regions else -1
            px += [q[0] for q in pts]
            py += [q[1] for q in pts]
            b += len(pts)
        self.px, self.py = np.array(px or [0.0, 0.0]), np.array(py or [0.0, 0.0])

    def name_id(self, nm):
        if nm not in self.names:
            self.names[nm] = len(self.names) + 1
        return self.names[nm]

    def _safe_speed(self, j):
        n = len(self.speed)
        ok = (j >= 0) & (j < n)
        return np.where(ok, self.speed[np.clip(j, 0, n - 1)], 0.0)

    def at(self, j, place):
        f = np.clip(place / self.length[j], 0.0, 1.0) * self.nseg[j]
        k = np.minimum(np.floor(f).astype(np.int64), self.nseg[j] - 1)
        i = self.base[j] + k
        g = f - k
        x = self.px[i] + (self.px[i + 1] - self.px[i]) * g
        y = self.py[i] + (self.py[i + 1] - self.py[i]) * g
        dx, dy = self.px[i + 1] - self.px[i], self.py[i + 1] - self.py[i]
        d = np.hypot(dx, dy)
        d[d == 0] = 1.0
        return x, y, dx / d, dy / d

    def game(self, t):
        """(j, uid, place, step a tick) at a fractional tick: places interpolated by id between the ticks either side."""
        t0 = math.floor(t)
        a, b = self.ticks.get(t0), self.ticks.get(t0 + 1)
        if a is None:
            if b is None:
                return None
            return b[0], b[1], b[2], self._safe_speed(b[0]) if GAME_STEP_UNKNOWN == "lane" else np.zeros(len(b[2]))
        j, uid, p = a
        # (round 10) an item the truth doesn't have on the next tick (it left the recorded lines: a walk's moving
        # window, a lane leaving the set) moves at its lane's speed, not 0: a 0 step made it "standing" and its drawn
        # motion was measured against the item ahead (turbo lanes at 60 fps: -0.121 tile "backward steps")
        step = self._safe_speed(j) if GAME_STEP_UNKNOWN == "lane" else np.zeros(len(p))
        if b is not None and len(b[1]):
            k = np.clip(np.searchsorted(b[1], uid), 0, len(b[1]) - 1)
            ok = (b[1][k] == uid) & (b[0][k] == j)
            step[ok] = b[2][k][ok] - p[ok]
            other = (b[1][k] == uid) & (b[0][k] != j)
            step[other] = self._safe_speed(j[other])
            step = np.maximum(step, 0.0)
        g = t - t0
        return j, uid, p + np.where(step > 0, step * g, 0.0), step

    def drawn(self, pts):
        if not pts:
            return np.zeros(0), np.zeros(0), np.zeros(0, np.int64), np.zeros(0, np.int64)
        if isinstance(pts, DrawnPts):
            if len(getattr(self, "_dp_ids", ())) != len(DrawnPts.names):
                self._dp_ids = np.array([self.name_id(nm) for nm in DrawnPts.names], dtype=np.int64)
            return pts.x.astype(np.float64), pts.y.astype(np.float64), self._dp_ids[pts.n], pts.lat.astype(np.int64)
        x = np.array([d[0] for d in pts])
        y = np.array([d[1] for d in pts])
        n = np.array([self.name_id(d[2]) for d in pts], dtype=np.int64)
        lat = np.array([d[3] for d in pts], dtype=np.int64)
        return x, y, n, lat


def match_np(F, t, drawn_arrays, vrect):
    """match_frame's answer in arrays: per game item in a region and the view rect (j, uid, x, y, tx, ty, chain
    offset, region index, matched drawn index or -1, along, step a tick), and the drawn items' claimed flags."""
    g = F.game(t)
    dx, dy, dn, dl = drawn_arrays
    used = np.zeros(len(dx), bool)
    if g is None:
        return None, used
    j, uid, place, step = g
    n_reg = len(F.reg)
    keep = (j >= 0) & (j < n_reg) & (F.reg[np.clip(j, 0, n_reg - 1)] >= 0)
    j, uid, place, step = j[keep], uid[keep], place[keep], step[keep]
    x, y, tx, ty = F.at(j, place)
    if vrect:
        v = (x >= vrect[0]) & (x <= vrect[2]) & (y >= vrect[1]) & (y <= vrect[3])
        j, uid, place, step, x, y, tx, ty = j[v], uid[v], place[v], step[v], x[v], y[v], tx[v], ty[v]
    gn = np.array([F.item_name.get(int(u), -1) for u in uid], dtype=np.int64)
    match = np.full(len(j), -1, np.int64)
    along_m = np.zeros(len(j))
    if len(j) and len(dx):
        gi, di = _cell_pairs(x, y, dx, dy, 0.5)
        if len(gi):
            ex, ey = dx[di] - x[gi], dy[di] - y[gi]
            al = ex * tx[gi] + ey * ty[gi]
            cr = -ex * ty[gi] + ey * tx[gi]
            ok = (gn[gi] == dn[di]) & (np.abs(cr) <= CROSS_TOL) & (np.abs(al) < NEAR)
            gi, di, al, cr = gi[ok], di[ok], al[ok], cr[ok]
            cost = np.abs(al) + 0.25 * np.abs(cr)
            o = np.lexsort((di, gi, cost))
            taken_g = np.zeros(len(j), bool)
            for a_, b_, c_ in zip(gi[o].tolist(), di[o].tolist(), al[o].tolist()):
                if taken_g[a_] or used[b_]:
                    continue
                taken_g[a_] = True
                used[b_] = True
                match[a_] = b_
                along_m[a_] = c_
    rows = (j, uid, x, y, tx, ty, F.off[j] + place, F.reg[j], match, along_m, step)
    return rows, used


def stood_np(prev_d, cur_d, di):
    """Per drawn index in di: whether a drawn item of its kind stood at its exact place (0.004 tile) a frame ago."""
    dx, dy, dn, _ = cur_d
    px, py, pn, _ = prev_d
    out = np.zeros(len(di), bool)
    if len(di) == 0 or len(px) == 0:
        return out
    a, k = _cell_pairs(dx[di], dy[di], px, py, 0.25)
    if len(a):
        ok = (pn[k] == dn[di[a]]) & (np.abs(px[k] - dx[di[a]]) < 0.004) & (np.abs(py[k] - dy[di[a]]) < 0.004)
        out[a[ok]] = True
    return out


def motion_np(F, prev, cur, dt):
    """For each claimed drawn item: its displacement along the lane since the previous frame (to the drawn item of
    its kind nearest where the game's step says it was, within half a gap), nan where none. Returns (index into rows,
    displacement, the game's step over dt)."""
    rows = cur["rows"]
    m = rows[8] >= 0
    ri = np.nonzero(m)[0]
    if len(ri) == 0 or prev is None:
        return ri, np.zeros(0), np.zeros(0)
    dx, dy, dn, _ = cur["drawn"]
    px, py, pn, _ = prev["drawn"]
    di = rows[8][ri]
    step = rows[10][ri] * dt
    tx, ty = rows[4][ri], rows[5][ri]
    ex, ey = dx[di] - tx * step, dy[di] - ty * step
    disp = np.full(len(ri), np.nan)
    if len(px):
        a, k = _cell_pairs(ex, ey, px, py, 0.25)
        if len(a):
            ok = pn[k] == dn[di[a]]
            a, k = a[ok], k[ok]
            dist = np.hypot(px[k] - ex[a], py[k] - ey[a])
            ok = dist < 0.125
            a, k, dist = a[ok], k[ok], dist[ok]
            o = np.lexsort((dist, a))
            a, k = a[o], k[o]
            first = np.ones(len(a), bool)
            first[1:] = a[1:] != a[:-1]
            a, k = a[first], k[first]
            disp[a] = (dx[di[a]] - px[k]) * tx[a] + (dy[di[a]] - py[k]) * ty[a]
    return ri, disp, step
