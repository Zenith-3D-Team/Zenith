#!/usr/bin/env python3
"""The belt playback side by side: one recorded bus drawn three times, the panels next to each other in one mp4.

    python tools/belt_playback_clip.py [bus-stand-v2] [--seconds 10] [--every 6] [--plan]

OPENS A WINDOW, three times one after the other (muted, without taking the focus), unless --plan is given: that only
picks the stretch and prints what would run. Each panel is a replay of the same fixture (tools/belt_truth.py --fixture:
its recorded bridge stream, frame by frame, no Factorio) with the same camera, clock and models; only where the items'
positions come from differs:

  The game    --belt-v2-playback=<the recording read every tick>
  V2 today    Belt v2 as it is (on the CPU drawing path, as the other two; --v2-draw gpu = the default one)
  Playback    --belt-v2-playback=<the recording read every 6 ticks>

- The stretch (--seconds) and the panels' part of the view are picked from the RECORDING alone, never from a panel: the
  ones where the most items on full lanes hop, that is start to move after standing (the recording's first 15 s left
  out, where v2 is still settling). --from-tick / --center-x override.
- Every frame of the stretch is a PNG (the truth log's `burst`). A panel's frame is matched by the belt tick it was
  drawn at, never by wall time; the farthest match of each panel is printed.
- Out: <out>/belt-playback.mp4 (60 fps, one tick a frame), belt-playback-half.mp4 (the same frames at half speed) and
  clip.json (what was picked, and each replay's scores). The PNGs are deleted after, --keep keeps them.
Needs ffmpeg and the two sample files (made here when missing: tools/belt_playback_make.py).
"""

import argparse
import json
import pathlib
import shutil
import subprocess
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import belt_playback_make as M  # noqa: E402
import belt_truth_fixture as F  # noqa: E402

GAP = 64  # between two items packed on a lane, 1/256 tile
STOOD = 6  # ticks an item stood before the start that counts as a hop
SETTLE = 900  # ticks at the recording's start left out of the pick: v2 is still settling there (98.98% of its items
#               within 0.15 tile in the first 10 s, 99.4% after), which would count against it
PAD = 45  # frames taken before and after the stretch
PANEL_W, PANEL_H = 640, 900
LABELS = ("The game", "V2 today", "Playback")


def full_lanes(lane, place, length):
    """One tick: which lanes are full, every slot from the front to the back taken (bool by lane)."""
    np = M.np
    n = np.bincount(lane[lane >= 0], minlength=len(length))
    back, front = np.zeros(len(length), np.int64), np.full(len(length), 1 << 30, np.int64)
    np.maximum.at(back, lane[lane >= 0], place[lane >= 0])
    np.minimum.at(front, lane[lane >= 0], place[lane >= 0])
    return (n >= 2) & (front < GAP) & (back - front <= (n - 1) * GAP + 2) & (length - back <= GAP)


def hops(truth):
    """(tick index, x, y in tiles) of every item that starts to move on a full lane after standing STOOD ticks."""
    np = M.np
    pts = [np.array(m[8], np.float64).reshape(-1, 2) for m in truth.lanes]
    shown = np.array([not (m[6] == "underground-belt" and int(m[2]) > 2) for m in truth.lanes])
    still = np.zeros(truth.lane.shape[1], np.int32)
    out = []
    for i in range(1, len(truth.ticks)):
        a, b = truth.lane[i - 1], truth.lane[i]
        same = (a == b) & (b >= 0)
        stood = same & (truth.place[i] == truth.place[i - 1])
        went = np.nonzero((a >= 0) & (b >= 0) & ~stood & (still >= STOOD))[0]
        if len(went):
            full = full_lanes(a, truth.place[i - 1], truth.length) & shown
            for k in went[full[a[went]]].tolist():
                p = pts[a[k]]
                f = min(max(truth.place[i - 1, k] / truth.length[a[k]], 0.0), 1.0) * (len(p) - 1)
                j = min(int(f), len(p) - 2)
                x, y = p[j] + (p[j + 1] - p[j]) * (f - j)
                out.append((i, x / 256.0, y / 256.0))
        still = np.where(stood, still + 1, 0)
    return np.array(out, np.float64).reshape(-1, 3)


def pick(found, ticks, span, view, width, step=0.5, settle=SETTLE):
    """The `span` ticks and `width` tiles of the view (x0, y0, x1, y1) with the most hops: (first tick index, the
    middle's x, its hops, the median of all the stretches' there). The earliest and leftmost of equals."""
    np = M.np
    # (a second of the recording left at the end for the frames around the stretch)
    first, last = settle, ticks - span - 60
    if last < first:
        raise SystemExit("the recording is shorter than the clip")
    cols = max(1, int((view[2] - view[0] - width) / step) + 1)
    counts = np.zeros((ticks, cols), np.int64)
    seen = found[(found[:, 2] >= view[1]) & (found[:, 2] <= view[3])]
    for c in range(cols):
        x0 = view[0] + c * step
        inside = seen[(seen[:, 1] >= x0) & (seen[:, 1] <= x0 + width)]
        counts[:, c] = np.bincount(inside[:, 0].astype(np.int64), minlength=ticks)
    total = np.vstack([np.zeros((1, cols), np.int64), np.cumsum(counts, 0)])
    sums = total[first + span:last + span + 1] - total[first:last + 1]
    i, c = np.unravel_index(int(np.argmax(sums)), sums.shape)
    return first + int(i), view[0] + c * step + width / 2.0, int(sums[i, c]), float(np.median(sums[:, c]))


def shot_ticks(log, folder):
    """[(the belt tick on the picture, its PNG)] of a burst, by tick. A PNG is asked for in frame f's process, before f
    is drawn: it shows the frame before, so the line before's tick is its own."""
    by_frame = {}
    with open(log, encoding="utf-8", errors="replace") as f:
        for line in f:
            if '"presented"' in line:
                try:
                    d = json.loads(line)
                except ValueError:
                    continue
                by_frame[int(d["f"])] = float(d["presented"])
    out = []
    for png in folder.glob("burst_*_f*.png"):
        t = by_frame.get(int(png.stem.rsplit("_f", 1)[1]) - 1)
        if t is not None:
            out.append((t, png))
    return sorted(out)


def match(shots, first, n):
    """The PNG drawn nearest to each of the ticks first .. first + n - 1, and the farthest one's distance."""
    np = M.np
    if not shots:
        raise SystemExit("no pictures: see the replay's client.out")
    at = np.array([s[0] for s in shots])
    want = np.arange(first, first + n, dtype=np.float64)
    k = np.abs(at[None, :] - want[:, None]).argmin(1)
    return [shots[i][1] for i in k], float(np.abs(at[k] - want).max())


def label_font():
    from PIL import ImageFont
    for name in ("segoeuib.ttf", "arialbd.ttf", "DejaVuSans-Bold.ttf"):
        try:
            return ImageFont.truetype(name, 34)
        except OSError:
            pass
    return ImageFont.load_default(34)


def frame_of(pngs):
    """One frame of the clip: each panel's PNG (its part of the view), at full size, with its label."""
    from PIL import Image, ImageDraw
    img = Image.new("RGB", (PANEL_W * len(pngs), PANEL_H))
    draw, font = ImageDraw.Draw(img), label_font()
    for i, png in enumerate(pngs):
        with Image.open(png) as im:
            img.paste(im.convert("RGB"), (i * PANEL_W, 0))
        draw.rectangle((i * PANEL_W, 0, i * PANEL_W + 24 + int(draw.textlength(LABELS[i], font)), 52), fill=(20, 20, 20))
        draw.text((i * PANEL_W + 12, 4), LABELS[i], font=font, fill=(255, 255, 255))
        if i:
            draw.rectangle((i * PANEL_W - 1, 0, i * PANEL_W + 1, PANEL_H), fill=(0, 0, 0))
    return img


def encode(frames, out, fps):
    """frames: PIL images of one size, to an mp4."""
    enc = None
    for img in frames:
        if enc is None:
            enc = subprocess.Popen(["ffmpeg", "-loglevel", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s",
                                    "%dx%d" % img.size, "-r", str(fps), "-i", "-", "-c:v", "libx264", "-preset", "medium",
                                    "-crf", "16", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(out)],
                                   stdin=subprocess.PIPE, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        enc.stdin.write(img.tobytes())
    enc.stdin.close()
    if enc.wait() != 0:
        raise SystemExit("ffmpeg failed on %s" % out)


def half_speed(clip, out):
    """The same frames, each shown twice as long."""
    r = subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", str(clip), "-vf", "setpts=2*PTS", "-r", "30", "-c:v",
                        "libx264", "-preset", "medium", "-crf", "16", "-pix_fmt", "yuv420p", "-movflags", "+faststart",
                        str(out)], creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    if r.returncode != 0:
        raise SystemExit("ffmpeg failed on %s" % out)


def playback_stats(client_out):
    """The last `[playback] {...}` line of a client's output; None when it never played."""
    got = None
    for line in pathlib.Path(client_out).read_text(encoding="utf-8", errors="replace").splitlines():
        if line.startswith("[playback] {"):
            got = json.loads(line[len("[playback] "):])
    return got


def plan(a):
    """What to draw: the stretch and the part of the view, from the recorded truth."""
    fx = F.fixture_path(a.fixture)
    bad = F.check_fixture(fx)
    if bad:
        raise SystemExit("fixture %s: %s" % (fx, "; ".join(bad)))
    meta = json.loads((fx / "fixture.json").read_text(encoding="utf-8"))
    w, h = (int(v) for v in meta.get("window", "1920x1080").split("x"))
    if w < PANEL_W or h < PANEL_H:
        raise SystemExit("the fixture's window %dx%d is smaller than a panel (%dx%d)" % (w, h, PANEL_W, PANEL_H))
    px = h / float(meta.get("size", 16.0))  # pixels a tile (the camera frames `size` tiles top to bottom)
    cx, cy = meta["run"]["stations"][a.station]["at"]
    truth = M.Truth(fx, a.station)
    span = int(round(a.seconds * 60))
    view = (cx - w / 2 / px, cy - PANEL_H / 2 / px, cx + w / 2 / px, cy + PANEL_H / 2 / px)
    found = hops(truth)
    i, x, n, usual = pick(found, len(truth.ticks), span, view, PANEL_W / px)
    if a.center_x is not None:
        x = a.center_x
    first = a.from_tick or truth.ticks[i]
    if not truth.ticks[0] + PAD <= first <= truth.ticks[-1] - span - PAD:
        raise SystemExit("--from-tick: the recording is %d..%d" % (truth.ticks[0], truth.ticks[-1]))
    left = min(max(int(round(w / 2 + (x - cx) * px - PANEL_W / 2)), 0), w - PANEL_W)
    print("%s: ticks %d..%d of %d..%d (%g s), the view round x %.1f (pixels %d..%d of %d)" % (
        meta["name"], first, first + span - 1, truth.ticks[0], truth.ticks[-1], a.seconds, x, left, left + PANEL_W, w))
    print("picked from the recording alone: %d items on full lanes start to move there after standing; %.0f in the usual "
          "%g s at that place, %d in the whole recording" % (n, usual, a.seconds, len(found)))
    return {"fixture": meta["name"], "folder": str(fx), "station": a.station, "first": first, "n": span,
            "center_x": x, "left": left, "top": (h - PANEL_H) // 2, "hops": n, "hops_usual": usual, "every": a.every}


def sides(p, v2_draw):
    """[(folder, client switches)] of the panels, left to right."""
    files = [M.default_out(p["folder"], p["station"], e) for e in (1, p["every"])]
    for e, f in zip((1, p["every"]), files):
        if not f.exists():
            M.make(p["folder"], p["station"], e, f)
    play = ["--belt-engine=v2", "--belt-v2-playback=%s" % files[0].as_posix()]
    return [("game", play), ("v2", ["--belt-engine=v2", "--belt-v2-draw=%s" % v2_draw]),
            ("playback", ["--belt-engine=v2", "--belt-v2-playback=%s" % files[1].as_posix()])]


def replay(p, name, args, out, fps_cap):
    """One windowed replay with the stretch's frames as PNGs; its report."""
    import belt_truth_run as R
    ra = R.parse(["--fixture", p["folder"], "--no-focus", "--fps-cap", str(fps_cap), "--spike-log", "off",
                  "--shot-every", "3600"])
    ra.extra_cmds = ["at\t%d\tburst\t%s\t%d\t%d,%d,%d,%d" % (p["first"] - PAD, (out / name / "frames").as_posix(), p["n"] + 2 * PAD,
                                                              p["left"], p["top"], PANEL_W, PANEL_H)]
    meta = json.loads((pathlib.Path(p["folder"]) / "fixture.json").read_text(encoding="utf-8"))
    return F.replay_once(ra, pathlib.Path(p["folder"]), meta, out / name, args, [], name)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("fixture", nargs="?", default="bus-stand-v2")
    ap.add_argument("--station", default="save")
    ap.add_argument("--seconds", type=float, default=10.0)
    ap.add_argument("--every", type=int, default=6, help="ticks between the Playback panel's readings (6)")
    ap.add_argument("--from-tick", type=int, default=0, help="the stretch's first tick (default: picked)")
    ap.add_argument("--center-x", type=float, default=None, help="the panels' middle, map x (default: picked)")
    ap.add_argument("--v2-draw", choices=("cpu", "gpu"), default="cpu", help="V2 today's drawing path")
    ap.add_argument("--fps-cap", type=int, default=30, help="the replay's pace (30: the PNGs keep up; no effect on the clip)")
    ap.add_argument("--out", default="")
    ap.add_argument("--plan", action="store_true", help="only pick and print, no window")
    ap.add_argument("--keep", action="store_true", help="keep the PNGs")
    a = ap.parse_args(argv)
    p = plan(a)
    todo = sides(p, a.v2_draw)
    for name, args in todo:
        print("  %-9s %s" % (name, " ".join(args)))
    if a.plan:
        return 0
    if not shutil.which("ffmpeg"):
        raise SystemExit("no ffmpeg on the PATH")
    import test_telemetry
    test_telemetry.refuse_if_locked()
    out = pathlib.Path(a.out) if a.out else F.main_checkout() / "art-src" / "belt-playback" / time.strftime("clip-%Y%m%d-%H%M%S")
    out = out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    panels, bad = [], []
    for name, args in todo:
        res = replay(p, name, args, out, a.fps_cap)
        stats = playback_stats(out / name / "client.out")
        pngs, off = match(shot_ticks(out / name / "client_draw.jsonl", out / name / "frames"), p["first"], p["n"])
        panels.append(pngs)
        p[name] = {"switches": args, "farthest_tick": off, "playback": stats, "rows": res["rows"], "asks": res["asks"]}
        print("%s: %d pictures, the farthest %.2f ticks from its own tick; %s" % (name, len(set(pngs)), off, stats or "no playback"))
        if off > 1.0:
            bad.append("%s: a picture %.2f ticks off" % (name, off))
        if (name != "v2") != bool(stats) or (stats and stats["violations"]):
            bad.append("%s: playback %s" % (name, stats))
    clip, half = out / "belt-playback.mp4", out / "belt-playback-half.mp4"
    encode((frame_of(f) for f in zip(*panels)), clip, 60)
    half_speed(clip, half)
    (out / "clip.json").write_text(json.dumps(p, indent=1, default=str), encoding="utf-8")
    if not a.keep:
        for name, _ in todo:
            for png in (out / name / "frames").glob("burst_*_f*.png"):
                png.unlink()
    print("%s\n%s" % (clip, half))
    for b in bad:
        print("INVALID CLIP: " + b)
    return 2 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
