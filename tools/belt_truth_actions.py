"""How late the client draws an item put on a belt or taken off it, against the game (v2-own-actions).

The belt truth test (tools/belt_truth.py) compares every drawn frame with the game's items at the frame's DRAWN tick, so
a change the drawing shows on its own tick counts as on time however far the drawn clock runs behind the game. The
owner sees his own actions against the game as it is now (the character, the flying item, the inventory): a Z drop
shown a second after the item flew there, an item F took still on the belt. This measures that:

- a put: a game item that appears on a line of a region away from its chain's start (a Z drop, an inserter's or a
  drill's put; not an item coming onto the region's lanes from upstream). Its lag is the client's game clock ("g", the
  frame's game tick as the client runs it on, belt_truth_log.gd) at the first frame that draws something of its kind
  within NEAR tile of where the game has it at the frame's drawn tick, less the game tick it appeared.
- a take: a game item that leaves a line away from its chain's end (F, an inserter's pick). Its lag is the client's
  game clock at the first frame that no longer draws something of its kind within NEAR tile of where it would be at
  the frame's drawn tick (where the game had it, or carried on at its last speed past the take), less the tick it left;
  frames whose drawn tick is still before the item's put are passed over unless the item was drawn ahead before the
  take (a stand-in: then it is looked for where it was put).

The drawn tick is v2's own (the frame's "t2"[0], the follow clock: belt_lines_draw.gd) when the log has it, else the
frame's "t". An event is left out (counted as `ambiguous`) when another game item of its kind lies within NEAR of the
spot at the frame that decides it: on packed lanes a neighbour can't be told from the item. Lags are in game ticks
(about 1/60 s); the client's clock "g" is the game's tick as heard, so a lag includes the bridge's own sending delay.
"""
import collections
import json
import math

NEAR = 0.35  # tiles: a drawn item this close (same kind) is the item
WINDOW = 600  # ticks after the event a frame is looked at, at most
EDGE = 0.3  # tiles from a chain's start (put) or end (take) not counted as an action


def read_frame_clocks(path):
    """{frame: (g or None, v2 drawn tick or None)} from a client draw log (belt_truth_log.gd)."""
    out = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            if '"k"' not in line:
                continue
            try:
                d = json.loads(line)
            except ValueError:
                continue
            t2 = d.get("t2")
            out[int(d["f"])] = (float(d["g"]) if "g" in d else None,
                                float(t2[0]) if isinstance(t2, list) and t2 and t2[0] is not None else None)
    return out


def _rows(ticks, t):
    """The game's items at integer tick t: [(j, uid, place from the entry)]."""
    if hasattr(ticks, "arrays"):
        a = ticks.arrays(t)
        if a is None:
            return None
        return list(zip(a[0].tolist(), a[1].tolist(), a[2].astype(float).tolist()))
    return ticks.get(t)


def _chain_ends(lanes):
    lo, hi = {}, {}
    for j, L in lanes.lines.items():
        c = lanes.chain.get(j, 0)
        o = lanes.offset.get(j, 0.0)
        lo[c] = min(lo.get(c, o), o)
        hi[c] = max(hi.get(c, o + L["len"]), o + L["len"])
    return lo, hi


def _drawn_pts(d):
    """A frame's drawn items as [(x, y, name)] (a DrawnPts or a list of tuples)."""
    if hasattr(d, "x") and hasattr(d, "n"):
        import belt_truth_compare as C
        nm = C.DrawnPts.names
        return list(zip(d.x.tolist(), d.y.tolist(), [nm[i] for i in d.n.tolist()]))
    return [(p[0], p[1], p[2]) for p in d]


def find_events(lanes, ticks, items, regions):
    """Puts and takes in the regions: (life {uid: [(tick, j, place)]}, puts [(tick, uid, region)], takes [(tick, uid,
    region)], the recorded tick range). A take's tick is the first tick the item is gone."""
    ts = sorted(int(t) for t in ticks.keys())
    if not ts:
        return {}, [], [], (0, 0)
    regs = set(regions)
    life = collections.defaultdict(list)
    for t in ts:
        row = _rows(ticks, t)
        if not row:
            continue
        for j, uid, p in row:
            L = lanes.lines.get(int(j))
            if L is None or L["region"] not in regs:
                continue
            life[int(uid)].append((t, int(j), float(p)))
    lo, hi = _chain_ends(lanes)
    t0, t1 = ts[0], ts[-1]
    puts, takes = [], []
    for uid, lf in life.items():
        tb, jb, pb = lf[0]
        cb = lanes.chain.get(jb, 0)
        reg = lanes.lines[jb]["region"]
        if tb > t0 + 2 and lanes.offset.get(jb, 0.0) + pb > lo.get(cb, 0.0) + EDGE:
            puts.append((tb, uid, reg))
        tg, jg, pg = lf[-1]
        cg = lanes.chain.get(jg, 0)
        if tg < t1 - 2 and lanes.offset.get(jg, 0.0) + pg < hi.get(cg, 0.0) - EDGE:
            takes.append((tg + 1, uid, lanes.lines[jg]["region"]))
    return life, sorted(puts), sorted(takes), (t0, t1)


def _place_at(life_u, t):
    """(j, place) of an item at (fractional) tick t within its life; None outside it."""
    if not life_u or t < life_u[0][0] or t > life_u[-1][0]:
        return None
    lo, hi = 0, len(life_u) - 1
    k = int(math.floor(t))
    while lo < hi:
        m = (lo + hi + 1) // 2
        if life_u[m][0] <= k:
            lo = m
        else:
            hi = m - 1
    a = life_u[lo]
    if lo + 1 < len(life_u) and life_u[lo + 1][1] == a[1] and t > a[0]:
        b = life_u[lo + 1]
        g = (t - a[0]) / max(1e-9, b[0] - a[0])
        return a[1], a[2] + (b[2] - a[2]) * g
    return a[1], a[2]


def _carry_on(lanes, life_u, t):
    """Where an item gone at the end of its life would be at tick t, carried on at its last speed (clamped to its
    line's end)."""
    tl, j, p = life_u[-1]
    v = 0.0
    if len(life_u) > 1 and life_u[-2][1] == j and life_u[-2][0] == tl - 1:
        v = p - life_u[-2][2]
    q = min(lanes.lines[j]["len"], max(0.0, p + v * (t - tl)))
    return j, q


class _Spots:
    """The game's items of each kind at integer ticks, for the ambiguity test (cached per tick)."""

    def __init__(self, lanes, ticks, items, regions):
        self.lanes, self.ticks, self.items, self.regs = lanes, ticks, items, set(regions)
        self.cache = {}

    def at(self, t):
        t = int(round(t))
        c = self.cache.get(t)
        if c is None:
            c = []
            for j, uid, p in (_rows(self.ticks, t) or ()):
                L = self.lanes.lines.get(int(j))
                if L is None or L["region"] not in self.regs:
                    continue
                x, y, _, _ = self.lanes.at(int(j), float(p))
                c.append((int(uid), x, y, self.items.get(int(uid), ("?", 1))[0]))
            if len(self.cache) > 4000:
                self.cache.clear()
            self.cache[t] = c
        return c

    def crowded(self, t, uid, x, y, name):
        for u, gx, gy, nm in self.at(t):
            if u != uid and nm == name and (gx - x) ** 2 + (gy - y) ** 2 <= NEAR * NEAR:
                return True
        return False


def _near(pts, x, y, name):
    for px, py, nm in pts:
        if nm == name and (px - x) ** 2 + (py - y) ** 2 <= NEAR * NEAR:
            return True
    return False


def action_lags(lanes, ticks, items, frames, regions, clocks=None):
    """Per region: {"put": {...}, "take": {...}, "drawn_behind": {...}} with each kind's n, lags (ticks, sorted),
    median, p90, max, ambiguous, never (a put never drawn / a take still drawn after WINDOW ticks), and whether the
    lags are against the client's game clock ("live") or only the drawn tick (an old log without "g").
    frames: [(frame, drawn tick, view rect, drawn, ms)] as belt_truth_compare.read_client gives them; clocks:
    read_frame_clocks' {frame: (g, v2 drawn tick)}."""
    clocks = clocks or {}
    life, puts, takes, (t_lo, t_hi) = find_events(lanes, ticks, items, regions)
    fr = []
    live = True
    behind = collections.defaultdict(list)
    for f in frames:
        g, dt2 = clocks.get(int(f[0]), (None, None))
        dt = dt2 if dt2 is not None else float(f[1])
        if g is None:
            live = False
            g = float(f[1])
        fr.append((g, dt, f[3]))
        behind["all"].append(g - dt)
    fr.sort(key=lambda r: r[0])
    gs = [r[0] for r in fr]
    spots = _Spots(lanes, ticks, items, regions)
    pts_cache = {}

    def pts_of(i):
        p = pts_cache.get(i)
        if p is None:
            p = _drawn_pts(fr[i][2])
            if len(pts_cache) > 2000:
                pts_cache.clear()
            pts_cache[i] = p
        return p

    import bisect
    out = {}

    def slot(reg, kind):
        r = out.setdefault(reg, {})
        return r.setdefault(kind, {"lags": [], "ambiguous": 0, "never": 0})

    shown = {}  # uid -> the client clock it was first drawn at (puts)
    for tb, uid, reg in puts:
        name = items.get(uid, ("?", 1))[0]
        lf = life[uid]
        s = slot(reg, "put")
        i = bisect.bisect_left(gs, tb)
        got = None
        amb = False
        while i < len(fr) and fr[i][0] <= tb + WINDOW:
            g, dt, _ = fr[i]
            at = _place_at(lf, min(max(dt, tb), lf[-1][0]))
            if at is None:
                break
            x, y, _, _ = lanes.at(at[0], at[1])
            if _near(pts_of(i), x, y, name):
                if spots.crowded(min(max(dt, tb), lf[-1][0]), uid, x, y, name):
                    amb = True
                else:
                    got = g - tb
                break
            i += 1
        if amb:
            s["ambiguous"] += 1
        elif got is None:
            s["never"] += 1
        else:
            s["lags"].append(round(got, 2))
            shown[uid] = tb + got
    for tg, uid, reg in takes:
        name = items.get(uid, ("?", 1))[0]
        lf = life[uid]
        s = slot(reg, "take")
        i = bisect.bisect_left(gs, tg)
        got = None
        amb = False
        while i < len(fr) and fr[i][0] <= tg + WINDOW:
            g, dt, _ = fr[i]
            if dt < lf[0][0]:
                if shown.get(uid, tg) >= tg:
                    i += 1  # (not drawn before the take and the drawn tick not yet at its put: nothing to show yet)
                    continue
                dt = float(lf[0][0])  # (drawn ahead of its put, a stand-in: is it still drawn where it was put)
            at = _place_at(lf, dt) if dt < tg else _carry_on(lanes, lf, dt)
            if at is None:
                at = _carry_on(lanes, lf, dt)
            x, y, _, _ = lanes.at(at[0], at[1])
            if spots.crowded(dt, uid, x, y, name):
                amb = True
                break
            if not _near(pts_of(i), x, y, name):
                got = g - tg
                break
            i += 1
        if amb:
            s["ambiguous"] += 1
        elif got is None:
            s["never"] += 1
        else:
            s["lags"].append(round(got, 2))
    for reg, kinds in out.items():
        for kind, s in kinds.items():
            lg = sorted(s["lags"])
            s["lags"] = lg
            s["n"] = len(lg)
            s["median"] = lg[len(lg) // 2] if lg else None
            s["p90"] = lg[int(0.9 * (len(lg) - 1))] if lg else None
            s["max"] = lg[-1] if lg else None
            s["live"] = live
    b = sorted(behind["all"])
    summary = {"live": live, "drawn_behind_median": b[len(b) // 2] if b else None,
               "drawn_behind_p90": b[int(0.9 * (len(b) - 1))] if b else None}
    return {"regions": out, "clock": summary}


def text(res):
    """Lines for the report."""
    lines = []
    ck = res.get("clock") or {}
    if ck.get("drawn_behind_median") is not None:
        lines.append("drawn tick behind the client's game clock: median %.1f, p90 %.1f ticks%s" % (
            ck["drawn_behind_median"], ck["drawn_behind_p90"], "" if ck.get("live") else " (no \"g\" in the log: lags "
                                                                                            "against the drawn tick only)"))
    for reg in sorted(res.get("regions") or {}):
        for kind in ("put", "take"):
            s = res["regions"][reg].get(kind)
            if not s:
                continue
            lines.append("%s %s: n %d, lag median %s, p90 %s, worst %s ticks; ambiguous %d, never %s %d" % (
                reg, kind + "s", s["n"], s["median"], s["p90"], s["max"], s["ambiguous"],
                "drawn" if kind == "put" else "gone", s["never"]))
    return lines
