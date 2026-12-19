#!/usr/bin/env python3
"""(v2-rebuild-frame) Per frame around a belt built or mined in a belt_truth.py run: the game's items with nothing of
their kind drawn within 0.25 tile (missing) and drawn items with no game item of their kind within 0.25 tile (extra),
inside the frame's item view rect, from the run folder's client_draw.jsonl and bt_<st>_truth.jsonl / bt_<st>_lanes.json.

    python tools/belt_live/v2/change_frames.py <run folder> [--station L] [--before 30] [--after 60] [--all]
        [--region auto|all|<n>] [--near 16]

The change ticks are the run's `--toggle "<t>:rcon:..."` segments (run.json). Prints one line per frame with any
missing or extra (`--all`: every frame), then per change the frames counted, the item-frames missing / extra and
the worst frame. Frames are matched at the v2 drawing's drawn tick (`t2[0]`), the game's items interpolated as belt_truth_compare
does; `--stamp clock` matches at the client's clock `t` instead of the v2 drawing's drawn tick `t2[0]`. Position only within the kind: an item drawn under another id counts as drawn.
`--region auto` (default): only the track region holding the toggled belt (its `position={x,y}` in the toggle's rcon
text): the game's items on that region's lines and the drawn items inside its lines' box (+0.5 tile), so a station
whose view shows other regions (A, S) counts the change's region alone; `all` = the whole view, `<n>` = region n.
With `auto`, also only what is within `--near` tiles (default 16, 0 = no limit) of the toggled belt: station A's view
holds a whole track's region and misses 150-260 items a frame away from any change.
"""
import argparse
import json
import math
import pathlib
import re
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2]))
import belt_truth_compare as C  # noqa: E402

NEAR2 = 0.25 * 0.25
JUMP2 = 0.3 * 0.3  # (a drawn item with none of its kind this near in the frame before: it jumped)


def _grid(pts):
    g = {}
    for i, (x, y, n) in enumerate(pts):
        g.setdefault((math.floor(x * 2), math.floor(y * 2), n), []).append(i)
    return g


def _unmatched(a, b, near2=NEAR2):
    """How many of a's points have no point of b (same kind) within 0.25 tile (sqrt(near2))."""
    g = _grid(b)
    miss = 0
    for x, y, n in a:
        cx, cy = math.floor(x * 2), math.floor(y * 2)
        hit = False
        for gx in (cx - 1, cx, cx + 1):
            for gy in (cy - 1, cy, cy + 1):
                for i in g.get((gx, gy, n), ()):
                    bx, by, _ = b[i]
                    if (bx - x) ** 2 + (by - y) ** 2 <= near2:
                        hit = True
                        break
                if hit:
                    break
            if hit:
                break
        if not hit:
            miss += 1
    return miss


def _drawn_ticks(path):
    """frame -> the v2 drawing's drawn tick (`t2[0]`), where the log has it."""
    out = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            if '"t2"' not in line:
                continue
            try:
                d = json.loads(line)
            except ValueError:
                continue
            if "k" in d and d.get("t2"):
                out[int(d["f"])] = float(d["t2"][0])
    return out


def _toggle_pos(label):
    m = re.search(r"position=\{\s*(-?[\d.]+)\s*,\s*(-?[\d.]+)\s*\}", label)
    return (float(m.group(1)), float(m.group(2))) if m else None


def _region_of(lanes, label, region):
    """The region (its name in Lanes) to count, or None for the whole view."""
    if region == "all":
        return None
    if region != "auto":
        return "r%d" % int(region)
    tp = _toggle_pos(label)
    if not tp:
        return None
    px, py = tp
    best = None
    for L in lanes.lines.values():
        for x, y in L["pts"]:
            d = (x - px) ** 2 + (y - py) ** 2
            if best is None or d < best[0]:
                best = (d, L["region"])
    return best[1] if best and best[0] <= 1.0 else None


def _box(lanes, reg):
    xs = [x for L in lanes.lines.values() if L["region"] == reg for x, _y in L["pts"]]
    ys = [y for L in lanes.lines.values() if L["region"] == reg for _x, y in L["pts"]]
    return (min(xs) - 0.5, min(ys) - 0.5, max(xs) + 0.5, max(ys) + 0.5)


def analyse(run, station=None, before=30, after=60, show_all=False, out=print, stamp="drawn", region="auto",
            near=16.0):
    run = pathlib.Path(run)
    if station is None:
        st = sorted(run.glob("bt_*_truth.jsonl"))
        if not st:
            raise SystemExit("no bt_<st>_truth.jsonl in %s" % run)
        station = st[0].name.split("_")[1]
    meta = json.loads((run / ("bt_%s_lanes.json" % station)).read_text())
    lanes = C.Lanes(meta, ["r%d" % i for i in range(1, 200)])
    ticks, items, _names = C.read_truth(run / ("bt_%s_truth.jsonl" % station))
    rj = json.loads((run / "run.json").read_text())
    changes = [(seg[0], int(seg[1])) for seg in rj.get("segments", []) if int(seg[1]) >= 0]
    frames, _rws, _shots, _sw = C.read_client(run / "client_draw.jsonl")
    t2 = _drawn_ticks(run / "client_draw.jsonl") if stamp == "drawn" else {}
    res = []
    for label, ct in changes:
        rows = []
        prev_dp = None
        reg = _region_of(lanes, label, region)
        box = _box(lanes, reg) if reg else None
        pos = _toggle_pos(label) if region == "auto" and near > 0 else None
        if pos:
            nb = (pos[0] - near, pos[1] - near, pos[0] + near, pos[1] + near)
            box = nb if not box else (max(box[0], nb[0]), max(box[1], nb[1]), min(box[2], nb[2]), min(box[3], nb[3]))
        for f, tc, vr, pts, _ms in frames:
            t = t2.get(f, tc)
            if t < ct - before or t > ct + after:
                continue
            game = C.game_at(ticks, t, lanes)
            if game is None:
                continue
            gp = []
            for j, uid, place in game:
                if j not in lanes.lines or (reg and lanes.lines[j]["region"] != reg):
                    continue
                x, y, _tx, _ty = lanes.at(j, place)
                if box and not (box[0] <= x <= box[2] and box[1] <= y <= box[3]):
                    continue
                if vr and not (vr[0] <= x <= vr[2] and vr[1] <= y <= vr[3]):
                    continue
                gp.append((x, y, items.get(uid, ("?", 1))[0]))
            dp = [(x, y, n) for x, y, n, _lat in pts if (not vr or (vr[0] <= x <= vr[2] and vr[1] <= y <= vr[3]))
                  and (not box or (box[0] <= x <= box[2] and box[1] <= y <= box[3]))]
            miss = _unmatched(gp, dp)
            extra = _unmatched(dp, gp)
            # drawn items far from any of their kind in the frame before: what a frame's motion vectors stretch across
            # (the slabs of the owner's video under temporal AA / upscaling); a packed line moving at belt speed jumps none
            jump = _unmatched(dp, prev_dp, JUMP2) if prev_dp is not None else 0
            prev_dp = dp
            rows.append((f, t, len(gp), len(dp), miss, extra, jump))
            if show_all or miss or extra or jump:
                out("  %s f %d t %.2f (%+.2f) game %d drawn %d missing %d extra %d jumped %d" % (
                    label.split("=")[0], f, t, t - ct, len(gp), len(dp), miss, extra, jump))
        worst = max(rows, key=lambda r: r[4] + r[5]) if rows else None
        summ = {"label": label.split("=")[0], "tick": ct, "frames": len(rows), "region": reg,
                "missing": sum(r[4] for r in rows), "extra": sum(r[5] for r in rows),
                "worst": None if worst is None else {"f": worst[0], "dt": round(worst[1] - ct, 2), "game": worst[2],
                                                      "drawn": worst[3], "missing": worst[4], "extra": worst[5]}}
        res.append(summ)
        summ["box"] = box
        # the change's own frames (2 ticks before to 12 after: the first capture after the change is drawn there)
        # against the window's median frame, for stations whose view misses items in every frame (A)
        near_rows = [r for r in rows if ct - 2 <= r[1] <= ct + 12]
        med = sorted(r[4] + r[5] for r in rows)[len(rows) // 2] if rows else 0
        spike = max(near_rows, key=lambda r: r[4] + r[5]) if near_rows else None
        summ["median"] = med
        summ["spike"] = None if spike is None else {"f": spike[0], "dt": round(spike[1] - ct, 2), "missing": spike[4],
                                                    "extra": spike[5]}
        # frames (in the whole window) with over 10 items missing, and the worst frame-to-frame jump
        summ["bad_frames"] = sum(1 for r in rows if r[4] > 10)
        jw = max(rows, key=lambda r: r[6]) if rows else None
        summ["jump"] = None if jw is None else {"f": jw[0], "dt": round(jw[1] - ct, 2), "jumped": jw[6]}
        out("%s @%d (%s, box %s): %d frames, missing %d, extra %d item-frames; worst %s" % (
            summ["label"], ct, reg or "whole view", None if not box else [round(v, 1) for v in box], summ["frames"],
            summ["missing"], summ["extra"], summ["worst"]))
        out("    change frames (-2..+12 ticks): worst %s; window median missing+extra %d" % (summ["spike"], med))
        out("    frames with over 10 missing: %d; worst jump %s" % (summ["bad_frames"], summ["jump"]))
    return res


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("run")
    ap.add_argument("--station")
    ap.add_argument("--before", type=float, default=30.0)
    ap.add_argument("--after", type=float, default=60.0)
    ap.add_argument("--all", action="store_true")
    ap.add_argument("--stamp", choices=["drawn", "clock"], default="drawn",
                    help="match each frame at the v2 drawing's drawn tick t2[0] (default) or the clock's t")
    ap.add_argument("--region", default="auto", help="auto (the toggled belt's region, default), all, or a number")
    ap.add_argument("--near", type=float, default=16.0, help="with --region auto: tiles round the toggled belt (0 = all)")
    a = ap.parse_args()
    analyse(a.run, a.station, a.before, a.after, a.all, stamp=a.stamp, region=a.region, near=a.near)


if __name__ == "__main__":
    main()
