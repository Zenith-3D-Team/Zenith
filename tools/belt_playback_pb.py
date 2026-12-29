"""Belt playback messages (`pb`) for a belt fixture that was recorded without them, for `--belt-playback=live`.

    python tools/belt_playback_pb.py <fixture name or folder> --out <new folder> [--lanes 900] [--every 6]
                                     [--lost 1] [--late 10] [--seed 1] [--focus x,y] [--station save] [--walk]

A fixture (tools/belt_truth.py --record) holds the game's own items at every tick and the client's stream. This writes the
`pb` messages scripts/belt_playback.lua would have sent for those items into a copy of that stream, so a replay
draws belts from real readings, with Belt v2 fed as it was. Nothing here comes from Factorio itself: use it for tests of
the drawing, not of the bridge (that is live_check.py's and the mod tests' work).

As the bridge does (docs/PROTOCOL.md, `pb`): whole belts nearest the focus up to --lanes, 12 joining a tick; one phase
a joined line, at most 1.5 times a phase's fair share, a splitter's outputs on a line of their own; a lane listed when it
changed, once more, and on every 10th reading; an item told twice, on its lane's refresh and on its own turn.
Not as the bridge does:
  - the focus stands still, so no lane leaves (`d` is always empty), unless --walk moves it with the
    recording's character (the stream's `me`); a pass over the belts then takes one tick, not several, and the
    client's view doesn't bound the set;
  - which lane leads into which comes from the lanes' ends and, where those don't meet, from the items' own moves (the
    bridge asks the game);
  - an item's kind and stack are the last the stream told (belt_playback_make.py); one it never told gets the
    commonest on its lanes.

Each `pb` goes into the datagram of its tick, before that datagram's `dg`, so stream.bin has as many datagrams as before
and stream.bin.frames still fits it (tools/belt_truth.py --replay). --lost: percent of the `pb` that never come; --late:
percent that come 1 to 6 ticks late. Only `pb` is lost or late: Belt v2's messages all come, as in the recording.
"""

import argparse
import collections
import json
import math
import pathlib
import shutil
import struct
import sys

import numpy as np

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import belt_playback_make as M  # noqa: E402
import belt_truth_fixture as F  # noqa: E402
import protocol as P  # noqa: E402

# (belt_playback.lua's own numbers)
REFRESH, JOIN_BELTS, WALK, PHASE_SHARE, TOLD_TICKS, ASPECT, LINE_MAX = 10, 12, 40, 1.5, 600, 1.78, 60
CHOOSE_EVERY, KEEP = 15, 2
LATE_MOST = 6
MEET = 4  # 1/256 tile between one lane's end and the next one's start (0.016 tile)


def next_lanes(lanes, links):
    """{lane: the lane its items go on into}, by the place in `lanes`: where its end meets another's start, else where
    its items went most. None for a splitter's input lanes (1 to 4)."""
    starts = collections.defaultdict(list)
    for j, m in enumerate(lanes):
        starts[m[8][-2] // 8, m[8][-1] // 8].append(j)
    out = {}
    for j, m in enumerate(lanes):
        if m[6] == "splitter" and m[2] <= 4:
            continue
        x, y = m[8][0], m[8][1]
        near = [k for a in (-1, 0, 1) for b in (-1, 0, 1) for k in starts.get((x // 8 + a, y // 8 + b), ())
                if k != j and abs(lanes[k][8][-2] - x) <= MEET and abs(lanes[k][8][-1] - y) <= MEET]
        went = links.get(j)
        if near:
            out[j] = max(near, key=lambda k: went[k] if went else 0)
        elif went:
            out[j] = went.most_common(1)[0][0]
    return out


def ring(lanes, group, fx, fy):
    """How far out from the focus a belt is (belt_playback.lua, ring_at): its nearest tile's."""
    best = 1 << 30
    for j in group:
        m = lanes[j]
        if m[6] == "underground-belt" and m[2] > 2:
            continue
        mid = len(m[8]) // 4 * 2
        dx, dy = math.floor(m[8][mid] / 256) - fx, math.floor(m[8][mid + 1] / 256) - fy
        best = min(best, max(math.ceil(abs(dx) / ASPECT - 1e-9), abs(dy)))
    return best


class Bridge:
    """The bridge's side: tick() gives each tick's message; move() before it, for a focus that walks."""

    def __init__(self, lanes, nexts, kinds, focus, cap, every):
        self.lanes, self.nexts, self.kinds, self.every = lanes, nexts, kinds, every
        self.key = [int(m[1]) * 8 + int(m[2]) for m in lanes]
        self.feeds = collections.defaultdict(list)
        for a, b in nexts.items():
            self.feeds[b].append(a)
        belts = self.belts = collections.defaultdict(list)
        for j, m in enumerate(lanes):
            belts[int(m[1])].append(j)
        self.cap, self.focus, self.next_t = cap, (math.floor(focus[0]), math.floor(focus[1])), 0
        self.left = 0  # lanes that left so far
        self.leaving, self.gone = [[] for _ in range(every)], {}  # a phase's lanes to tell gone [lane, times], their phase
        fx, fy = math.floor(focus[0]), math.floor(focus[1])
        order = sorted((u for u, js in belts.items() if max(lanes[j][4] for j in js) <= LINE_MAX),
                       key=lambda u: (ring(lanes, belts[u], fx, fy), u))
        self.queue, total = [], 0
        for u in order:  # (the first belt with no room ends it, as the bridge's rings do)
            if total + len(belts[u]) > cap:
                break
            total += len(belts[u])
            self.queue.append(belts[u])
        self.pending = {j for js in self.queue for j in js}
        self.most = max(1, int(PHASE_SHARE * cap / every))
        self.phase, self.pre, self.load, self.at = {}, {}, [0] * every, 0
        self.slots = [[] for _ in range(every)]  # a phase's lanes: [lane, last reading, changed then, its refresh turn]
        self.info, self.info0, self.info_t = {}, {}, None

    def move(self, focus, now):
        """The nearest belts for where the focus is now: a new one only once it is KEEP rings nearer than it need be."""
        at = (math.floor(focus[0]), math.floor(focus[1]))
        if at == self.focus or now < self.next_t:
            return
        self.focus, self.next_t = at, now + CHOOSE_EVERY
        have = {u for u, js in self.belts.items() if js[0] in self.phase}
        order = sorted((u for u, js in self.belts.items() if max(self.lanes[j][4] for j in js) <= LINE_MAX),
                       key=lambda u: (ring(self.lanes, self.belts[u], *at) + (0 if u in have else KEEP), u))
        keep, total = [], 0
        for u in order:
            if total + len(self.belts[u]) > self.cap:
                break
            total += len(self.belts[u])
            keep.append(u)
        for u in have.difference(keep):
            for j in self.belts[u]:
                p = self.phase.pop(j)
                self.slots[p] = [s for s in self.slots[p] if s[0] != j]
                self.leaving[p].append([j, 2])
                self.gone[j] = p
                self.left += 1
        self.queue, self.at, self.pre = [self.belts[u] for u in keep if u not in have], 0, {}
        self.pending = {j for js in self.queue for j in js}
        self.load = [len(s) + len(g) for s, g in zip(self.slots, self.leaving)]

    def _phase_for(self, key):
        found = self.pre.get(key)
        if found is not None:
            return found
        found = self.gone.pop(key, None)
        if found is not None:  # (back before its leaving was told out: in the place it still has)
            self.leaving[found] = [g for g in self.leaving[found] if g[0] != key]
            return found
        path, k = [], key
        while k is not None and len(path) < WALK:
            f = self.phase.get(k, self.pre.get(k))
            if f is not None:
                if self.load[f] < self.most:
                    found = f
                break
            if k in path or k not in self.pending:
                break
            path.append(k)
            k = self.nexts.get(k)
        for y in path:
            if found is not None:
                break
            for x in self.feeds.get(y, ()):
                f = self.phase.get(x, self.pre.get(x))
                if f is not None and self.load[f] < self.most:
                    found = f
                    break
        if found is None:
            found = min(range(self.every), key=lambda p: self.load[p])
        room = max(1, self.most - self.load[found])
        for y in path[:room]:
            self.pre[y] = found
        self.load[found] += min(len(path), room)
        return found

    def _join(self):
        for js in self.queue[self.at:self.at + JOIN_BELTS]:
            for j in js:
                p = self._phase_for(j)
                self.pre.pop(j, None)
                self.phase[j] = p
                self.slots[p].append([j, None, False, len(self.slots[p]) % REFRESH])
        self.at += JOIN_BELTS

    def _tell(self, items, refresh, turn, told):
        for i, _ in items:
            seen = self.info.get(i)
            if seen is None and i in self.info0:
                seen = self.info[i] = self.info0[i]
            if seen is None or seen == 1 or refresh or (turn + i) % REFRESH == 0:
                told += [i, *self.kinds.get(i, (1, 1))]
            self.info[i] = 1 if seen is None else 2

    def tick(self, now, rows):
        """`rows`: {lane: [(uid mod 2^32, place), ...]}, front first."""
        if self.info_t is None:
            self.info_t = now
        elif now - self.info_t >= TOLD_TICKS:
            self.info0, self.info, self.info_t = self.info, {}, now
        self._join()
        turn, told, out = now // self.every % REFRESH, [], []
        for slot in self.slots[now % self.every]:
            j, last, changed, refresh = slot[0], slot[1], slot[2], slot[3] == turn
            items = rows.get(j, [])
            differs = items != last
            slot[1], slot[2] = items, differs
            if differs or changed or refresh:
                out += [self.key[j], len(items)]
                for it in items:
                    out += it
                self._tell(items, refresh, turn, told)
        p, left = now % self.every, []
        for j, times in self.leaving[p]:
            if times > 1:
                left.append([j, times - 1])
            else:
                del self.gone[j]
                self.load[p] -= 1
        off, self.leaving[p] = [self.key[g[0]] for g in self.leaving[p]], left
        return {"t": "pb", "k": now, "e": self.every, "on": 1, "part": 1, "parts": 1, "n": told, "l": out, "d": off}


def rows_at(truth, uids, i):
    """Tick i's items by lane, front first."""
    out = {}
    for j, (k, place) in M.lane_rows(truth.lane[i], truth.place[i]).items():
        out[j] = list(zip(uids[k].tolist(), np.maximum(place, 0).tolist()))
    return out


def dg_frame(packet):
    """(where a datagram's `dg` frame starts, its tick), or None."""
    at = 2
    while packet[:1] == bytes((P.WIRE_MAGIC,)) and at + 6 <= len(packet):
        kind, _, length = struct.unpack_from("<BBI", packet, at)
        if kind == P.KIND_DG:
            return at, struct.unpack_from("<III", packet, at + 6)[1]
        at += 6 + length
    return None


def weave(data, frames):
    """The stream with each frame of `frames` [(tick it comes, bytes)] in the first datagram of that tick or a later one;
    and how many found none (past the recording's end)."""
    frames = sorted(frames, key=lambda f: f[0])
    out, at, i = [], 0, 0
    while at + 16 <= len(data):
        n = struct.unpack_from("<I", data, at)[0]
        head, packet = data[at + 4:at + 16], data[at + 16:at + 16 + n]
        at += 16 + n
        dg = dg_frame(packet)
        if dg is not None and i < len(frames) and frames[i][0] <= dg[1]:
            first = i
            while i < len(frames) and frames[i][0] <= dg[1]:
                i += 1
            # (the wire version `pb` needs; the older versions' frames read the same in it, only what they may lack is newer)
            packet = bytes((P.WIRE_MAGIC, max(packet[1], P.WIRE_VERSION))) + packet[2:dg[0]] + b"".join(
                f for _, f in frames[first:i]) + packet[dg[0]:]
        out += [struct.pack("<I", len(packet)), head, packet]
    return b"".join(out), len(frames) - i


def focus_of(folder, station, lanes):
    """The recording's camera, else the middle of its lanes."""
    try:
        run = json.loads((folder / "fixture.json").read_text(encoding="utf-8"))["run"]
        return [float(v) for v in run["stations"][station]["at"]]
    except (OSError, KeyError, ValueError):
        pts = np.array([m[8][:2] for m in lanes], float) / 256.0
        return ((pts.min(0) + pts.max(0)) / 2).tolist()


def walked(data):
    """The character's places in a stream: [(tick, x, y in tiles)], from `me` and its datagram's tick."""
    out, at = [], 0
    while at + 16 <= len(data):
        n = struct.unpack_from("<I", data, at)[0]
        try:
            msgs = P.split_datagram(data[at + 16:at + 16 + n])
        except (ValueError, struct.error):
            msgs = []
        at += 16 + n
        tick = next((m["k"] for m in msgs if m["t"] == "dg"), None)
        out += [(tick, m["x"] / 256.0, m["y"] / 256.0) for m in msgs if m["t"] == "me" and "x" in m and tick is not None]
    return out


def make(folder, out, station="save", cap=900, every=6, lost=0.0, late=0.0, seed=1, focus=None, walk=False):
    folder, out = pathlib.Path(folder), pathlib.Path(out)
    truth = M.Truth(folder, station)
    told, _ = M.stream_kinds(folder / "stream.bin")
    kinds, missing = M.item_kinds(truth, told)
    uids = truth.uids % (1 << 32)
    kinds = {int(u): (min(int(k), 65535), max(1, min(4, int(s)))) for u, (k, s) in zip(uids, kinds)}
    focus = focus or focus_of(folder, station, truth.lanes)
    path = walked((folder / "stream.bin").read_bytes()) if walk else []
    while len(path) > 1 and path[1][0] <= truth.ticks[0]:
        path.pop(0)
    focus = path[0][1:] if path else focus
    bridge = Bridge(truth.lanes, next_lanes(truth.lanes, truth.links()), kinds, focus, cap, every)
    rng = np.random.default_rng(seed)
    frames, gone, slow = [], 0, 0
    for i, t in enumerate(truth.ticks):
        while len(path) > 1 and path[1][0] <= t:
            path.pop(0)
        if path:
            bridge.move(path[0][1:], t)
        msg = bridge.tick(t, rows_at(truth, uids, i))
        if rng.random() < lost / 100.0:
            gone += 1
            continue
        wait = int(rng.integers(1, LATE_MOST + 1)) if rng.random() < late / 100.0 else 0
        slow += wait > 0
        frames.append((t + wait, P.encode_frame(P.KIND_PB, P._pb_body(msg))))
    data, left = weave((folder / "stream.bin").read_bytes(), frames)
    out.mkdir(parents=True, exist_ok=True)
    for f in folder.iterdir():
        if f.is_file() and f.name != "stream.bin":
            shutil.copy2(f, out / f.name)
    (out / "stream.bin").write_bytes(data)
    got = {"from": folder.name, "lanes": sum(len(s) for s in bridge.slots), "recorded_lanes": len(truth.lanes), "every": every,
           "phases": [len(s) for s in bridge.slots], "focus": [round(v, 1) for v in focus], "messages": len(frames) - left,
           "lost": gone, "late": slow, "past_the_end": left, "bytes_a_tick": round(sum(len(f) for _, f in frames) / max(1, len(frames))),
           "walk": walk, "left": bridge.left, "no_kind": missing, "items": len(truth.uids), "seed": seed}
    (out / "pb.json").write_text(json.dumps(got) + "\n", encoding="utf-8")
    print("%s: %s" % (out, got))
    return got


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("fixture", help="a name under art-src/belt-fixtures, or a folder")
    ap.add_argument("--out", required=True, help="the new fixture's folder (not the old one)")
    ap.add_argument("--station", default="save")
    ap.add_argument("--lanes", type=int, default=900)
    ap.add_argument("--every", type=int, default=6)
    ap.add_argument("--lost", type=float, default=0.0)
    ap.add_argument("--late", type=float, default=0.0)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--focus", default="", help="x,y in tiles (the recording's camera)")
    ap.add_argument("--walk", action="store_true", help="the focus goes with the recording's character")
    a = ap.parse_args(argv)
    folder = F.fixture_path(a.fixture)
    if pathlib.Path(a.out).resolve() == pathlib.Path(folder).resolve():
        ap.error("--out: another folder than the fixture's")
    if not 4 <= a.every <= 12:
        ap.error("--every: 4 to 12, as the bridge")
    make(folder, a.out, a.station, a.lanes, a.every, a.lost, a.late, a.seed,
         [float(v) for v in a.focus.split(",")] if a.focus else None, a.walk)
    return 0


if __name__ == "__main__":
    sys.exit(main())
