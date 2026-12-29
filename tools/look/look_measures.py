"""What of closer_looks.py's pictures and notes can be measured. Each function takes the finished steps of Factorio alone and gives
(answer, numbers): the answer in plain words, "not clear: ..." when the pictures or notes do not hold it."""
from __future__ import annotations

import pathlib
import re

import numpy as np


class Steps:
    """look_run.py's folder: a step's last good line of steps.jsonl, and its pictures."""

    def __init__(self, shots: pathlib.Path, lines: list[dict]) -> None:
        self.shots, self.wanted, self.ours = shots, (), {}  # wanted: the point's own steps; ours: what Zenith's run of them noted
        self.line = {str(d.get("step", "")).removeprefix("acc_"): d for d in lines if d.get("result") == "ok"}

    def picture(self, step: str, name: str):
        """A picture as numbers (height, width, 3), None when there is none."""
        from PIL import Image
        line = self.line.get(step)
        path = self.shots / str(line["check"]) / f"{name}.png" if line else None
        if path is None or not path.exists():
            return None
        with Image.open(path) as im:
            return np.asarray(im.convert("RGB")).astype(int)

    def states(self, step: str) -> list[dict]:
        line = self.line.get(step) or {}
        got = [line.get("before"), *(c.get("now") for c in line.get("changes") or []), line.get("after")]
        return [s for s in got if isinstance(s, dict)]

    def log(self, step: str) -> list[str]:
        return [str(x) for x in (self.line.get(step) or {}).get("game_log") or []]


def boxes(mask, least=12) -> tuple | None:
    """The middle 98 % of the marked places: left, top, right, bottom."""
    ys, xs = np.nonzero(mask)
    if len(xs) < least:
        return None
    return tuple(int(v) for v in (np.percentile(xs, 1), np.percentile(ys, 1), np.percentile(xs, 99), np.percentile(ys, 99)))


def changed(a, b, by=40):
    return np.abs(a - b).sum(axis=2) > by


def _count(state: dict, word: str) -> int:
    return sum(int(n) for k, n in (state.get("things") or {}).items() if word in k)


def paste_drag(s: Steps):
    counts = [_count(x, "iron-chest") for x in s.states("building_paste_drag") if x.get("things")]
    if not counts:
        return "not clear: nothing noted", {}
    most = max(counts)
    then = counts[counts.index(most):]
    copies = (most - 4) // 4
    steps = [a - b for a, b in zip(then, then[1:]) if a > b]
    if copies < 1:
        return "not clear: nothing was pasted", {"chests": counts}
    word = "yes, a held paste repeats along the drag: paste_drag on by default" if copies > 1 else "no, one paste a press: paste_drag stays off"
    undo = "; one Ctrl+Z took all of it" if steps and steps[0] == most - 4 else f"; one Ctrl+Z took {steps[0] // 4} of {copies}" if steps else ""
    return word + undo, {"copies": copies, "taken by each undo": steps, "chests": counts}


def remote_artillery(s: Steps):
    out = {}
    for step in ("building_artillery_map", "building_artillery_other"):
        flares = [m.group(1).strip() for t in s.log(step) for m in [re.search(r"flares=(.*?) shells=", t)] if m]
        out[step] = any(flares) if flares else None
    if out["building_artillery_other"] is None:
        return "not clear: the step did not run", out
    if not out["building_artillery_map"]:
        return "not clear: not even the own surface's map got a flare, so the click missed", out
    return ("yes: remote_artillery on by default" if out["building_artillery_other"] else "no: remote_artillery stays off"), out


def heat_range(s: Steps):
    bare = s.picture("owed_heat_range", "acc_owed_heat_nothing")
    out = {}
    for step, name in (("owed_heat_range", "pipe"), ("owed_heat_range", "tower"), ("owed_heat_range_held", "held")):
        im = s.picture(step, "acc_owed_heat_" + name)
        if bare is None or im is None:
            continue
        # heat reaches one tile round a thing (Factorio's default heating radius): the ring of tiles from its edge to there, 32 pixels a tile,
        # the character at (0, 1.5) in the middle. Against it the same picture far from everything: snow blows on Aquilo.
        x, y, half = {"pipe": (-1.5, -1.5, 0.5), "tower": (11.5, -1.5, 1.5), "held": (2.5, 3.5, 0.5)}[name]
        px, py, near, far = round(960 + x * 32), round(540 + (y - 1.5) * 32), round(half * 32) + 5, round((half + 1) * 32) - 3
        diff = changed(bare, im, 30)
        ring = np.zeros(diff.shape, bool)
        ring[py - far:py + far, px - far:px + far] = True
        ring[py - near:py + near, px - near:px + near] = False
        out[name] = [round(float(diff[ring].mean()) * 100), round(float(diff[700:850, 300:900].mean()) * 100)]
    if not out:
        return "not clear: pictures missing", out
    marked = [n for n, (ring, snow) in out.items() if ring > snow + 40]
    unsure = [n for n, (ring, snow) in out.items() if snow + 15 < ring <= snow + 40]
    numbers = {"changed % of the ring, of the ground elsewhere": out}
    if marked:
        return f"yes, the tiles round it are marked for: {', '.join(marked)}: --heat-range on by default", numbers
    return ("not clear: something changed round " + ", ".join(unsure) + "; look" if unsure else "no: --heat-range stays off"), numbers


def alert_grow(s: Steps):
    idle = s.picture("windows_a_alert_map", "acc_windows_a_alert_map_idle")
    spots = [(960 + dx * 6.4, 540 + dy * 6.4) for dx, dy in ((45, 0), (-45, 6), (3, -28))]  # zoom 0.2

    def size(im, x, y):
        cut = im[int(y) - 60:int(y) + 60, int(x) - 60:int(x) + 60]
        ground = np.median(np.concatenate([cut[:4].reshape(-1, 3), cut[-4:].reshape(-1, 3)]), axis=0)
        box = boxes(np.abs(cut - ground).sum(axis=2) > 90)
        return max(box[2] - box[0], box[3] - box[1]) + 1 if box else 0
    if idle is None:
        return "not clear: pictures missing", {}
    small = [size(idle, *p) for p in spots]
    big = [0, 0, 0]
    for i in (1, 2, 3):
        im = s.picture("windows_a_alert_map", f"acc_windows_a_alert_map_hover_{i}")
        if im is not None:
            big = [max(b, size(im, *p)) for b, p in zip(big, spots)]
    grown = [round(b / a, 2) for a, b in zip(small, big) if a >= 6 and b]
    numbers = {"pixels idle": small, "pixels hovered": big, "times": grown}
    if not grown:
        return "not clear: no icon at the three places (they blink)", numbers
    by = float(np.median(grown))
    return (f"HOVER_GROW = {by:.1f}" if by > 1.1 else "no growth seen: look whether the button was hit"), numbers


def wagon_doors(s: Steps):
    frames = [s.picture("trains_doors_run", f"acc_trains_doors_run_{i:02d}") for i in range(1, 41)]
    if any(f is None for f in frames):
        return "not clear: pictures missing", {}
    lanes, out = ("inserters_one_side", "inserters_idle", "no_inserters"), {}

    def box(x, y, w, h):  # tiles, the picture's middle at (-8, -1), 35.2 pixels a tile at zoom 1.1
        px, py = 960 + (x + 8) * 35.2, 540 + (y + 1) * 35.2
        return slice(max(0, int(py - h * 17.6)), int(py + h * 17.6)), slice(max(0, int(px - w * 17.6)), int(px + w * 17.6))
    for i, lane in enumerate(lanes):
        y = -13 + i * 8
        engine, wagon = box(-2, y - 0.7, 5, 2), box(-9, y - 0.7, 5, 2)
        moves = [float(np.abs(a[engine] - b[engine]).mean()) for a, b in zip(frames, frames[1:])]
        roof = [float(np.abs(a[wagon] - b[wagon]).mean()) for a, b in zip(frames, frames[1:])]
        still = [k for k, v in enumerate(moves) if v < 1.0]
        # the longest stretch without the engine moving is the stop
        runs, run = [], []
        for k in still:
            run = [*run, k] if run and k == run[-1] + 1 else [k]
            runs.append(run)
        stop = max(runs, key=len, default=[])
        if len(stop) < 8:
            out[lane] = "no stop found"
            continue
        moved = [round((k - stop[0]) * 0.25, 2) for k in stop if roof[k] > 2.5]
        out[lane] = {"stood s": round(len(stop) * 0.25, 1), "roof moved after s": moved}
    found = {n: v["roof moved after s"] for n, v in out.items() if isinstance(v, dict)}
    if len(found) < 3:
        return "not clear: a train's stop was not found", out
    opened = [n for n, v in found.items() if v]
    if not opened:
        return "no doors seen to move: look at the pictures", out
    if len(opened) == 3:
        return "the doors open at every stop: stands_open() is right as it is", out
    return f"the doors open only with {', '.join(opened)}: stands_open() must ask for that", out


def train_lights(s: Steps):
    im = s.picture("trains_night_lights_all", "acc_trains_night_lights_all")
    if im is None:
        return "not clear: pictures missing", {}
    out = {}
    for i, lane in enumerate(("moving (still parked here)", "at a signal", "at a stop", "by hand", "locomotive at each end")):
        y = 540 + (-17 + i * 8 + 1) * 28.8  # zoom 0.9, the middle at (-4, -1)
        row = im[max(0, int(y - 70)):int(y + 45)]
        dark = np.median(row, axis=(0, 1))
        red = (row[..., 0] - dark[0] > 70) & (row[..., 1] < row[..., 0] * 0.55) & (row[..., 2] < row[..., 0] * 0.55)
        blue = (row[..., 2] - dark[2] > 60) & (row[..., 0] < row[..., 2] * 0.6)
        lane_out = {}
        for word, mask in (("red", red), ("blue", blue)):
            box = boxes(mask, 25)
            lane_out[word] = "none" if box is None else "tiles %.0f to %.0f" % ((box[0] - 960) / 28.8 - 4, (box[2] - 960) / 28.8 - 4)
        out[lane] = lane_out
    seen = {k: ", ".join(w for w in ("red", "blue") if v[w] != "none") or "neither" for k, v in out.items()}
    return "; ".join(f"{k}: {v}" for k, v in seen.items()) + ". end_light() says: standing blue, moving red behind", out


def red_button(s: Steps):
    idle = s.picture("windows_a_queue_hover", "acc_windows_a_queue")
    on = s.picture("windows_a_queue_hover", "acc_windows_a_queue_hover_2")
    if idle is None or on is None:
        return "not clear: pictures missing", {}
    a, b = idle[30:260, :330], on[30:260, :330]
    red = changed(a, b, 60) & (b[..., 0] > 120) & (b[..., 1] < b[..., 0] * 0.65) & (b[..., 2] < b[..., 0] * 0.65)
    box = boxes(red)
    if box is None:
        return "not clear: nothing red came up at slot two (the pointer may have missed it)", {}
    x, y, w, h = box[0], box[1] + 30, box[2] - box[0] + 1, box[3] - box[1] + 1
    return f"the button is {w} x {h} at ({x}, {y}); the pointer was at (140, 90)", {"x": x, "y": y, "width": w, "height": h}


def worms(s: Steps):
    def middle(step):
        im = s.picture(step, "acc_" + step)
        return None if im is None else im[540 - 170:540 + 130, 960 - 150:960 + 150]
    out = {}
    for base, names in (("world_worms_nothing", ("character", "tank", "spidertron", "construction_robot")), ("world_turrets_no_biter", ("biter_at_22", "biter_at_15"))):
        rest = middle(base)
        for n in names:
            im = middle(base.rsplit("_", 1 if "worms" in base else 2)[0] + "_" + n)
            if rest is not None and im is not None:
                out[n] = round(float(changed(rest, im, 60).mean()) * 100, 1)
    if len(out) < 6:
        return "not clear: pictures missing", out
    up = [n for n, v in out.items() if v > 8]
    return "risen for: " + (", ".join(up).replace("_", " ") or "none of them"), {"changed % against alone": out}


def wagon_attach(s: Steps):
    out = {}
    for d in (12, 10, 9, 8, 7):
        im = s.picture("networks_wagon_attach", f"acc_networks_wagon_{d}")
        if im is not None:
            cut = im[330:470, 500:1300]  # the rail's row, from the parked wagon to beyond the held one
            out[d] = int(((cut[..., 1] > 130) & (cut[..., 0] < cut[..., 1] * 0.6) & (cut[..., 2] < cut[..., 1] * 0.7)).sum())
    if not out:
        return "not clear: pictures missing", out
    on = [d for d, n in out.items() if n > 60 and n > 2 * min(out.values())]
    return (f"the green mark shows from {max(on)} tiles on (client/scripts/player/stock_couple.gd: FURTHER = {max(on) - 7}, plus up to the next picture)" if on
            else "not clear: no green found; look"), {"green pixels at": out}


def concrete(s: Steps):
    out = {}
    for step in ("building_decon_all_plain", "building_decon_all_super", "building_decon_trees"):
        out[step] = [t.split(" ", 2)[-1] for t in s.log(step)]
    marks = {k: max((x.count("deconstructible-tile-proxy") for x in v), default=0) for k, v in out.items()}
    noted = {k: [x[:600] for x in v] for k, v in out.items()}
    if not out["building_decon_all_super"]:
        return "not clear: the step did not run", noted
    return (f"yes, {marks['building_decon_all_super']} tiles were marked" if marks["building_decon_all_super"] > 1 else "no, the tiles under them were left alone"), \
        {"tiles marked": marks, "noted": noted}


def in_hand(s: Steps):
    """Every hand that differs from the one before, over all the point's steps."""
    out = {}
    for step in s.wanted:
        if step not in s.line:
            continue
        hands = []
        for x in s.states(step):
            now = (f"ghost of {x['ghost_in_hand']}" if x.get("ghost_in_hand") else x.get("hand") or "empty") + (f" (over {x['selected']})" if x.get("selected") else "")
            if not hands or hands[-1] != now:
                hands.append(now)
        out[step] = hands
    return ("; ".join(f"{k}: {' > '.join(v)}" for k, v in out.items()) if out else "not clear: nothing noted"), {}


def boarding(s: Steps):
    said = next((t.rsplit("opened=", 1)[-1].split(" ", 1)[-1] for t in reversed(s.log("owed_board")) if "side:" in t), "")
    ours = str((s.ours.get("owed_board") or {}).get("said", {}).get("text") or "").rsplit("opened=", 1)[-1].split(" ", 1)[-1]
    if not said:
        return "not clear: nobody got in, so nothing was noted", {"Zenith": ours}
    whole = "" if "done" in said else " (cut short: the pressing ended first)"
    theirs = "" if "done" in ours else " (cut short)"
    return f"boards up to so many tiles from the box: {said.removesuffix('; done')}{whole}" + (f". Zenith: {ours.removesuffix('; done')}{theirs}" if ours else ""), {}


def wall_light(s: Steps):
    out = {}
    for word, step in (("shut", "networks_wired_gate_night"), ("open", "networks_wired_gate_open")):
        im = s.picture(step, "acc_" + step)
        for wall, x in (("wired", 960 - 5 * 128), ("not wired", 960 + 3 * 128)):  # zoom 4, the middle at (-0.5, 4.5)
            if im is None:
                continue
            cut = im[540 - 150:540 + 60, x - 70:x + 70]
            r, g, b = cut[..., 0], cut[..., 1], cut[..., 2]
            lit = {"red": (r > 110) & (g < r * 0.55) & (b < r * 0.55), "green": (g > 90) & (r < g * 0.7) & (b < g * 0.8)}
            most = max(lit, key=lambda k: int(lit[k].sum()))
            n = int(lit[most].sum())
            out[f"{wall}, gate {word}"] = {"colour": most if n > 12 else "none", "pixels": n,
                                           "middle colour": [int(v) for v in np.median(cut[lit[most]], axis=0)] if n > 12 else None}
    sides = (s.line.get("owed_gate_wall_sides") or {}).get("after") or {}
    if not out and not sides:
        return "not clear: pictures missing", {}
    if "error" in sides or sides.get("alone"):
        sides = {}  # (a script gets a connector on a wall that stands alone too: then it says nothing of what a player's wire can do)
    words = "; ".join(f"{k}: {v['colour']}" for k, v in out.items())
    takes = "; a wire holds on the wall at the gate's " + (", ".join(k.replace("_", " ") for k in ("end", "long_side", "alone") if sides.get(k)) or "neither side") if sides else ""
    return words + takes, {"lights": out, "takes a wire": sides}


def platform_delete(s: Steps):
    seen = [m.group(1) for t in s.log("owed_platform_delete") for m in [re.search(r"doomed=(\S+)", t)] if m]
    before = s.picture("owed_platform_delete", "acc_owed_delete_list")
    green = {}
    for i in range(1, 7):
        im = s.picture("owed_platform_delete", f"acc_owed_delete_{i}")
        if im is not None and before is not None:
            cut = im[250:850, 500:1420]
            hit = changed(before[250:850, 500:1420], cut) & (cut[..., 1] > 110) & (cut[..., 0] < cut[..., 1] * 0.8) & (cut[..., 2] < cut[..., 1] * 0.7)
            green[i] = int(hit.sum())
    numbers = {"marked for deletion, as it changed": seen, "green pixels after click": green}
    if len(set(seen)) > 1:
        if max(green.values(), default=0) > 400:
            return "yes: a question with a green button came, and the platform was marked for deletion after E", numbers
        return "not clear: the platform was marked, but no question was found; by the click alone, or by E? Look", numbers
    return "not clear: the platform was never marked; the bin was missed or E does nothing. Look, or do it by hand", numbers


def remote_unexplored(s: Steps):
    seen = [tuple(m.groups()) for t in s.log("owed_artillery_unexplored") for m in [re.search(r"near=(\d+) far=(\d+) charted=(\w+)", t)] if m]
    if not seen:
        return "not clear: nothing noted", {}
    near, far = max(int(n) for n, _f, _c in seen), max(int(f) for _n, f, _c in seen)
    if seen[0][2] == "true":
        return "not clear: the far place was charted already", {"near": near, "far": far}
    if not near:
        return "not clear: not even the click on explored ground gave a flare", {"near": near, "far": far}
    return ("yes: Zenith should let it too" if far else "no: as Zenith has it"), {"flares near": near, "flares on unexplored ground": far}


def confirms(s: Steps):
    out = {}
    for step, key in (("building_e_train_stop", "name="), ("building_e_map_tag", "tag="), ("building_alt_b", "hand=")):
        seen = []
        for t in s.log(step):
            if key in t:
                now = t[t.index(key):][:120]
                if not seen or seen[-1] != now:
                    seen.append(now)
        out[step] = seen
    if not any(out.values()):
        return "not clear: nothing noted", out
    return "; ".join(f"{k}: {' > '.join(v) or 'nothing noted'}" for k, v in out.items()), {}


def stands(s: Steps):
    out = {}
    for step in ("owed_paste_over", "owed_paste_flip"):
        out[step] = [t.split("opened=", 1)[-1][:600] for t in s.log(step)]
    return "what stood after each click is under the numbers" if any(out.values()) else "not clear: nothing noted", out
