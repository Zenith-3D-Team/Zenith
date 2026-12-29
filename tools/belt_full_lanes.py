"""belt_truth.py's release judge (`--release`, `--judge full`): holes on lanes that are full in Factorio, and nothing else.

A lane is judged where the game has it full: no two items further apart than FULL_GAP, from FULL_TICKS before the drawn tick to
FULL_TICKS after it, so a drawing a few ticks early or late is never called a hole. A hole is a stretch of such a lane, in the
client's view, with room for at least one more item. Neither its size beyond that matters, nor how long it stands at one spot, nor
in how many frames it was seen: a hole that runs down the belt is one hole, followed as it goes.

One hole is red, whatever the frame rate or the UPS were. What was not compared is part of the result: too little full lane in
view is NOT RUN, never green. A run that was not nearly all judged, whose picture stopped or jumped, or with too few frames
(belt_truth_compare.DrawnGate) gives no verdict either: INVALID. A hole found in such a run stays red.

Judge takes the recorder's lines and the client's frames one by one, so the same code judges a kept run (judge_run) and a running
one (Watch, which stops the recording at the first hole that is certain). Needs numpy (the main checkout's venv has it).
"""

import collections
import json
import pathlib
import threading
import time

import numpy as np

import belt_truth_compare as C

SPACING = 0.25        # tiles between the items of a full lane
FULL_GAP = 0.3125     # two items of the game this close: nothing fits between them
FULL_TICKS = 6
HOLE_MIN = 0.25 - 1.0 / 32.0  # tiles more than that between two drawn items: room for one more item (1/32 for rounding)
CROSS = 0.2           # tiles across the lane within which a drawn item is on it (the packs draw lanes 0.16 to 0.234 off the middle)
CELL = 1.0 / 16.0     # the map from a drawn point to its lane
STEP = 1.0 / 32.0
WIDE = 4096.0         # one straight number for all lanes: a lane's number * WIDE + the place along it
INSET = 0.5           # tiles inside the view's edge and the recorded rectangle's
SURE_FRAMES = 3       # a hole seen in this many frames in a row stops a running test
MIN_FULL_TILES = 20.0  # full lane in view at a frame, on average, for a pass to mean anything
BACK_EPS, BACK_FAR = 0.02, 0.12  # tiles against the lane's way from one frame to the next: more than the first, and near enough to be the same item
LANE_TYPES = ("transport-belt", "underground-belt")
# A hole that a review has shown to be an error of this measurement may be taken out of the count here, by place and reason, and
# only here: (x0, y0, x1, y1, "why it is no hole", "who reviewed it"). They are listed in every result. Empty: none is known.
MEASUREMENT_ERRORS = []


class Lanes:
    """The recorded lines joined to lanes: belts end to end, cut at splitters, loaders and tunnels (no judgement there: items cross
    over between lanes). A place is a lane's number * WIDE + tiles from the lane's start, the way items go."""

    def __init__(self, meta, regions=("save",)):
        src = C.Lanes(meta, list(regions) + ["?"] * 40)
        self.src, n = src, src.max_j + 1
        self.base, self.length = np.full(n, np.nan), np.zeros(n)
        self.lanes = []  # [{"lines": [j, ...], "len": tiles, "speed": tiles a tick}]
        order = sorted(src.lines, key=lambda j: (src.chain[j], src.offset[j]))
        last = None
        for j in order:
            line = src.lines[j]
            self.length[j] = line["len"]
            if line["type"] not in LANE_TYPES:
                last = None
                continue
            at = (src.chain[j], round(src.offset[j], 3))
            if last != at:
                self.lanes.append({"lines": [], "len": 0.0, "speed": line["speed"]})
            lane = self.lanes[-1]
            self.base[j] = (len(self.lanes) - 1) * WIDE + lane["len"]
            lane["lines"].append(j)
            lane["len"] += line["len"]
            last = (src.chain[j], round(src.offset[j] + line["len"], 3))
        self.ends = np.array([v for k, lane in enumerate(self.lanes) for v in (k * WIDE, k * WIDE + lane["len"])])
        self.speed = np.array([lane["speed"] for lane in self.lanes] or [0.0])
        self._map()

    def _map(self):
        """The map: for each cell the nearest line's sample (line, place along it), within CROSS of it."""
        xs, ys, js, ps = [], [], [], []
        for j, line in self.src.lines.items():
            k = max(2, int(round(line["len"] / STEP)) + 1)
            f = np.linspace(0.0, 1.0, k)
            p = np.asarray(line["pts"], float)
            g = f * (len(p) - 1)
            xs.append(np.interp(g, range(len(p)), p[:, 0]))
            ys.append(np.interp(g, range(len(p)), p[:, 1]))
            js.append(np.full(k, j, np.int32))
            ps.append(f * line["len"])
        x, y, j, p = (np.concatenate(v) for v in (xs, ys, js, ps))
        self.x0, self.y0 = float(x.min()) - 1.0, float(y.min()) - 1.0
        w, h = int((x.max() + 1.0 - self.x0) / CELL) + 1, int((y.max() + 1.0 - self.y0) / CELL) + 1
        best, self.at_line, self.at_place = np.full((h, w), CROSS), np.full((h, w), -1, np.int32), np.zeros((h, w), np.float32)
        r = int(CROSS / CELL) + 1
        cx, cy = ((x - self.x0) / CELL).astype(int), ((y - self.y0) / CELL).astype(int)
        for dy in range(-r, r + 1):
            for dx in range(-r, r + 1):
                u, v = cx + dx, cy + dy
                d = np.hypot((u + 0.5) * CELL + self.x0 - x, (v + 0.5) * CELL + self.y0 - y)
                o = np.argsort(-d, kind="stable")  # (the nearest written last)
                u, v, d, jj, pp = u[o], v[o], d[o], j[o], p[o]
                m = d < best[v, u]
                u, v, d, jj, pp = u[m], v[m], d[m], jj[m], pp[m]
                best[v, u], self.at_line[v, u], self.at_place[v, u] = d, jj, pp
        self.straight = {}
        n = len(self.base)
        self.ox, self.oy, self.dx, self.dy = (np.zeros(n) for _ in range(4))
        self.is_straight = np.zeros(n, bool)
        for j, line in self.src.lines.items():
            a, b = line["pts"][0], line["pts"][-1]
            d = float(np.hypot(b[0] - a[0], b[1] - a[1]))
            if d > 0.05 and abs(d - line["len"]) < 0.02 and all(
                    abs((q[0] - a[0]) * (b[1] - a[1]) - (q[1] - a[1]) * (b[0] - a[0])) < 0.02 * d for q in line["pts"]):
                self.is_straight[j] = True
                self.ox[j], self.oy[j], self.dx[j], self.dy[j] = a[0], a[1], (b[0] - a[0]) / d, (b[1] - a[1]) / d

    def drawn(self, pts):
        """The places of drawn points (n x 2, tiles) that are on a judged lane, sorted, the lanes' ends among them."""
        u, v = ((pts[:, 0] - self.x0) / CELL).astype(int), ((pts[:, 1] - self.y0) / CELL).astype(int)
        m = (u >= 0) & (v >= 0) & (u < self.at_line.shape[1]) & (v < self.at_line.shape[0])
        pts, u, v = pts[m], u[m], v[m]
        j, p = self.at_line[v, u], self.at_place[v, u].astype(float)
        m = j >= 0
        pts, j, p = pts[m], j[m], p[m]
        s = self.is_straight[j]
        p[s] = np.clip((pts[s, 0] - self.ox[j[s]]) * self.dx[j[s]] + (pts[s, 1] - self.oy[j[s]]) * self.dy[j[s]], 0.0, self.length[j[s]])
        q = self.base[j] + p
        return np.sort(np.concatenate((q[~np.isnan(q)], self.ends)))

    def world(self, place):
        """(x, y) in tiles of a place."""
        lane = self.lanes[int(place // WIDE)]
        off = place % WIDE
        for j in lane["lines"]:
            if off <= self.length[j] + 1e-6:
                return self.src.at(j, off)[:2]
            off -= self.length[j]
        return self.src.at(lane["lines"][-1], self.length[lane["lines"][-1]])[:2]


class Game:
    """The recorder's truth, line by line as it is written: the lanes' items at each tick."""

    def __init__(self, lanes):
        self.lanes, self.chains, self.state, self.ticks, self.done = lanes, [], {}, {}, False
        self.newest, self.first = -1, None

    def line(self, text):
        try:
            d = json.loads(text)
        except ValueError:
            return
        if "done" in d:
            self.done = True
        elif isinstance(d.get("chains"), list):
            self.chains = d["chains"]
        elif "l" in d:
            self._tick(int(d["t"]), d["l"], bool(d.get("d")))

    def _tick(self, t, v, delta):
        st, i, none = self.state if delta else {}, 0, np.zeros(0)
        while i + 1 < len(v):
            j, n = int(v[i]), int(v[i + 1])
            if n == -3:  # (a chain's belts from m0 to m1 moved on by s, items handed over between them)
                m0, m1, s = int(v[i + 2]), int(v[i + 3]), int(v[i + 4])
                ch = self.chains[j - 1]
                for k in range(m0 - 1, m1):
                    a, b = int(ch[k]), int(ch[k + 1])
                    p, q = st.get(a, none) + s, st.get(b, none) + s
                    st[a] = np.concatenate((p[p >= 0], 256.0 + q[q < 0]))
                i += 5
            elif n < 0:
                st[j] = st.get(j, none) + int(v[i + 2])
                i += 3
            else:
                st[j] = np.array(v[i + 3:i + 3 + 2 * n:2], float)
                i += 2 + 2 * n
        self.state = st
        L, js, ps = self.lanes, [], []
        for j, p in st.items():
            if len(p) and not np.isnan(L.base[j]):
                js.append(np.full(len(p), j, np.int32))
                ps.append(p)
        if js:
            j, p = np.concatenate(js), np.concatenate(ps) / 256.0
            q = L.base[j] + L.length[j] - p  # (Factorio counts from the front, where items leave)
        else:
            q = none
        self.ticks[t] = np.sort(np.concatenate((q, L.ends)))
        self.newest = max(self.newest, t)
        self.first = t if self.first is None else min(self.first, t)

    def full(self, t, a, b):
        """Whether the game has the lane full from place a to b, FULL_TICKS before tick t, at it and after it."""
        for k in (t - FULL_TICKS, t, t + FULL_TICKS):
            g = self.ticks.get(k)
            if g is None:
                return False
            lo, hi = np.searchsorted(g, a - SPACING), np.searchsorted(g, b + SPACING, side="right")
            z = g[max(0, lo - 1):hi + 1]
            z = z[(z >= a - 2 * SPACING) & (z <= b + 2 * SPACING)]
            if len(z) < 2 or np.diff(z).max() > FULL_GAP or z[0] > a or z[-1] < b:
                return False
        return True

    def full_tiles(self, t, inside):
        """Tiles of lane full in the game at tick t; inside: which places are in view."""
        g = self.ticks.get(t)
        if g is None:
            return 0.0
        d = np.diff(g)
        m = (d <= FULL_GAP) & inside(g[:-1])
        return float(d[m].sum())


class Judge:
    """The holes of one station (or one of its states)."""

    def __init__(self, meta, rect, regions=("save",), follow=None):
        self.lanes, self.rect = Lanes(meta, regions), rect
        self.follow = follow  # (a walk: tiles round the character within which the game is recorded; past them its record stands still)
        self.game = Game(self.lanes)
        self.wait, self.open, self.holes = collections.deque(), [], []
        self.frames, self.secs, self.full_tiles, self.last_t, self.kinds = 0, 0.0, 0.0, None, collections.defaultdict(collections.Counter)
        self.sure = None  # the first hole seen in SURE_FRAMES frames in a row
        self.trail = collections.deque()  # (tick, drawn places) of the last seconds, for the picture
        self.keep_ticks = 600.0
        self.steps = []  # ticks from each judged frame to the next: what the figures of motion were measured at
        self.back, self.back_tiles, self.before = 0, 0.0, None  # drawn items that went against their lane from one frame to the next
        self.back_by = collections.Counter()  # the same, by lane
        self.views = None  # (how far the view's middle went: a walk in which nobody moved is no walk)
        self.gate = C.DrawnGate()
        self.record_s = None  # seconds recorded, where the run says it (else: the span of the game's record)
        self.ups = None
        self.clock_key = "ms"  # (a replay's wall clock measures nothing: "g" there, the client's live game tick)
        self.clocks = []  # ms of each frame drawn while the game was recorded, on that clock
        self.drawn_ms = None  # [first, last, frames]: what the client drew while the game was recorded

    def frame(self, d):
        """One line of the client's draw log; judged once the game's record is FULL_TICKS past it."""
        if "k" not in d or "t" not in d:
            return
        pts, kinds = [], []
        for name, _lattice, shown, xs in d["k"]:
            if shown:
                p = np.asarray(C.points(xs), float).reshape(-1, 2) / 256.0
                pts.append(p)
                kinds.append((name, len(p)))
        at = (d.get("coverage") or {}).get("requested") or None
        clock = d.get(self.clock_key)
        if clock is None:
            clock = d.get("g") if self.clock_key == "ms" else None
            clock = None if clock is None else float(clock) / 60.0
        else:
            clock = float(clock) / (1000.0 if self.clock_key == "ms" else 60.0)
        self.wait.append((float(d["t"]), d.get("vr"), at, np.concatenate(pts) if pts else np.zeros((0, 2)), kinds, d.get("f"), clock))

    def step(self, finish=False):
        """Judges the frames whose game ticks are in."""
        g = self.game
        while self.wait and (finish or g.newest >= self.wait[0][0] + FULL_TICKS + 1):
            self._judge(*self.wait.popleft())
        if self.wait:
            old = int(self.wait[0][0]) - 2 * FULL_TICKS
            for k in [k for k in g.ticks if k < old]:
                del g.ticks[k]

    def _judge(self, t, vr, at, pts, kinds, f, clock):
        k = int(round(t))
        inside_record = self.game.first is not None and self.game.first <= k <= self.game.newest
        if inside_record and clock is not None:
            self.clocks.append(1000.0 * clock)
            m = self.drawn_ms or [clock, clock, 0]
            self.drawn_ms = [min(m[0], clock), max(m[1], clock), m[2] + 1]
        if k not in self.game.ticks or k - FULL_TICKS not in self.game.ticks or k + FULL_TICKS not in self.game.ticks:
            if inside_record:
                self.gate.add(t, clock, compared=False)
            return
        x0, y0, x1, y1 = self.rect
        if self.follow:
            if not at:
                self.gate.add(t, clock, compared=False)
                return  # (where the character is isn't known: nothing to hold the drawing against)
            r = self.follow - 2.0  # (two tiles for the way it goes between the drawn tick and now)
            x0, y0, x1, y1 = max(x0, at[0] - r), max(y0, at[1] - r), min(x1, at[0] + r), min(y1, at[1] + r)
        if vr or at:
            mid = at[:2] if at else ((vr[0] + vr[2]) / 2.0, (vr[1] + vr[3]) / 2.0)
            m = self.views or (mid[0], mid[1], mid[0], mid[1])
            self.views = (min(m[0], mid[0]), min(m[1], mid[1]), max(m[2], mid[0]), max(m[3], mid[1]))
            if vr:
                x0, y0, x1, y1 = max(x0, vr[0]), max(y0, vr[1]), min(x1, vr[2]), min(y1, vr[3])
        box = (x0 + INSET, y0 + INSET, x1 - INSET, y1 - INSET)

        def inside(places):
            return np.array([box[0] <= x <= box[2] and box[1] <= y <= box[3] for x, y in map(self.lanes.world, places)], bool)
        self.gate.add(t, clock)
        q = self.lanes.drawn(pts)
        dt = 1.0 if self.last_t is None else min(4.0, max(0.0, t - self.last_t))
        if self.last_t is not None:
            self.steps.append(t - self.last_t)
        self.last_t = t
        self._back(t, q, inside)
        self.frames += 1
        self.secs += dt / 60.0
        if self.frames % 30 == 1:
            self.full_now = self.game.full_tiles(k, inside)
        self.full_tiles += self.full_now
        self.trail.append((t, q))
        while self.trail and self.trail[0][0] < t - self.keep_ticks:
            self.trail.popleft()
        i = np.nonzero((np.diff(q) >= SPACING + HOLE_MIN) & (np.floor(q[1:] / WIDE) == np.floor(q[:-1] / WIDE)))[0]
        seen = []
        for a, b in zip(q[i], q[i + 1]):
            for a1, b1 in self._in_view(float(a), float(b), inside):
                seen += [h for h in self._where_full(k, a1, b1) if h[1] - h[0] >= SPACING + HOLE_MIN - 1e-6]
        self._follow(t, dt, f, seen)
        if seen:
            for lane in {int(a // WIDE) for a, _ in seen}:
                self._kind(lane, pts, kinds)

    def _back(self, t, q, inside):
        """Items drawn against their lane's way since the frame before: none stood where the item could have come from, one just ahead of
        it. For reading only: a belt whose holes are filled by jumping about would else look better."""
        was, self.before = self.before, (t, q)
        if was is None or not 0.0 < t - was[0] <= 3.0 or not len(q) or not len(was[1]):
            return
        p, lane = was[1], (q // WIDE).astype(int)
        item = ~np.isin(q, self.lanes.ends)
        q, lane, p = q[item], lane[item], p[~np.isin(p, self.lanes.ends)]
        i = np.searchsorted(p, q + BACK_EPS, side="right")  # (the first one ahead of it then)
        ahead = np.where(i < len(p), p[np.minimum(i, len(p) - 1)], np.inf) - q if len(p) else np.full(len(q), np.inf)
        behind = q - np.where(i > 0, p[np.maximum(i - 1, 0)], -np.inf) if len(p) else np.full(len(q), np.inf)
        far = self.lanes.speed[lane] * (t - was[0]) + 2.0 * BACK_EPS
        k = np.nonzero((ahead < BACK_FAR) & (behind > far) & (far < SPACING - BACK_EPS))[0]
        if len(k):
            k = k[inside(q[k])]
            self.back += len(k)
            self.back_by.update(int(v) for v in lane[k])
            self.back_tiles += float(ahead[k].sum())

    @staticmethod
    def _in_view(a, b, inside):
        """The parts of a stretch in view: one that goes on past the view's edge is judged up to it."""
        cut = np.linspace(a, b, max(2, int((b - a) / 0.125) + 1))
        ok = inside(cut)
        if ok.all():
            return [(a, b)]
        out, start = [], None
        for v, good in zip(cut, ok):
            if good and start is None:
                start = float(v)
            elif not good and start is not None:
                out.append((start, last))
                start = None
            last = float(v)
        return out + ([(start, last)] if start is not None else [])

    def _where_full(self, k, a, b):
        """The part of an empty stretch the game has full: all of it, or what is left where it is only partly so."""
        if self.game.full(k, a, b):
            return [(a, b)]
        if b - a < 2.0:
            return []
        n = int((b - a) / 1.0)  # (a long one: tile by tile, the full tiles joined)
        cut = np.linspace(a, b, n + 1)
        out = []
        for u, v in zip(cut, cut[1:]):
            if self.game.full(k, float(u), float(v)):
                if out and abs(out[-1][1] - u) < 1e-6:
                    out[-1] = (out[-1][0], float(v))
                else:
                    out.append((float(u), float(v)))
        return out

    def _follow(self, t, dt, f, seen):
        """Holes joined over the frames: one that moves with the belt stays one."""
        used = set()
        for a, b in seen:
            lane = int(a // WIDE)
            far = self.lanes.speed[lane] * 1.5
            hit = next((h for h in self.open if h["lane"] == lane and id(h) not in used and a <= h["b"] + 0.1 + far * (t - h["t1"])
                        and b >= h["a"] - 0.1), None)
            if hit is None:
                hit = {"lane": lane, "t0": t, "t1": t, "a0": a, "b0": b, "most": 0.0, "frames": 0, "item_s": 0.0, "frame": f}
                self.open.append(hit)
                self.holes.append(hit)
            used.add(id(hit))
            size = b - a - SPACING
            hit.update(t1=t, a=a, b=b, frames=hit["frames"] + 1, item_s=hit["item_s"] + size / SPACING * dt / 60.0)
            if size > hit["most"]:
                hit.update(most=size, am=a, bm=b, tm=t)
            if self.sure is None and hit["frames"] >= SURE_FRAMES:
                self.sure = hit
        self.open = [h for h in self.open if t - h["t1"] <= 6.0]

    def _kind(self, lane, pts, kinds):
        """What the lane carries, by what is drawn on it."""
        if len(self.kinds[lane]) or self.frames % 10:
            return
        at = 0
        for name, n in kinds:
            q = self.lanes.drawn(pts[at:at + n])
            at += n
            on = int(((q // WIDE) == lane).sum()) - 2
            if on > 0:
                self.kinds[lane][name] += on

    def result(self):
        """The numbers: holes a minute and missing item-seconds a minute, by lane, the worst named."""
        mins = max(self.secs / 60.0, 1e-9)
        by, holes, out = collections.defaultdict(list), [], collections.Counter()
        for h in self.holes:
            x, y = self.lanes.world(h["a0"])
            err = next((e for e in MEASUREMENT_ERRORS if e[0] <= x <= e[2] and e[1] <= y <= e[3]), None)
            if err:
                out["%s (reviewed: %s) at (%g, %g) to (%g, %g)" % (err[4], err[5], *err[:4])] += 1
                continue
            holes.append(h)
            by[h["lane"]].append(h)
        lanes = []
        for lane, hs in by.items():
            big, old = max(hs, key=lambda h: h["most"]), max(hs, key=lambda h: h["t1"] - h["t0"])
            x, y = self.lanes.world(hs[0]["a0"])
            w = self.lanes.world(big["am"]) + self.lanes.world(big["bm"])
            kind = self.kinds[lane].most_common(1)
            lanes.append({"lane": lane, "item": kind[0][0] if kind else "?", "holes": len(hs), "holes_min": len(hs) / mins,
                          "item_s_min": sum(h["item_s"] for h in hs) / mins, "largest": big["most"], "largest_t": big["tm"],
                          "largest_at": [round(v, 1) for v in w], "first_at": [round(x, 1), round(y, 1)],
                          "longest": old["t1"] - old["t0"], "longest_size": old["most"],
                          "longest_at": [round(v, 1) for v in self.lanes.world(old["a0"])],
                          "longest_to": [round(v, 1) for v in self.lanes.world(old["a"])],
                          "speed": float(self.lanes.speed[lane])})
        lanes.sort(key=lambda r: -r["item_s_min"])
        full = self.full_tiles / max(1, self.frames)
        v = self.views or (0.0, 0.0, 0.0, 0.0)
        g = self.game
        rec = self.record_s or (0.0 if g.first is None else (g.newest - g.first) / 60.0)
        nums = self.gate.numbers(rec)
        why = "; ".join(C.drawn_why(nums))
        m = self.drawn_ms
        fps = round((m[2] - 1) / (m[1] - m[0]), 1) if m and m[1] > m[0] else None
        # (a hole stays red whatever else went wrong; "invalid" then says that the figures are of no whole run)
        word = "FAIL" if holes else "INVALID" if why and self.frames else "PASS" if full >= MIN_FULL_TILES and self.frames else "NOT RUN"
        return {"judged": dict(nums, ups=self.ups, fps=fps), "step": step_numbers(self.steps), "invalid": why, "why": why if word == "INVALID" else None,
                "frames": self.frames, "seconds": round(self.secs, 1), "full_tiles": round(full, 1), "holes": len(holes),
                "holes_min": round(len(holes) / mins, 1), "item_s_min": round(sum(h["item_s"] for h in holes) / mins, 2),
                "largest": round(max([h["most"] for h in holes] or [0.0]), 2), "lanes": lanes, "taken_out": dict(out),
                "back_min": round(self.back / mins), "back_tiles_min": round(self.back_tiles / mins, 1),
                "went": round(max(v[2] - v[0], v[3] - v[1]), 1),
                "verdict": word}


def step_numbers(steps):
    """Ticks a drawn frame, on average and spread; None without frames."""
    s = sorted(steps)
    return {"mean": round(sum(s) / len(s), 3), "p10": round(s[len(s) // 10], 3), "p90": round(s[len(s) * 9 // 10], 3)} if s else None


def text(res, what=""):
    """The result as people read it: one line, what was judged, and the worst lanes."""
    head = "%s%s: " % (what + ": " if what else "", res["verdict"])
    n = res.get("judged")
    said = ["  " + C.drawn_text(n, n.get("ups"), n.get("fps"))] if n else []
    if res.get("step"):
        said.append("  frame step: %.2f ticks a frame on average (%.2f to %.2f)%s" % (
            res["step"]["mean"], res["step"]["p10"], res["step"]["p90"], ", asked for: %s" % res["step_asked"] if res.get("step_asked") else ""))
    if res.get("invalid"):
        said.append("  INVALID: " + res["invalid"])
    if res["verdict"] == "NOT RUN":
        return [head + (res.get("why") or "only %.1f tiles of lane full in the game in view (%d frames)" % (res["full_tiles"], res["frames"]))] + said
    if res["verdict"] == "INVALID" and not res.get("lanes"):
        return [head + "no verdict: " + (res.get("why") or res.get("invalid") or "?")] + said
    out = [head + "%d holes on lanes that are full in Factorio in %.1f s: %.0f a minute, %.1f missing item-seconds a minute, the largest "
           "%.2f tiles; %.0f tiles of full lane in view" % (res["holes"], res["seconds"], res["holes_min"], res["item_s_min"],
                                                          res["largest"], res["full_tiles"])] + said
    for r in res["lanes"][:5]:
        out.append("  %s%-22s from (%.1f, %.1f): %.0f holes a minute, %.1f item-seconds a minute, the largest %.2f tiles at "
                   "(%.1f, %.1f) to (%.1f, %.1f)" % (("worst lane: " if r is res["lanes"][0] else "            "), r["item"], *r["first_at"],
                                                    r["holes_min"], r["item_s_min"], r["largest"], *r["largest_at"]))
    if "back_min" in res:
        out.append("  not judged: %d times a minute a drawn item went against its belt from one frame to the next" % res["back_min"])
    if res["lanes"]:
        r = max(res["lanes"], key=lambda r: r["longest"])
        out.append("  the longest-lasting: %.0f ticks, %s, %.2f tiles, from (%.1f, %.1f) to (%.1f, %.1f)" % (
            r["longest"], r["item"], r["longest_size"], *r["longest_at"], *r["longest_to"]))
    for why, n in (res.get("taken_out") or {}).items():
        out.append("  TAKEN OUT of the count: %d holes, %s" % (n, why))
    return out


def picture(judge, lane, path, secs=8.0, tiles=24.0):
    """The lane's last seconds: the way items go from left to right, time downwards; grey: an item drawn, red: a hole."""
    from PIL import Image, ImageDraw
    rows = [r for r in judge.trail if judge.trail and r[0] >= judge.trail[-1][0] - secs * 60.0]
    hs = [h for h in judge.holes if h["lane"] == lane]
    if not rows or not hs:
        return None
    mid = (hs[-1]["a"] + hs[-1]["b"]) / 2.0
    lo = max(lane * WIDE, mid - tiles / 2.0)
    hi = min(lane * WIDE + judge.lanes.lanes[lane]["len"], lo + tiles)
    w, top = 1200, 40
    h = min(900, max(200, len(rows)))
    img = Image.new("RGB", (w, h + top), (24, 24, 28))
    dr = ImageDraw.Draw(img)
    t0, t1 = rows[0][0], rows[-1][0]
    px, py = (lambda v: (v - lo) / max(hi - lo, 1e-6) * w), (lambda t: top + (t - t0) / max(t1 - t0, 1e-6) * h)
    for t, q in rows:
        z = q[(q >= lo) & (q <= hi)]
        y = py(t)
        for a, b in zip(z, z[1:]):
            red = b - a >= SPACING + HOLE_MIN
            dr.line([(px(a + 0.05), y), (px(b - 0.05), y)], fill=(230, 60, 50) if red else (110, 112, 118), width=2)
    x, y = judge.lanes.world(lo)
    u, v = judge.lanes.world(hi)
    kind = judge.kinds[lane].most_common(1)
    dr.text((8, 6), "%s, (%.1f, %.1f) to (%.1f, %.1f); items go to the right, time goes down, %.1f s" % (
        kind[0][0] if kind else "lane", x, y, u, v, (t1 - t0) / 60.0), fill=(235, 235, 235))
    dr.text((8, 22), "red: no item drawn where the lane shows a gap; the lane is full in Factorio where a hole was counted", fill=(235, 235, 235))
    img.save(path)
    return pathlib.Path(path)


def judge_run(folder, name="bt_save", rect=None, regions=("save",), truth_dir=None, follow=None):
    """A kept run judged again from its files."""
    folder = pathlib.Path(folder)
    data = pathlib.Path(truth_dir) if truth_dir else folder
    meta = json.loads(C.read_text(C.existing(data / (name + "_lanes.json"))))
    info = json.loads((folder / "run.json").read_text()) if (folder / "run.json").exists() else {}
    if rect is None:
        rect = info["rects"][regions[0]]
    if follow is None:
        box = (info.get("station_follow") or {}).get(name[3:])
        follow = min(box) if isinstance(box, list) else box or None
    j = Judge(meta, rect, regions, follow)
    st = (info.get("stations") or {}).get(name[3:]) or {}
    j.record_s = st.get("record_s")
    if info.get("recorded_validity") is not None:
        j.clock_key = "g"
    s = [x for x in st.get("ups_samples") or [] if x[1] is not None and x[1] >= 0]
    j.ups = round((s[-1][1] - s[0][1]) / (s[-1][0] - s[0][0]), 1) if len(s) > 1 and s[-1][0] > s[0][0] else st.get("game_ups")
    if not (folder / "client_draw.jsonl").exists():
        return j  # (a client without a window draws nothing: 0 frames, NOT RUN)
    truth, draw = C.open_text(C.existing(data / (name + "_truth.jsonl"))), open(folder / "client_draw.jsonl", encoding="utf-8")
    with truth, draw:
        more = iter(truth)
        for line in draw:
            if '"k"' not in line:
                continue
            try:
                d = json.loads(line)
            except ValueError:
                continue
            j.frame(d)
            while j.wait and j.game.newest < j.wait[-1][0] + FULL_TICKS + 1:
                nxt = next(more, None)
                if nxt is None:
                    break
                j.game.line(nxt)
            j.step()
        for line in more:  # (the record's end, which a client that stopped drawing never reached: it counts as recorded)
            j.game.line(line)
    j.step(finish=True)
    return j


class Tail:
    """A file that is still being written, read line by line."""

    def __init__(self, path, from_end=False):
        self.path, self.pos, self.rest = pathlib.Path(path), 0, b""
        if from_end and self.path.exists():
            self.pos = self.path.stat().st_size

    def lines(self):
        try:
            with open(self.path, "rb") as f:
                f.seek(self.pos)
                chunk = f.read()
        except OSError:
            return []
        self.pos += len(chunk)
        parts = (self.rest + chunk).split(b"\n")
        self.rest = parts.pop()
        return [p.decode("utf-8", "replace") for p in parts if p]


class Watch(threading.Thread):
    """Judges a running recording: every `nth` drawn frame, as soon as the game's record of it is written. `hit`: the first hole that
    is certain (its text), after which nothing more is read."""

    def __init__(self, lanes_file, truth_file, draw_log, rect, regions=("save",), nth=3, follow=None):
        super().__init__(daemon=True)
        self.files, self.rect, self.regions, self.nth, self.follow = (pathlib.Path(lanes_file), truth_file), rect, regions, nth, follow
        self.draw, self.judge, self.hit, self.stop, self.error = Tail(draw_log, from_end=True), None, None, False, None

    def run(self):
        try:
            self._run()
        except Exception as e:  # noqa: BLE001  (a judge that fell over must not look like a pass: said by the caller)
            self.error = repr(e)

    def _run(self):
        truth, n = Tail(self.files[1]), 0
        while not self.stop and self.hit is None:
            if self.judge is None:
                try:
                    self.judge = Judge(json.loads(self.files[0].read_text(encoding="utf-8")), self.rect, self.regions, self.follow)
                except (OSError, ValueError):
                    time.sleep(0.25)
                    continue
            for line in truth.lines():
                self.judge.game.line(line)
            for line in self.draw.lines():
                if '"k"' in line:
                    n += 1
                    if n % self.nth == 0:
                        try:
                            self.judge.frame(json.loads(line))
                        except ValueError:
                            pass
            self.judge.step()
            if self.judge.sure is not None:
                self.hit = self.judge.sure
                return
            time.sleep(0.2)
