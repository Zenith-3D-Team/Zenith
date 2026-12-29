#!/usr/bin/env python3
"""How each of Factorio's pictures of a tree is best drawn with our one model of its kind: writes `pictures` into
client/data/nature_looks.json (numbers only; the pictures stay in the player's install).

    python tools/models/nature/tree_pictures.py [KIND ...] [--score] [--models DIR]

The game says which picture a tree has (`tv`, scripts/tree_looks.lua). Per picture the model gets a turn, a width, a height, a
depth and a lean, found by trying: the ones whose outline from Factorio's side (48 degrees up) covers the picture's best.
Outlines are compared as the share of their union both cover, trunk and leaves together, small gaps between the leaves
closed. A picture is seen from one side only, so nothing says how deep a tree is: its depth stays within DEEPEST
of its width, and a little is taken off for what is squashed or leans. Fallen trees (six kinds have two) are laid down as
nature_looks.gd does it, and get the way they lie, which side is down, their size and place.

`pictures`: a row a picture, [the basis' three rows, back x, back z]: the model's transform, less `back`, before the
small turn and size of its own each tree gets (nature_looks.gd placed). KIND (`01` ...): only those. --score: nothing is written;
how well the outlines agree now, with other points of the models than the fit used, against today's shapes turned at random
(--tree-shapes=old). --models DIR: the .glb files from there instead of the pack.
"""
import json
import math
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.append(os.path.dirname(HERE))  # tools/models, after nature/ (both have a score.py)
import packs  # noqa: E402
import raster  # noqa: E402
import tree_sprites as ts  # noqa: E402

DATA = os.path.join(raster.REPO, "client", "data", "nature_looks.json")
PPT = 16                       # cells a tile
W, H = 9 * PPT, 10 * PPT
OX, OY = W / 2, H - 2.5 * PPT  # where the tree stands in them
DEEPEST = 1.4
TILT, SQUASH = 84.0, 0.3       # (tree_looks.py's fallen trees)
TURN, SIZE = 8.0, 0.02         # nature_looks.gd OWN_TURN, OWN_SIZE: each tree's own, either way


def _grow(m, r):
    out = m.copy()
    for dy in range(-r, r + 1):
        for dx in range(-r, r + 1):
            if dx * dx + dy * dy <= r * r + 1:
                out |= np.roll(np.roll(m, dy, 0), dx, 1)
    return out


def _closed(m, r=2):
    return ~_grow(~_grow(m, r), r)


def _cells(gx, gy):
    ok = (gx >= 0) & (gx < W) & (gy >= 0) & (gy < H)
    n = np.bincount(gy[ok].astype(int) * W + gx[ok].astype(int), minlength=W * H)
    return n.reshape(H, W) > 0


def picture_outline(kind, letter):
    m = np.zeros((H, W), bool)
    for part in ("trunk", "leaves"):
        img, (w, h, sx, sy) = ts.picture(kind, letter, part)
        ys, xs = np.nonzero(img[..., 3] > 0.5)
        m |= _cells(((xs + 0.5 - w / 2) / 64 + sx / 32) * PPT + OX, ((ys + 0.5 - h / 2) / 64 + sy / 32) * PPT + OY)
    return _closed(m)


def model_points(path, seed, n=26000):
    """Points all over the model where it is drawn: a leaf card only where its spray is."""
    m = raster.Model(path)
    rng = np.random.default_rng(seed)
    e1, e2 = m.p[:, 1] - m.p[:, 0], m.p[:, 2] - m.p[:, 0]
    area = np.linalg.norm(np.cross(e1, e2), axis=1)
    t = rng.choice(len(area), n, p=area / area.sum())
    u, v = rng.random(n), rng.random(n)
    over = u + v > 1
    u[over], v[over] = 1 - u[over], 1 - v[over]
    u, v = u[:, None], v[:, None]
    p = m.p[t, 0] + e1[t] * u + e2[t] * v
    uv = m.uv[t, 0] + (m.uv[t, 1] - m.uv[t, 0]) * u + (m.uv[t, 2] - m.uv[t, 0]) * v
    card = np.array([m.kind(i) == "card" for i in range(len(m.p))])[t] & (uv[:, 0] >= -0.5)
    q = uv * 2 - 1
    return p[~card | ((q * q).sum(1) < 0.8)]


def outline(p, basis, back=(0.0, 0.0)):
    q = p @ basis.T - np.array([back[0], 0.0, back[1]])
    return _closed(_cells(q[:, 0] * PPT + OX, OY - (q[:, 1] * raster.COS - q[:, 2] * raster.SIN) * PPT))


def agree(a, b):
    return (a & b).sum() / max((a | b).sum(), 1)


def turn(yaw):
    c, s = math.cos(yaw), math.sin(yaw)
    return np.array([[c, 0.0, s], [0.0, 1.0, 0.0], [-s, 0.0, c]])


def tipped(k):
    a = math.radians(-TILT)
    c, s = math.cos(a), math.sin(a)
    return np.diag([1.0, SQUASH, 1.0]) @ np.array([[c, -s, 0.0], [s, c, 0.0], [0.0, 0.0, 1.0]]) * k


def standing(v):
    """[turn, width, height, depth, lean east, lean south] -> basis, back. Its middle row is (0, height, 0): the leaves'
    look is carried in the other two (nature_looks.gd stamp)."""
    lean = np.array([[1.0, v[4], 0.0], [0.0, 1.0, 0.0], [0.0, v[5], 1.0]])
    return lean @ np.diag(v[1:4]) @ turn(v[0]), (0.0, 0.0)


def lying(v, side):
    """[way it lies, size, back along it, aside]; `side` 1 or -1: which side is down."""
    b = tipped(v[1]) @ np.diag([float(side), 1.0, float(side)])
    t = turn(v[0])
    back = t @ np.array([v[2], 0.0, v[3]])
    return t @ b, (back[0], back[2])


def _search(cost, start, step, n, rng):
    best, value = np.array(start, float), cost(start)
    for i in range(n):
        c = best + rng.normal(size=len(best)) * step * (1 - i / (n * 1.2))
        f = cost(c)
        if f < value:
            best, value = c, f
    return best, value


def fit_standing(ref, p, shape, rng):
    def cost(v):
        if not (0.4 < v[1] < 1.6 and 0.45 < v[2] < 1.5 and 0.4 < v[3] < 1.6 and max(abs(v[4]), abs(v[5])) < 0.25
                and abs(math.log(v[1] / v[3])) < math.log(DEEPEST)):
            return 9.0
        return 0.04 * abs(math.log(v[1] / v[3])) + 0.03 * (abs(v[4]) + abs(v[5])) - agree(ref, outline(p, *standing(v)))
    wide, high = min(max(shape[0], 0.45), 1.5), min(max(shape[1], 0.5), 1.4)
    starts = sorted((cost([y, wide, high, wide, 0.0, 0.0]), y) for y in np.arange(12) * math.tau / 12)[:3]
    runs = [_search(cost, [y, wide, high, wide, 0.0, 0.0], np.array([0.5, 0.12, 0.12, 0.12, 0.1, 0.1]), 220, rng) for _, y in starts]
    return standing(min(runs, key=lambda r: r[1])[0])


def fit_lying(ref, p, shape, rng):
    runs = []
    for side in (1, -1):
        def cost(v):
            if not (0.8 * shape[0] < v[1] < 1.2 * shape[0]):
                return 9.0
            return -agree(ref, outline(p, *lying(v, side)))
        starts = sorted((cost([y, shape[0], shape[4], 0.0]), y) for y in np.arange(16) * math.tau / 16)[:2]
        runs += [(*_search(cost, [y, shape[0], shape[4], 0.0], np.array([0.25, 0.08, 0.3, 0.3]), 160, rng), side) for _, y in starts]
    best = min(runs, key=lambda r: r[1])
    return lying(best[0], best[2])


def today(p, ref, shape):
    """The agreement of today's shape, turned at random."""
    out = []
    for y in np.arange(12) * math.tau / 12:
        if shape[2]:
            b, back = turn(y) @ tipped(shape[0]), turn(y) @ np.array([shape[4], 0.0, 0.0])
            out.append(agree(ref, outline(p, b, (back[0], back[2]))))
        else:
            out.append(agree(ref, outline(p, turn(y) @ np.diag([shape[0], shape[1], shape[0]]))))
    return float(np.mean(out))


def drawn(p, ref, row):
    """The agreement of a row of `pictures`, over the small turns and sizes trees get."""
    b, back = np.array(row[:9]).reshape(3, 3), np.array([row[9], 0.0, row[10]])
    out = []
    for d, s in ((-0.75, -0.5), (-0.25, 0.5), (0.25, -0.5), (0.75, 0.5)):
        t = turn(math.radians(TURN * d))
        q = t @ back
        out.append(agree(ref, outline(p, t @ b * (1 + SIZE * s), (q[0], q[2]))))
    return float(np.mean(out))


def main(argv):
    models = argv[argv.index("--models") + 1] if "--models" in argv else None
    kinds = [a for a in argv if len(a) == 2 and a.isdigit()]
    with open(DATA, encoding="utf-8") as f:
        data = json.load(f)
    trees = data["trees"]
    for kind in kinds or sorted({ts.tree_type(n) for n in trees}):
        name = "tree-" + kind
        path = os.path.join(models, name + ".glb") if models else packs.model_path(name)
        shapes = trees[name]["shapes"]
        refs = [picture_outline(kind, chr(97 + i)) for i in range(len(shapes))]
        if "--score" not in argv:
            p, rng = model_points(path, 3), np.random.default_rng(1)
            rows = []
            for ref, shape in zip(refs, shapes):
                b, back = (fit_lying if shape[2] else fit_standing)(ref, p, shape, rng)
                rows.append([round(float(v), 4) + 0.0 for v in [*b.ravel(), *back]])
            for n in trees:
                if ts.tree_type(n) == kind:
                    trees[n]["pictures"] = rows
        p = model_points(path, 11)
        before = [today(p, r, s) for r, s in zip(refs, shapes)]
        after = [drawn(p, r, row) for r, row in zip(refs, trees[name]["pictures"])]
        weights = np.array(trees[name]["weights"])
        print("%s  by the pictures' weights %.1f -> %.1f %%   " % (name, 100 * np.average(before, weights=weights), 100 * np.average(after, weights=weights)),
              " ".join("%s %.0f>%.0f" % (chr(97 + i), 100 * a, 100 * b) for i, (a, b) in enumerate(zip(before, after))), flush=True)
    if "--score" not in argv:
        with open(DATA, "w", encoding="utf-8", newline="\n") as f:
            f.write(json.dumps(data, indent=1, sort_keys=True) + "\n")


if __name__ == "__main__":
    main(sys.argv[1:])
