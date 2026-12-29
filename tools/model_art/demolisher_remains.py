"""What a demolisher leaves on Vulcanus: a mound of porous flesh gone hard under big dark shell plates, some of them stuck in
the ground against its foot. Five shapes, demolisher-corpse-1 to -5, at the big one's size: its box is 7 x 7 tiles, its pictures
are 8 to 12 wide on the screen with their crumbs, these 8 to 9.5. The client draws them at 0.5, 0.75 and 1 for the small, medium
and big one, and turns them three ways: the fifteen pictures Factorio has.

    <venv python> tools/model_art/demolisher_remains.py [--out DIR] [--check]

Writes into client/assets/models/packs/placeholders. Numpy, scipy and Pillow: no Blender, no Godot. Own shapes and own
painted pictures (tools/models/skin_paint.py); from Factorio come only sizes and mean colours, as the numbers below.

`plate()` is a small sister of the living one's slabs (tools/model_art/demolisher.py, slab()), made at the same time: arched,
a quarter of a tile thick, a torn rear edge. The two can become one later.
"""

import argparse
import math
import sys
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "models"))

import skin_paint as sp  # noqa: E402
from skin_paint import clouds, mix, noise, ramp, unit, warts  # noqa: E402

PACK = HERE.parents[1] / "client" / "assets" / "models" / "packs" / "placeholders"
GENERATOR = "Zenith tools/model_art/demolisher_remains.py"
SHAPES = 5
BUDGET = 1700
HEIGHT = 2.6   # the mound's; the plates on top stand a little over it
HALF = 3.45    # how far it reaches from its middle; the plates at its foot stand out past it, to 5 at most
THICK = 0.27   # a plate's
SHELLS = 4     # plates of different shapes; the others are these, turned and stretched

# The means of Factorio's fifteen pictures: flesh 64, 53, 50, the tenth of it that is brightest 93, 80, 77; plates 32, 29, 28.
# Painted over with pores, wear and shade, the pictures here come to 70, 57, 53 and 37, 34, 34: a little more, as the client
# shades the sides.
FLESH, FLESH_PALE, PORE = (83, 68, 63), (110, 91, 85), (20, 14, 13)
PLATE, PLATE_WORN, CRACK = (25, 23, 23), (66, 62, 61), (8, 7, 7)
STONE = (42, 37, 36)


class Mound:
    """Half an ellipsoid pushed about: how high it is above any place."""

    def __init__(self, seed):
        rnd = np.random.default_rng(seed)
        self.seed = seed
        self.long = HALF * (1.0 + 0.10 * (rnd.random() - 0.5))
        self.broad = HALF * (0.84 + 0.14 * rnd.random())
        self.top = HEIGHT * (0.94 + 0.10 * rnd.random())
        self.turn = rnd.random() * math.pi
        a = rnd.random(3) * 2 * math.pi
        # Two or three shoulders: lower heaps that lean on the main one.
        self.humps = [(math.cos(t) * r, math.sin(t) * r, w, h) for t, r, w, h in
                      zip(a, 1.4 + 0.9 * rnd.random(3), 0.9 + 0.5 * rnd.random(3), 0.45 + 0.5 * rnd.random(3))]

    def reach(self, angle):
        """How far out its foot is in a direction."""
        a = angle - self.turn
        r = 1 / np.sqrt((np.cos(a) / self.long) ** 2 + (np.sin(a) / self.broad) ** 2)
        return r * (1 + 0.07 * np.sin(3 * angle + self.seed) + 0.05 * np.sin(5 * angle + 2.1 * self.seed))

    def height(self, x, z):
        x, z = np.asarray(x, float), np.asarray(z, float)
        out = np.hypot(x, z) / self.reach(np.arctan2(z, x))
        h = self.top * np.clip(1 - out ** 2.3, 0, 1) ** 0.62
        for hx, hz, w, tall in self.humps:
            h = h + tall * np.exp(-((x - hx) ** 2 + (z - hz) ** 2) / (w * w)) * np.clip(1.25 - out, 0, 1)
        p = np.stack([x, np.zeros(x.shape), z], -1)
        return h * (0.90 + 0.22 * clouds(p, 0.9, self.seed)) * (self.top / (self.top + 0.35))

    def normal(self, x, z, d=0.12):
        n = np.array((self.height(x - d, z) - self.height(x + d, z), 2 * d, self.height(x, z - d) - self.height(x, z + d)), float)
        return unit(n)

    def skin(self, rows=10, segs=24):
        """Rings from the foot, a little under the ground, to the top."""
        a = 2 * np.pi * np.arange(segs) / segs
        far = self.reach(a)
        out = []
        for k in range(rows):
            t = 1 - k / (rows - 1)
            x, z = np.cos(a) * far * t ** 0.85, np.sin(a) * far * t ** 0.85
            y = self.height(x, z) if k else np.full(segs, -0.12)
            out.append(np.stack([x, y, z], -1))
        pts = np.array(out)
        pts[-1] = pts[-1].mean(0)
        return np.concatenate([pts, pts[:, :1]], 1)


def paint_flesh(t):
    """Pinkish flesh full of pores, like coarse slag; smooth and paler in folds, dark at the foot."""
    p = t.p
    big, fine = clouds(p, 0.8, 301), clouds(p, 4.0, 302)
    pores = warts(p, 0.13, 303, 0.42)
    small = warts(p, 0.07, 304, 0.55)
    bare = ramp(0.60, 0.72, clouds(p, 1.1, 305))  # skin without pores
    pore = np.clip(ramp(0.10, 0.65, pores) + 0.6 * ramp(0.3, 0.8, small), 0, 1) * (1 - 0.85 * bare)
    colour = mix(FLESH, FLESH_PALE, ramp(0.35, 0.8, fine) * 0.7 + 0.2 * bare) * (0.72 + 0.42 * big + 0.14 * fine)[..., None]
    colour = mix(colour, PORE, pore * 0.72 + 0.45 * (1 - ramp(0.0, 0.5, p[..., 1])))
    height = 0.09 * big + 0.05 * fine - 0.07 * pore
    return colour, height, 0.88 - 0.12 * bare, (1 - 0.55 * pore) * (0.45 + 0.55 * ramp(-0.1, 0.8, p[..., 1])) * (0.7 + 0.3 * ramp(-0.2, 0.7, t.n[..., 1]))


def paint_plate(t):
    """A shell plate's upper side: near black stone, worn paler on its ridges, cracked, flaked along the rim."""
    p = t.p
    fine, grit = clouds(p, 3.2, 311), noise(p, 24.0, 312)
    ridge = 1 - np.abs(clouds(p, 0.9, 313) - 0.5) * 2
    vein = np.abs(noise(p + 0.9 * (clouds(p, 1.3, 315) - 0.5)[..., None], 1.0, 314) - 0.5) * 2
    crack = 1 - ramp(0.004, 0.028, vein)
    rim = ramp(0.80, 1.0, np.maximum(np.abs(t.u * 2 - 1), np.abs(t.t * 2 - 1)))
    dents = warts(p, 0.42, 316)
    streak = noise(p * np.array((5.0, 1.0, 1.2)), 1.6, 317)  # down its length
    worn = ramp(0.60, 1.10, ridge * 0.6 + streak * 0.35 + fine * 0.25) * 0.8 + 0.25 * rim * ramp(0.45, 0.7, fine) + 0.2 * ramp(0.6, 0.9, grit) * fine
    colour = mix(PLATE, PLATE_WORN, worn) * (0.84 + 0.28 * fine + 0.2 * (grit - 0.5))[..., None]
    colour = mix(colour, CRACK, crack * 0.6 + 0.25 * dents)
    return colour, 0.07 * ridge + 0.03 * fine + 0.012 * grit - 0.08 * crack - 0.06 * dents, 0.74, 1 - 0.55 * crack - 0.15 * dents


def paint_break(t):
    """Its broken edge and its under side."""
    fine = clouds(t.p, 5.0, 321)
    layer = np.abs(np.sin(t.t * 9 + fine * 5))
    return mix((13, 11, 11), (42, 38, 37), fine * 0.7 + layer * 0.25), 0.04 * layer + 0.03 * fine, 0.9, 0.75


def paint_stone(t):
    fine = clouds(t.p, 3.0, 331)
    return mix((18, 16, 16), STONE, ramp(0.2, 0.8, fine)) * (0.8 + 0.3 * noise(t.p, 14.0, 332))[..., None], 0.06 * fine, 0.92, 0.55 + 0.45 * ramp(-0.4, 0.6, t.n[..., 1])


def plate(seed, long, wide, bend, cells=(4, 6)):
    """(the upper side, its broken rim), in its own space: it lies on y 0, domed like a shell, its torn edge to the south."""
    rnd = np.random.default_rng(seed)
    ni, nj = cells[0] + 1, cells[1] + 1
    torn = rnd.random((ni, nj, 3)) - 0.5
    pts = np.zeros((ni, nj, 3))
    for i in range(ni):
        for j in range(nj):
            t, u = i / (ni - 1) * 2 - 1, j / (nj - 1) * 2 - 1
            # A rounded, uneven outline instead of a square one.
            k = 1 / max(1.0, (abs(t) ** 3 + abs(u) ** 3) ** (1 / 3))
            x, z = u * k * wide * 0.5, t * k * long * 0.5
            edge = i in (0, ni - 1) or j in (0, nj - 1)
            x += torn[i, j, 0] * wide * (0.14 if edge else 0.05)
            z += torn[i, j, 1] * long * (0.26 if i == ni - 1 else 0.12 if edge else 0.05)
            arch = bend * (1 - (2 * x / wide) ** 2) + 0.6 * bend * (1 - (2 * z / long) ** 2)
            pts[i, j] = (x, arch + THICK + torn[i, j, 2] * (0.05 if edge else 0.08), z)
    # The rim, once round, and in under it.
    ring = [pts[0, j] for j in range(nj)] + [pts[i, -1] for i in range(1, ni)] + [pts[-1, j] for j in range(nj - 2, -1, -1)] + [pts[i, 0] for i in range(ni - 2, 0, -1)]
    ring = np.array(ring + ring[:1])
    low = ring * np.array((0.88, 1.0, 0.88)) - np.array((0.0, THICK, 0.0))
    middle = np.repeat(ring[:-1].mean(0, keepdims=True) * np.array((1, 0, 1)) + np.array((0, bend * 0.7, 0)), len(ring), 0)
    return pts, np.array([ring, low, middle])


def laid(pts, at, normal, turn, sink):
    """Points from a plate's own space onto a place of the mound; what would reach into the ground ends there."""
    up = unit(normal)
    side = unit(np.cross(up, (math.sin(turn), 0.0, math.cos(turn))))
    front = np.cross(side, up)
    out = np.asarray(at) + pts[..., :1] * side + (pts[..., 1:2] - sink) * up + pts[..., 2:] * front
    out[..., 1] = np.maximum(out[..., 1], -0.12)
    return out


def places(rnd, which):
    """Where a mound's plates lie: [(angle, how far out as a share of its foot, size in tiles, lean), ...], `lean` 0 flat on the
    flesh, 1 upright. As Factorio's: one over the top and others down the flanks, small gaps of flesh between them (the last
    two shapes: a wide one on top and one nearly as wide before it), and broken ones stuck in the ground against its foot,
    standing out past it."""
    turn = (0.6, 2.7, 4.4, 1.7, 5.4)[which - 1]
    broad = which > 3
    out = [(turn, 0.08 + 0.10 * rnd.random(), (3.5 if broad else 2.5) + 0.3 * rnd.random(), 0.0)]
    flanks = 3 if broad else 4
    for k in range(flanks):
        out.append((turn + 2 * math.pi * (k + 0.20 * (rnd.random() - 0.5)) / flanks, (0.76 if broad else 0.70) + 0.05 * rnd.random(),
                    (3.1 if broad and k == 0 else 2.3) + 0.35 * rnd.random(), 0.0))
    feet = 8 - len(out)
    for k in range(feet):
        out.append((turn + 2 * math.pi * (k + 0.5 + 0.25 * (rnd.random() - 0.5)) / feet, 1.03 + 0.07 * rnd.random(),
                    2.3 + 0.6 * rnd.random(), 0.10 + 0.30 * rnd.random()))
    return out


def stone(at, size, seed):
    rnd = np.random.default_rng(seed)
    profile = [(math.sin(a) * size, math.cos(a) * size * 0.75) for a in np.linspace(0, math.pi * 0.62, 4)]
    return sp.turned((0.0, 1.0, 0.0), profile, 6, at, 1 + 0.5 * (rnd.random((4, 6)) - 0.5))


def remains(which):
    """One of the five."""
    seed = 400 + which * 7
    rnd = np.random.default_rng(seed)
    mound = Mound(seed)
    m = sp.Model("demolisher-corpse-%d" % which, size=768, gain=1.0)
    body = m.node("body")
    body.lay(m.sheet("flesh", mound.skin(), paint_flesh, out="up", disc=True))

    sheets = []
    for k, (a, out, size, lean) in enumerate(places(rnd, which)):
        r = out * float(mound.reach(a))
        x, z = math.cos(a) * r, math.sin(a) * r
        shape = k % SHELLS
        wide = 1.0 + 0.08 * shape
        top, rim = plate(500 + shape, 1.0, wide, 0.20)
        stretch = np.array((size / wide, 0.65 + 0.22 * size, size * (0.84 + 0.18 * rnd.random())))
        outward = np.array((math.cos(a), 0.35, math.sin(a)))
        at = (x, max(float(mound.height(x, z)), size * 0.26 * lean / 0.6), z)
        normal = (mound.normal(min(1.0, 0.94 / out) * x, min(1.0, 0.94 / out) * z) + np.array((0.0, 0.20, 0.0))) * (1 - lean) + outward * lean
        normal = normal + (rnd.random(3) - 0.5) * 0.18  # (they slid as it cooled)
        turn, sink = math.pi / 2 - a + (rnd.random() - 0.5), 0.12  # the torn edge downhill
        if shape == len(sheets):
            sheets.append((m.sheet("plate %d" % shape, top * np.array((2.6, 1.0, 2.6)), paint_plate, out="up", closed=False),
                           m.sheet("break %d" % shape, rim * np.array((2.6, 1.0, 2.6)), paint_break, weight=0.5)))
        body.lay(sheets[shape][0], laid(top * stretch, at, normal, turn, sink), out=tuple(np.asarray(at) - unit(normal) * 4))
        middle = laid(np.array((0.0, THICK * stretch[1], 0.0)), at, normal, turn, sink)
        body.lay(sheets[shape][1], laid(rim * stretch, at, normal, turn, sink), out=tuple(middle))

    rock = None
    for k in range(6):
        a = 2 * math.pi * (k + 0.8 * rnd.random()) / 6
        size = 0.16 + 0.24 * rnd.random()
        r = float(mound.reach(a)) * (1.02 + 0.20 * rnd.random())
        pts = stone((math.cos(a) * r, size * 0.15, math.sin(a) * r), size, 600 + k)
        if rock is None:
            rock = m.sheet("stone", pts, paint_stone, weight=0.8)
        body.lay(rock, pts)
    return m


def main():
    args = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    args.add_argument("--out", type=Path, default=PACK)
    args.add_argument("--check", action="store_true")
    o = args.parse_args()
    bad = 0
    for which in range(1, SHAPES + 1):
        m = remains(which)
        low, high = m.box()
        count = m.triangles()
        note = ""
        if count > BUDGET or high[1] > 3.6 or max(high[0], high[2], -low[0], -low[2]) > 5.0:
            bad += 1
            note = "  OUT OF BOUNDS"
        if not o.check:
            path = o.out / (m.name + ".glb")
            m.save(str(path), 1.0, GENERATOR)
            note += "  %d KB" % (path.stat().st_size // 1024)
        print("%s %5d triangles  %s .. %s%s" % (m.name, count, np.round(low, 2), np.round(high, 2), note))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
