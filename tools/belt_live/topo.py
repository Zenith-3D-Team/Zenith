"""Segments of a det.py recording: the belt pieces' lanes chained into the game's own transport lines
(a lane's front point is the next one's back point), with every item's place along its segment
(distance to the segment's front end, 1/256 tile)."""
from __future__ import annotations
import collections


class Seg:
    def __init__(self, sid):
        self.id = sid
        self.lanes: list[int] = []      # front piece first
        self.off: dict[int, int] = {}   # lane -> distance from the segment's front to the lane's front
        self.length = 0
        self.speed = 8
        self.kinds: list[str] = []

    def __repr__(self):
        return "Seg%d(%d lanes, len %d, %s)" % (self.id, len(self.lanes), self.length, ">".join(self.kinds))


class Topo:
    def __init__(self, rec):
        self.rec = rec
        L = rec.lanes
        n = len(L)
        front = {}
        back = collections.defaultdict(list)
        for j, m in enumerate(L, 1):
            front[j] = tuple(m[7])
            back[tuple(m[9])].append(j)
        nxt, prev = {}, {}
        for j in range(1, n + 1):
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for k in back.get((front[j][0] + dx, front[j][1] + dy), []):
                        if k != j and self._joins(L[j - 1], L[k - 1]):
                            nxt[j] = k
                            prev[k] = j
        self.segs: list[Seg] = []
        self.seg_of: dict[int, Seg] = {}
        seen = set()
        for j in range(1, n + 1):
            if j in seen or j in nxt and nxt[j] not in seen and False:
                continue
            # walk to the front
            f = j
            guard = 0
            while f in nxt and guard < n:
                f = nxt[f]
                guard += 1
                if f == j:
                    break
            if f in seen:
                continue
            s = Seg(len(self.segs))
            k = f
            off = 0
            while k is not None and k not in seen:
                seen.add(k)
                s.lanes.append(k)
                s.off[k] = off
                off += L[k - 1][6]
                self.seg_of[k] = s
                k = prev.get(k)
            s.length = off
            s.speed = L[s.lanes[0] - 1][10]
            kinds = []
            for k in s.lanes:
                t = L[k - 1][2] + (":" + L[k - 1][3] if L[k - 1][3] else "") + "#%d" % L[k - 1][5]
                if not kinds or kinds[-1] != t:
                    kinds.append(t)
            s.kinds = kinds
            self.segs.append(s)

    @staticmethod
    def _joins(a, b):
        """Lane a's front runs on into lane b's back: not a splitter's input into its own output, and
        not a line's end against a belt it side-loads."""
        if a[0] == b[0]:
            return False
        if a[2] == "splitter" and a[5] <= 4:
            return False
        if b[2] == "splitter" and b[5] > 4:
            return False
        return True

    def items(self, row):
        """{seg id: [(segpos, uid, count, name id), ...]} front first for one tick's row."""
        out = collections.defaultdict(list)
        for j, its in row.items():
            s = self.seg_of[j]
            o = s.off[j]
            for uid, pos, cnt, nid in its:
                out[s.id].append((o + pos, uid, cnt, nid))
        for v in out.values():
            v.sort()
        return out

    def where(self):
        """{uid: [(tick index, seg id, segpos)]} is big; instead per tick {uid: (seg id, segpos)}."""
        res = []
        for row in self.rec.rows:
            d = {}
            for j, its in row.items():
                s = self.seg_of[j]
                o = s.off[j]
                for uid, pos, cnt, nid in its:
                    d[uid] = (s.id, o + pos)
            res.append(d)
        return res


class V2Topo(Topo):
    """Topo subclass that properly joins underground-belt surface (#1/#2) to underground (#3/#4)."""

    def __init__(self, rec):
        backs = {tuple(m[9]) for m in rec.lanes if m[2] == "underground-belt" and m[3] == "output" and m[5] <= 2}
        # entrances with no exit: nothing goes under the ground there, their items stop at the visible half's front
        self._alone = {m[0] for m in rec.lanes if m[2] == "underground-belt" and m[3] == "input" and m[5] == 3
                       and not any((m[7][0] + dx, m[7][1] + dy) in backs for dx in (-1, 0, 1) for dy in (-1, 0, 1))}
        super().__init__(rec)

    def _joins(self, a: list, b: list) -> bool:
        if a[2] == "underground-belt" and a[3] == "output" and a[5] in (3, 4):
            return False
        if b[2] == "underground-belt" and b[3] == "output" and b[5] in (3, 4):
            return False
        if a[0] == b[0]:
            return (
                a[2] == "underground-belt"
                and a[3] == "input"
                and b[2] == "underground-belt"
                and b[3] == "input"
                and (a[5] + 2 == b[5])
                and a[0] not in self._alone
            )
        if a[2] == "splitter" and a[5] <= 4:
            return False
        if b[2] == "splitter" and b[5] > 4:
            return False
        return True
