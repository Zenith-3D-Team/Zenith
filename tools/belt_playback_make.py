"""Belt playback samples: a fixture's recorded game items every N ticks, for `--belt-v2-playback=<file>`.

    python tools/belt_playback_make.py <fixture name or folder> [--every 6] [--station save] [--out file.zbp]

Belt v2 predicts every belt and repairs the prediction. The other idea, tested side by side (group belt-playback): draw
between two real readings and never predict. This makes the readings from a fixture (tools/belt_truth.py --record): on
every Nth tick, every recorded lane's items (uid, kind, stack, position). `--every 1` is the recorded game itself.

- Places come from the recorded truth (belt_truth_compare.read_truth), as they are.
- Kinds and stacks come from the bridge's lane loads in stream.bin (the truth has none): the last one told for a uid. A
  uid the bridge never told a kind for gets the commonest kind on its lanes, and is counted.
- How lanes join is learnt from the items' own moves between ticks (the `outs` in *_lanes.json are not that).

The file (default <main checkout>/art-src/belt-playback/<fixture>_<station>_e<N>.zbp) is gzip over little-endian int32:
  magic "ZBP1", version, every, lanes, paths, items, samples, 0
  lane:   key lo, key hi, length, hidden, points, then x, y a point (1/256 tile, from the lane's front)
  path:   from lane, to lane, n, then the n lanes an item takes between them, both ends included
  item:   uid lo, uid hi, kind, stack
  sample: tick, words, then the lanes that changed since the sample before: `lane, -1, shift` (every item moved on
          alike) or `lane, n, (item, place) x n`
Lane, path and item numbers are places in these tables; a place is the distance to the lane's front in 1/256 tile.
"""

import argparse
import collections
import gzip
import json
import pathlib
import struct
import sys
import time

import numpy as np

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import belt_truth_compare as C  # noqa: E402
import belt_truth_fixture as F  # noqa: E402
import protocol as P  # noqa: E402

MAGIC, VERSION = 0x3150425A, 1  # "ZBP1"
MAX_HOPS = 6  # the most lanes an item is followed over between two samples


def stream_kinds(path):
    """{uid: (kind, stack)} as the bridge last told them (`bs` sl and gr, `ie` placed items), and the datagrams it could
    not read."""
    data = pathlib.Path(path).read_bytes()
    kinds, bad, at = {}, 0, 0
    while at + 16 <= len(data):
        n = struct.unpack_from("<I", data, at)[0]
        packet = data[at + 16:at + 16 + n]
        at += 16 + n
        try:
            messages = P.split_datagram(packet)
        except (ValueError, struct.error):
            bad += 1
            continue
        for m in messages:
            if isinstance(m, dict):
                _message_kinds(m, kinds)
    return kinds, bad


def _message_kinds(m, kinds):
    if m.get("t") == "bs":
        for field, head in (("sl", 3), ("gr", 6)):  # [..., n, (uid, kind, place, stack) x n]
            flat, i = m.get(field) or [], 0
            while i + head <= len(flat):
                n = flat[i + head - 1]
                i += head
                for q in range(i, i + 4 * n, 4):
                    kinds[flat[q]] = (flat[q + 1], flat[q + 3])
                i += 4 * n
    elif m.get("t") == "ie":
        flat = m.get("l") or []
        for i in range(0, len(flat) - 8, 9):
            if flat[i] == 6:  # an item a hand put on a belt: c = uid, hand x, y = kind, stack
                kinds[flat[i + 5]] = (flat[i + 6], flat[i + 7])


class Truth:
    """A station's recorded items as two tables, tick by item: the lane's index (-1: not there) and the place."""

    def __init__(self, folder, station):
        folder = pathlib.Path(folder)
        meta = json.loads((folder / ("bt_%s_lanes.json" % station)).read_text(encoding="utf-8"))
        self.lanes = meta["lines"] if isinstance(meta, dict) else meta
        index = np.full(max(int(m[0]) for m in self.lanes) + 1, -1, np.int32)
        for i, m in enumerate(self.lanes):
            index[int(m[0])] = i
        self.length = np.array([round(m[4] * 256) for m in self.lanes], np.int64)
        rows, _, _ = C.read_truth(C.existing(folder / ("bt_%s_truth.jsonl" % station)), compact=True)[:3]
        self.ticks = sorted(rows)
        if self.ticks != list(range(self.ticks[0], self.ticks[-1] + 1)):
            raise SystemExit("the recording has gaps between its ticks: %d ticks from %d to %d" % (
                len(self.ticks), self.ticks[0], self.ticks[-1]))
        self.uids = np.unique(np.concatenate([rows.arrays(t)[1] for t in self.ticks]))
        self.lane = np.full((len(self.ticks), len(self.uids)), -1, np.int32)
        self.place = np.zeros((len(self.ticks), len(self.uids)), np.int32)
        self.twice = 0  # an item recorded on two lanes in one tick (the later lane is kept)
        for i, t in enumerate(self.ticks):
            j, u, p = rows.arrays(t)
            k = np.searchsorted(self.uids, u)
            self.twice += len(k) - len(np.unique(k))
            self.lane[i, k] = index[j]
            self.place[i, k] = np.rint(p * 256.0).astype(np.int32)

    def links(self):
        """{lane: the lanes its items were next seen on}, from every tick to the next."""
        out = collections.defaultdict(collections.Counter)
        for a, b in zip(self.lane, self.lane[1:]):
            went = (a >= 0) & (b >= 0) & (a != b)
            for x, y in zip(a[went].tolist(), b[went].tolist()):
                out[x][y] += 1
        return out


def shortest_path(links, a, b):
    """The lanes from a to b, both included; None when b isn't reached within MAX_HOPS."""
    seen, queue = {a}, collections.deque([[a]])
    while queue:
        path = queue.popleft()
        if path[-1] == b:
            return path
        if len(path) > MAX_HOPS:
            continue
        for o in sorted(links.get(path[-1], ())):
            if o not in seen:
                seen.add(o)
                queue.append(path + [o])
    return None


def item_kinds(truth, told):
    """[(kind, stack)] by item, and how many had none (they get the commonest on the lanes they were seen on)."""
    got = [told.get(int(u)) for u in truth.uids]
    missing = [i for i, k in enumerate(got) if k is None]
    if missing:
        everywhere = collections.Counter(k for k in got if k is not None).most_common(1)
        for i in missing:
            near = collections.Counter()
            for lane in np.unique(truth.lane[:, i]):
                if lane >= 0:
                    on = np.unique(np.nonzero((truth.lane == lane).any(0))[0])
                    near.update(told[int(truth.uids[k])] for k in on if int(truth.uids[k]) in told)
            got[i] = (near.most_common(1) or everywhere or [((1, 1), 0)])[0][0]
    return got, len(missing)


def lane_rows(lane, place):
    """One tick's items by lane, front first: {lane: (items, places)}."""
    on = np.nonzero(lane >= 0)[0]
    order = np.lexsort((on, place[on], lane[on]))
    on = on[order]
    cut = np.nonzero(np.diff(lane[on]))[0] + 1
    return {int(lane[k[0]]): (k, place[k]) for k in np.split(on, cut) if len(k)}


def sample_words(before, now):
    """The lanes of `now` that differ from `before`, as the file has them."""
    words = []
    for j in sorted(set(before) | set(now)):
        k, p = now.get(j, (np.zeros(0, np.int64), np.zeros(0, np.int64)))
        old = before.get(j)
        if old is not None and len(old[0]) == len(k) and np.array_equal(old[0], k):
            shift = np.unique(p - old[1])
            if len(shift) == 1:
                if shift[0]:
                    words += [j, -1, int(shift[0])]
                continue
        words += [j, len(k)]
        words += np.column_stack((k, p)).ravel().tolist()
    return words


def lane_words(meta, length):
    j_key = int(meta[1]) * 8 + int(meta[2])
    pts = [int(v) for v in meta[8]]
    hidden = 1 if meta[6] == "underground-belt" and int(meta[2]) > 2 else 0  # (under the ground, never drawn)
    return [j_key & 0xFFFFFFFF, j_key >> 32, int(length), hidden, len(pts) // 2] + pts


def make(folder, station, every, out):
    """Writes the sample file; returns the counts it printed."""
    t0 = time.time()
    folder = pathlib.Path(folder)
    truth = Truth(folder, station)
    told, bad = stream_kinds(folder / "stream.bin")
    kinds, missing = item_kinds(truth, told)
    picked = list(range(0, len(truth.ticks), every))
    links = truth.links()
    pairs = set()
    for a, b in zip(picked, picked[1:]):
        x, y = truth.lane[a], truth.lane[b]
        went = (x >= 0) & (y >= 0) & (x != y)
        pairs |= set(zip(x[went].tolist(), y[went].tolist()))
    paths = {ab: shortest_path(links, *ab) for ab in sorted(pairs)}
    lost = sum(p is None for p in paths.values())
    paths = {ab: p for ab, p in paths.items() if p}
    head = [MAGIC, VERSION, every, len(truth.lanes), len(paths), len(truth.uids), len(picked), 0]
    for m, length in zip(truth.lanes, truth.length):
        head += lane_words(m, length)
    for (a, b), p in paths.items():
        head += [a, b, len(p)] + p
    for u, (kind, stack) in zip(truth.uids.tolist(), kinds):
        head += [int(u) & 0xFFFFFFFF, int(u) >> 32, kind, stack]
    chunks, before, item_ticks = [np.array(head, np.int64)], {}, 0
    for i in picked:
        now = lane_rows(truth.lane[i], truth.place[i])
        words = sample_words(before, now)
        chunks.append(np.array([truth.ticks[i], len(words)] + words, np.int64))
        item_ticks += int((truth.lane[i] >= 0).sum())
        before = now
    raw = np.concatenate(chunks).astype(np.uint32).astype("<u4").tobytes()
    out = pathlib.Path(out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(gzip.compress(raw, 6, mtime=0))
    got = {"file": str(out), "every": every, "samples": len(picked), "ticks": [truth.ticks[0], truth.ticks[picked[-1]]],
           "lanes": len(truth.lanes), "items": len(truth.uids), "items_a_sample": item_ticks // max(1, len(picked)),
           "no_kind": missing, "bad_datagrams": bad, "twice": truth.twice, "links": sum(len(v) for v in links.values()),
           "paths": len(paths), "no_path": lost, "raw_mb": round(len(raw) / 1e6, 1), "mb": round(out.stat().st_size / 1e6, 2),
           "seconds": round(time.time() - t0, 1)}
    print("%(file)s: %(samples)d samples, one every %(every)d ticks, %(lanes)d lanes, %(items)d items (about "
          "%(items_a_sample)d at a time); %(mb)s MB (%(raw_mb)s unpacked), made in %(seconds)s s" % got)
    print("  items the bridge never told a kind for: %(no_kind)d of %(items)d (given the commonest on their lanes); "
          "datagrams not read: %(bad_datagrams)d; items on two lanes in a tick: %(twice)d" % got)
    print("  lane links learnt from the items' moves: %(links)d; lane pairs between samples: %(paths)d joined, "
          "%(no_path)d with no way found" % got)
    return got


def default_out(folder, station, every):
    return F.main_checkout() / "art-src" / "belt-playback" / ("%s_%s_e%d.zbp" % (pathlib.Path(folder).name, station, every))


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("fixture", help="a name under art-src/belt-fixtures, or a folder")
    ap.add_argument("--every", type=int, default=6, help="ticks between samples (6); 1 = the recorded game itself")
    ap.add_argument("--station", default="save", help="the fixture's station (save)")
    ap.add_argument("--out", default="")
    a = ap.parse_args(argv)
    if a.every < 1:
        ap.error("--every: 1 or more")
    folder = F.fixture_path(a.fixture)
    bad = F.check_fixture(folder)
    if bad:
        raise SystemExit("fixture %s: %s" % (folder, "; ".join(bad)))
    make(folder, a.station, a.every, a.out or default_out(folder, a.station, a.every))
    return 0


if __name__ == "__main__":
    sys.exit(main())
