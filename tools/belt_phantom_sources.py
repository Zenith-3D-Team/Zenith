#!/usr/bin/env python3
"""Where the phantoms come from: belt_view_check.py's view.jsonl (a line per compared update: the game's
items and the simulation's) against the recording's lanes, each phantom (a simulated item with no game
item on its lane within 0.15 tile) sorted by the lane it stands on and how it got there.

    python tools/belt_phantom_sources.py --view <dir>/view.jsonl --truth <dir>/truth.json [--json out]
        [--dump <dir>/draw.bin --run <dir>/run.json]   (the live draw's phantoms too, by the record's lane)

Categories (a phantom is counted in the first that fits, except the flags):
  splitter            on a splitter's own lane
  after splitter      on a lane fed by a splitter lane
  underground         on an underground belt's lane (its hidden lines 3-4 too)
  after underground   on a lane fed by an underground's output
  side-load / merge   on a lane with two or more feeders (a side-load, or two belts joining)
  square edge         on a lane whose feeder the client doesn't simulate (the first lane in: chunk/spool edge)
  curve               on a curved belt lane
  straight            on a straight belt lane with one simulated feeder
  (items on lanes the recording hasn't are counted apart, not sorted: the simulation holds lanes past the square)
Flags (counted besides): never read (the item's id came from no lane read `sl`: a hand's put, `ho`/`ie`, or a
guess), standing (the item did not move between the compared updates), persistent (unmatched on >= 50% of the
compared updates), transient (unmatched on 1-2 updates only). Missing game items (on simulated lanes, with no
simulated item within 0.15 tile) are sorted the same way for contrast.
"""

import argparse
import collections
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import belt_view_check as bvc  # noqa: E402

CATS = ["splitter", "after splitter", "underground", "after underground", "side-load / merge", "square edge", "curve", "straight",
        "outside recording"]


def lane_kinds(truth):
    """key -> (type, shape)."""
    return {int(m[0]) * 8 + int(m[5]): (str(m[2]), str(m[3])) for m in truth["lanes"]}


def categorize(key, kinds, feeders, simulated):
    k = kinds.get(key)
    if k is None:
        return "outside recording"
    typ, shape = k
    if typ == "splitter" or typ == "lane-splitter":
        return "splitter"
    fs = feeders.get(key, [])
    if any(kinds.get(f, ("", ""))[0] in ("splitter", "lane-splitter") for f in fs):
        return "after splitter"
    if typ == "underground-belt":
        return "underground"
    if any(kinds.get(f, ("", ""))[0] == "underground-belt" for f in fs):
        return "after underground"
    if len(fs) >= 2:
        return "side-load / merge"
    if bvc.depth(key, feeders, simulated) == 0:
        return "square edge"
    if shape in ("left", "right"):
        return "curve"
    return "straight"


def match(view, near=bvc.NEAR):
    """(phantom sim uids, missing game uids on simulated lanes): one-to-one by place on the same lane."""
    sim_lanes = set(int(k) for k in view["lanes"])
    by_lane = collections.defaultdict(list)
    for uid, (lane, pos, _item) in view["game"].items():
        if int(lane) in sim_lanes:
            by_lane[int(lane)].append((int(pos), uid))
    taken = set()
    phantoms = []
    for uid, (lane, pos, _item) in view["sim"].items():
        best, bd = None, near + 1
        for gpos, guid in by_lane.get(int(lane), []):
            if guid in taken:
                continue
            d = abs(gpos - int(pos))
            if d < bd:
                best, bd = guid, d
        if best is None:
            phantoms.append(uid)
        else:
            taken.add(best)
    missing = [guid for lane, items in by_lane.items() for _p, guid in items if guid not in taken]
    return phantoms, missing


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--view", required=True)
    ap.add_argument("--truth", required=True)
    ap.add_argument("--json", default="")
    ap.add_argument("--dump", default="", help="the client's draw.bin (with its .apply.jsonl beside it) and --run <run.json>: the LIVE "
                    "draw's phantoms by the lane their record names, as belt_view_check.py's section L scores them")
    ap.add_argument("--run", default="", help="(--dump) the run's run.json (the screenshots' bounds)")
    ap.add_argument("--top", type=int, default=12, help="lanes with the most phantom item-updates to list")
    a = ap.parse_args(argv)
    views, _drawn = bvc.read_views(a.view)
    with open(a.truth, encoding="utf-8") as f:
        truth = json.load(f)
    lanes = bvc.lane_meta(truth)
    feeders = bvc.feeders_of(lanes)
    kinds = lane_kinds(truth)
    names = truth.get("names") or []
    cat_ph = collections.Counter()  # phantom item-updates by category
    cat_miss = collections.Counter()
    uid_cat = {}
    uid_ticks = collections.Counter()  # phantom uid -> updates unmatched
    never_read = collections.Counter()
    standing = collections.Counter()
    lane_ph = collections.Counter()
    sim_total = game_total = outside = 0
    prev_pos = {}
    first_set = None
    for v in views:
        simulated = set(int(k) for k in v["lanes"])
        ph, miss = match(v)
        sim_total += len(v["sim"])
        game_total += sum(1 for _u, (lane, _p, _i) in v["game"].items() if int(lane) in simulated)
        if first_set is None:
            first_set = set(ph)
        for uid in ph:
            lane, pos, item = v["sim"][uid]
            c = categorize(int(lane), kinds, feeders, simulated)
            if c == "outside recording":
                # (The client simulates far past the recorded square: nothing to compare those with.)
                outside += 1
                continue
            cat_ph[c] += 1
            uid_cat[uid] = c
            uid_ticks[uid] += 1
            lane_ph[int(lane)] += 1
            if int(item) == 0:
                never_read[c] += 1
            q = prev_pos.get(uid)
            if q is not None and q == (int(lane), int(pos)):
                standing[c] += 1
        for uid in miss:
            lane = int(v["game"][uid][0])
            cat_miss[categorize(lane, kinds, feeders, simulated)] += 1
        prev_pos = {uid: (int(e[0]), int(e[1])) for uid, e in v["sim"].items()}
    n = len(views)
    persistent = collections.Counter()
    transient = collections.Counter()
    from_start = collections.Counter()
    for uid, t in uid_ticks.items():
        if t >= max(1, n // 2):
            persistent[uid_cat[uid]] += 1
        if t <= 2:
            transient[uid_cat[uid]] += 1
        if uid in first_set and t >= max(1, n // 2):
            from_start[uid_cat[uid]] += 1
    tot_ph = sum(cat_ph.values())
    tot_miss = sum(cat_miss.values())
    print("%d compared updates, %d simulated item-updates (%d on lanes past the recording, not sorted), %d game item-updates on "
          "simulated recorded lanes; phantoms %d (%.2f%% of the game's), missing %d (%.2f%%)"
          % (n, sim_total, outside, game_total, tot_ph, 100.0 * tot_ph / max(1, game_total), tot_miss, 100.0 * tot_miss / max(1, game_total)))
    print("%-20s %9s %6s %10s %10s %8s %9s %10s %9s" % ("category", "phantoms", "%", "never read", "standing", "uids", "persist.", "from start", "missing"))
    rows = {}
    for c in CATS:
        if cat_ph[c] == 0 and cat_miss[c] == 0:
            continue
        uids = sum(1 for u, cc in uid_cat.items() if cc == c)
        rows[c] = {"phantom_item_updates": cat_ph[c], "never_read": never_read[c], "standing": standing[c], "uids": uids,
                   "persistent_uids": persistent[c], "from_start_uids": from_start[c], "transient_uids": transient[c],
                   "missing_item_updates": cat_miss[c]}
        print("%-20s %9d %5.1f%% %10d %10d %8d %9d %10d %9d" % (c, cat_ph[c], 100.0 * cat_ph[c] / max(1, tot_ph), never_read[c],
                                                                standing[c], uids, persistent[c], from_start[c], cat_miss[c]))
    print("lanes with the most phantom item-updates:")
    for key, cnt in lane_ph.most_common(a.top):
        m = kinds.get(key, ("?", "?"))
        mid = lanes.get(key, (None, (0, 0), None))[1]
        print("  lane %d (unit %d line %d, %s %s at %.1f,%.1f): %d, %s" % (key, key // 8, key % 8, m[0], m[1], mid[0] / 256.0, mid[1] / 256.0,
                                                                        cnt, categorize(key, kinds, feeders, set(kinds))))
    live_rows = {}
    if a.dump:
        with open(a.run, encoding="utf-8") as f:
            run = json.load(f)
        pl = collections.Counter()
        kinds_map = bvc.kind_map(views, names)
        rep = bvc.score_live(truth, pathlib.Path(a.dump), pathlib.Path(a.dump + ".apply.jsonl"), tuple(run["area"]), kinds_map, phantom_lanes=pl)
        if rep is None:
            print("live: no recorded tick was drawn")
        else:
            live_cat = collections.Counter()
            live_lat = collections.Counter()
            live_lane = collections.Counter()
            live_dbl = collections.Counter()  # drawn on top of a matched item of its kind: a double draw, not seen as such
            for (key, lat, dbl), cnt in pl.items():
                c = categorize(key, kinds, feeders, set(kinds))
                live_cat[c] += cnt
                if lat:
                    live_lat[c] += cnt
                if dbl:
                    live_dbl[c] += cnt
                live_lane[key] += cnt
            tot = sum(live_cat.values())
            print("LIVE draw (section L): visible %.1f%%, phantoms %.2f%% (%d item-ticks; off the lattice %.1f%%); by the record's lane:"
                  % (rep["visible_pct"], rep["phantom_pct"], tot, rep["phantom_solid_pct"]))
            print("%-20s %9s %6s %10s %12s" % ("category", "phantoms", "%", "lattice", "double draw"))
            for c in CATS:
                if live_cat[c]:
                    live_rows[c] = {"phantom_item_ticks": live_cat[c], "lattice": live_lat[c], "double_draw": live_dbl[c]}
                    print("%-20s %9d %5.1f%% %10d %12d" % (c, live_cat[c], 100.0 * live_cat[c] / max(1, tot), live_lat[c], live_dbl[c]))
            print("(double draw: the phantom is drawn within 0.03 tile of a matched item of its kind: two records for one item, "
                  "which overlap on screen; the rest stand or move where the game has nothing)")
            print("live lanes with the most phantom item-ticks:")
            for key, cnt in live_lane.most_common(a.top):
                m = kinds.get(key, ("?", "?"))
                mid = lanes.get(key, (None, (0, 0), None))[1]
                print("  lane %d (unit %d line %d, %s %s at %.1f,%.1f): %d, %s" % (key, key // 8, key % 8, m[0], m[1], mid[0] / 256.0, mid[1] / 256.0,
                                                                                cnt, categorize(key, kinds, feeders, set(kinds))))
            live_rows["_motion"] = rep["motion"]
    if a.json:
        pathlib.Path(a.json).write_text(json.dumps({"live": live_rows, "updates": n, "sim_item_updates": sim_total, "game_item_updates": game_total,
                                                    "phantoms": tot_ph, "outside_recording": outside, "missing": tot_miss, "categories": rows,
                                                    "top_lanes": lane_ph.most_common(a.top), "names": names}, indent=1))


if __name__ == "__main__":
    main()
