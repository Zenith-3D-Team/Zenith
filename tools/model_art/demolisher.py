"""Vulcanus' demolisher: head, body segment and tail, at the big demolisher's size (scale 1).

  demolisher-head      dark cracked plates (a brow, a shoulder, a saddle behind), pale teeth round the mouth
  demolisher-segment   two overlapping grey streaked slabs over the back from side to side, near black where they break off,
                       over two rows of brown broken plates; hair-thin lava in the seam between; its skirt goes into the ground
  demolisher-tail      a short slab and a rough lump that runs out in the ground

Own shapes and own procedural pictures: from Factorio come only sizes and mean colours, as the numbers below. The client
draws the parts at the scale their prototypes carry (model_library.gd mover_model), a segment every PITCH tiles, so a slab's
rear edge stands over the front of the next part's, and its second slab lies under that one and closes the gap in a turn.

`slab()` lays one slab, over the back or anywhere else (`place`).

    python tools/model_art/demolisher.py [--out DIR] [--check]

Writes the three .glb into client/assets/models/packs/placeholders; the models before these are demolisher-*-old.glb there
(tools/models/vulcanus.py). Needs numpy and Pillow, no Blender and no Godot.

Coordinates here: x east, h up, z south (the model faces north), as in Godot; forge.py's own are (x, -z, h).
"""
from __future__ import annotations

import argparse
import json
from math import cos, pi, sin, sqrt, tau
from pathlib import Path
import struct
import sys

import numpy as np
from PIL import Image, ImageFilter

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import finish  # noqa: E402
import forge  # noqa: E402

OUT = HERE.parents[1] / "client" / "assets" / "models" / "packs" / "placeholders"
PITCH = 3.0
SKIRT = -0.35  # how deep the belly goes into the ground
# The boxes the models before these had (x, h, z: least, most); these keep them within 5 % of each size, but for the skirt.
BOXES = {
    "demolisher-head": ((-3.88, 0.0, -4.16), (4.02, 5.19, 3.72)),
    "demolisher-segment": ((-4.53, 0.0, -3.40), (4.43, 5.69, 3.81)),
    "demolisher-tail": ((-4.05, 0.0, -2.64), (3.96, 4.93, 6.12)),
}
BUDGETS = {"demolisher-head": 4400, "demolisher-segment": 2000, "demolisher-tail": 1000}

# Mean colours (sRGB) of Factorio's: a slab's worn top and its broken lower edge, the plates below, the dirt at the ground.
SLAB, SLAB_DARK = (112, 104, 104), (40, 36, 38)
PLATE, PLATE_DARK = (92, 60, 44), (34, 25, 22)
DIRT = (110, 62, 36)
HIDE, HIDE_DARK = (94, 86, 84), (44, 38, 38)  # the head's plates
BONE, BONE_DARK = (200, 162, 142), (128, 84, 68)
GUM = (150, 84, 66)
LAVA, LAVA_EDGE = (246, 84, 26), (118, 22, 10)

LAVA_GLOW = [1.0, 0.0685, 0.0024]
LAVA_STRENGTH = 2.5  # the .glb's own emission (--creature-glow=old); else creature_models.gd PAINT_GLOW
DIM_GLOW = [0.211, 0.0127, 0.0015]


# --- Pictures ------------------------------------------------------------------------------------------------------------

def _noise(seed, x, y, cells):
    """Smooth noise of 0..1 over `x`, `y` (arrays, about 0..1), `cells` bumps across (a number or a pair)."""
    cx, cy = (cells, cells) if not isinstance(cells, tuple) else cells
    grid = np.random.default_rng(seed).random((int(cy) + 6, int(cx) + 6))
    gx, gy = x * cx + 2.0, y * cy + 2.0
    ix = np.clip(np.floor(gx).astype(int), 0, grid.shape[1] - 2)
    iy = np.clip(np.floor(gy).astype(int), 0, grid.shape[0] - 2)
    fx, fy = np.clip(gx - ix, 0, 1), np.clip(gy - iy, 0, 1)
    fx, fy = fx * fx * (3 - 2 * fx), fy * fy * (3 - 2 * fy)
    top = grid[iy, ix] * (1 - fx) + grid[iy, ix + 1] * fx
    low = grid[iy + 1, ix] * (1 - fx) + grid[iy + 1, ix + 1] * fx
    return top * (1 - fy) + low * fy


def _smooth(a, b, v):
    t = np.clip((v - a) / (b - a), 0.0, 1.0)
    return t * t * (3 - 2 * t)


def _cracks(seed, x, y, cells, width, far=1):
    """1 in long cracks that wander and stop, 0 beside them: where drawn-out noise passes its middle, in patches.
    `y` runs from 0 to `far` (_broken's too), the bumps as big as ever."""
    line = np.zeros_like(x)
    for k, (lean, share) in enumerate(((.55, 1.0), (-.8, .8))):
        a, b = (x + lean * y + far) / (1 + 2 * far), (y - lean * x * .4 + 1.0) / (2 + far)
        n = _noise(seed + k * 3, a, b, (cells * 7 / 3 * (1 + 2 * far), cells * 2 / 3 * (2 + far))) + \
            (_noise(seed + 1 + k * 3, x, y / far, (cells * 6, cells * 6 * far)) - .5) * .22
        there = _smooth(.50, .66, _noise(seed + 2 + k * 3, x, y / far, (cells * 1.3, cells * 1.3 * far)))
        line = np.maximum(line, (1 - _smooth(width * .25, width, np.abs(n - .5) * 2)) * there * share)
    return line


def _broken(seed, x, y, cells, far=1):
    """Broken stone, -.5 to .5: sharp ridges over hollows, coarse and fine, leaning with the break."""
    out = np.zeros_like(x)
    wx = x + (_noise(seed + 90, x, y / far, (6, 6 * far)) - .5) * .12
    wy = y + (_noise(seed + 91, x, y / far, (6, 6 * far)) - .5) * .12
    wide = 1 + .6 * far
    for k, share in enumerate((.5, .3, .2)):
        n = _noise(seed + k, (wx + wy * .6) / wide, wy / far, (cells * wide * 2.1 ** k, cells * .8 * far * 2.1 ** k))
        out += share * (1 - np.abs(2 * n - 1)) ** 1.6
    return out - .5


def _mix(a, b, k):
    k = np.clip(k, 0, 1)[..., None]
    return np.asarray(a, float) * (1 - k) + np.asarray(b, float) * k


def _paint_slab(u, t, seed, light, dark):
    """A slab from its front (u 0) to its rear edge (1), from its west lower edge (t 0) over the crest to its east one (1):
    fine streaks across the body, worn grey above, flaked off and near black at the lower rear."""
    grit = _noise(seed + 1, u, t, (70, 140)) - .5
    cloud = _noise(seed + 2, u, t, (5, 10)) - .5
    warp = u + (_noise(seed + 3, u, t, (4, 8)) - .5) * .07
    streak = (_noise(seed + 4, warp, t, (44, 8)) - .5) * .7 + (_noise(seed + 5, warp, t, (104, 16)) - .5) * .5
    low = np.abs(t * 2 - 1) + .30 * (u - .5) + cloud * .24 + (_noise(seed + 6, warp, t, (16, 18)) - .5) * .26
    broken = _smooth(.46, .72, low)
    stone = _broken(seed + 7, u, t * 2, 7, 2)
    crack = np.maximum(_cracks(seed + 20, u, t * 2, 3, .05, 2) * .6, _cracks(seed + 30, u, t * 2, 5, .10, 2) * broken * .55)
    rim = _smooth(.955, .99, u) * (1 - broken * .7) * .20  # the rear edge, worn pale
    shade = 1 + streak * (.40 - .20 * broken) + grit * .14 + cloud * .14 + rim + stone * (.12 + .95 * broken)
    colour = _mix(light, dark, broken * (.90 - stone * .30)) * shade[..., None]
    colour = _mix(colour, np.broadcast_to(np.asarray((20., 16., 16.)), colour.shape), crack * .75)
    height = streak * 20 + grit * 14 + stone * (10 + 80 * broken) - crack * 50
    return colour, 1 - crack * .5 - broken * (.10 - stone * .25), .90 + grit * .06, height


def _paint_plate(u, t, seed, light, dark):
    """A broken plate: brown stone flaked in layers, dark in its cracks and along its rim, redder at its upper edge."""
    grit = _noise(seed + 1, u, t, 64) - .5
    cloud = _noise(seed + 2, u, t, 4) - .5
    stone = _broken(seed + 3, u, t, 4)
    crack = _cracks(seed + 20, u, t, 2.5, .08)
    side = np.minimum(np.minimum(u, 1 - u), np.minimum(t, 1 - t)) + (_noise(seed + 5, u, t, 11) - .5) * .12
    rim = 1 - _smooth(.0, .15, side)
    colour = _mix(light, dark, np.clip(rim * .7 - stone * .9 - cloud * .5 + .16, 0, 1))
    colour = colour * (1 + grit * .34 + cloud * .2)[..., None]
    colour = colour + (_smooth(.34, .0, t) * .5)[..., None] * np.asarray((24, 0, -4))
    colour = _mix(colour, np.broadcast_to(np.asarray((20., 13., 11.)), colour.shape), crack * .7)
    return colour, 1 - np.clip(rim * .35 + crack * .45 - stone * .3, 0, .8), .92 + grit * .05, grit * 18 + stone * 80 - crack * 44 - rim * 24


def _paint_dirt(u, t, seed, light, dark):
    lump = _noise(seed + 1, u, t, 14) - .5
    grit = _noise(seed + 2, u, t, 60) - .5
    cloud = _noise(seed + 3, u, t, 4) - .5
    colour = _mix(light, dark, np.clip(.30 - lump * .8 - cloud * .12, 0, 1)) * (1 + grit * .45)[..., None]
    return colour, 1 - np.clip(-lump, 0, 1) * .6, np.full_like(u, .96), lump * 60 + grit * 34


def _paint_bone(u, t, seed, light, dark):
    """A tooth from its tip (t 0) to its root (1): lengthwise grain, darker towards the root."""
    grain = _noise(seed + 1, u, t, (26, 3)) - .5
    grit = _noise(seed + 2, u, t, 40) - .5
    root = _smooth(.45, 1.0, t + grain * .25)
    colour = _mix(light, dark, root * .85) * (1 + grain * .35 + grit * .12)[..., None]
    return colour, 1 - root * .35, .62 + root * .2 + grit * .06, grain * 34 + grit * 8


def _paint_lava(u, t, seed, light, dark):
    """A seam: brightest along its middle, broken up along its length."""
    across = np.abs(t - .5) * 2 + (_noise(seed + 1, u, t, (18, 3)) - .5) * .5
    along = _noise(seed + 2, u, t * 0, (9, 1))
    heat = np.clip(1.05 - across * .9, 0, 1) * (.45 + .75 * along)
    return _mix(dark, light, np.clip(heat, 0, 1)), np.ones_like(u), np.full_like(u, .7), heat * 20


# Swatch -> (painter, seed, light, dark, place or None). A slab's picture lies over eight swatches, SHEET along and across.
SHEET = (2, 4)
OWN = {}
for _name, _seed, _light, _dark in (("demolisher_slab", 127, SLAB, SLAB_DARK), ("demolisher_hide", 103, HIDE, HIDE_DARK)):
    for _qt in range(SHEET[1]):
        for _qu in range(SHEET[0]):
            OWN["%s_%d%d" % (_name, _qu, _qt)] = (_paint_slab, _seed, _light, _dark, (_qu, _qt))
OWN.update({
    "demolisher_plate_0": (_paint_plate, 201, PLATE, PLATE_DARK, None),
    "demolisher_plate_1": (_paint_plate, 223, tuple(c * .9 for c in PLATE), PLATE_DARK, None),
    "demolisher_plate_2": (_paint_plate, 247, tuple(c * 1.1 for c in PLATE), PLATE_DARK, None),
    "demolisher_dirt": (_paint_dirt, 301, DIRT, tuple(c * .45 for c in DIRT), None),
    "demolisher_break": (_paint_plate, 331, (54, 45, 42), (24, 19, 18), None),
    "demolisher_core": (_paint_dirt, 353, (32, 22, 20), (14, 10, 10), None),
    "demolisher_bone": (_paint_bone, 401, BONE, BONE_DARK, None),
    "demolisher_gum": (_paint_dirt, 431, GUM, tuple(c * .5 for c in GUM), None),
    "lava_demolisher": (_paint_lava, 501, LAVA, LAVA_EDGE, None),
    "lava_demolisher_dim": (_paint_lava, 523, (96, 30, 16), (34, 16, 13), None),
})


def _swatch(name):
    """Colour, occlusion-roughness-metal and normal pictures of one of OWN, as finish.tile makes a finish's."""
    paint, seed, light, dark, place = OWN[name]
    n, pad = finish.N, finish.PAD
    line = (np.arange(n) - pad + .5) / (n - 2 * pad)
    u, t = np.meshgrid(line, line)
    if place:  # (the margin goes on into the neighbour: no line where two meet)
        u, t = (u + place[0]) / SHEET[0], (t + place[1]) / SHEET[1]
    colour, ao, rough, height = paint(u, t, seed, light, dark)
    col = Image.fromarray(np.clip(np.rint(colour), 0, 255).astype(np.uint8), "RGB")
    orm = np.stack([np.clip(ao, .15, 1), np.clip(np.broadcast_to(rough, u.shape), 0, 1), np.zeros_like(u)], -1)
    orm = Image.fromarray(np.rint(orm * 255).astype(np.uint8), "RGB")
    relief = Image.fromarray(np.clip(128 + height, 0, 255).astype(np.uint8), "L").filter(ImageFilter.GaussianBlur(.7))
    h = np.asarray(relief, float)
    du, dv = np.zeros_like(h), np.zeros_like(h)
    du[:, 1:-1] = (h[:, :-2] - h[:, 2:]) * .03
    dv[1:-1] = (h[2:] - h[:-2]) * .03
    k = 127 / np.sqrt(du * du + dv * dv + 1)
    normal = np.stack([128 + k * du, 128 + k * dv, 128 + k], -1)
    return col, orm, Image.fromarray(np.clip(np.rint(normal), 0, 255).astype(np.uint8), "RGB")


def register():
    """Adds these swatches to finish.py's for as long as this process runs (its own list and pictures stay as they are)."""
    if "demolisher_core" in finish.PALETTE:
        return
    for name in OWN:
        finish.PALETTE[name] = ("808080", 0, .9)
    finish.GLOW["lava_demolisher"] = LAVA_GLOW
    finish.GLOW["lava_demolisher_dim"] = DIM_GLOW
    theirs = finish.tile
    finish.tile = lambda name, spec: _swatch(name) if name in OWN else theirs(name, spec)


# --- Shapes --------------------------------------------------------------------------------------------------------------

def _f(p):
    return (p[0], -p[2], p[1])


def _unit(v):
    n = sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2])
    return (v[0] / n, v[1] / n, v[2] / n) if n > 1e-9 else (0.0, 1.0, 0.0)


def _cross(a, b):
    return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])


def _sub(a, b):
    return (a[0] - b[0], a[1] - b[1], a[2] - b[2])


def _add(a, b, k=1.0):
    return (a[0] + b[0] * k, a[1] + b[1] * k, a[2] + b[2] * k)


def _along(line, t):
    """The point `t` (0..1, by length) along a polyline."""
    steps = [sqrt(sum((q - p) ** 2 for p, q in zip(a, b))) for a, b in zip(line, line[1:])]
    left = min(max(t, 0.0), 1.0) * sum(steps)
    for a, b, s in zip(line, line[1:], steps):
        if left <= s or b is line[-1]:
            k = left / s if s > 1e-9 else 0.0
            return tuple(p + (q - p) * k for p, q in zip(a, b))
        left -= s
    return line[-1]


class Jag:
    """Repeatable roughness: a number for a place, between -1 and 1, the same for the same place and seed."""

    def __init__(self, seed):
        self.table = np.random.default_rng(seed).random(4096) * 2 - 1

    def __call__(self, *key):
        k = 0
        for v in key:
            k = (k * 131 + int(v) * 7 + 17) % 4096
        return float(self.table[k])


def _face(part, mat, pts, uvs, normals=None):
    """A triangle or quad (counter-clockwise from outside), flat or with `normals`; none where it has no area."""
    a, b, c = pts[0], pts[1], pts[2]
    n = _cross(_sub(b, a), _sub(c, a))
    if sum(v * v for v in n) < 1e-10:
        if len(pts) == 4:
            _face(part, mat, [pts[0], pts[2], pts[3]], [uvs[0], uvs[2], uvs[3]], normals and [normals[0], normals[2], normals[3]])
        return
    flat = _unit(n)
    part.face(mat, [_f(p) for p in pts], uv=uvs, normals=[_f(_unit(v)) for v in normals] if normals else [_f(flat)] * len(pts))


def _grid(part, rows, paint, smooth=True):
    """The skin over a grid of points, `rows[i][j]`. With i going down the east side and j going south, its outside is
    the outside. `paint(i, j)` gives a cell's swatch and the (u, v) of its corners: (i, j), (i+1, j), (i+1, j+1), (i, j+1)."""
    ni, nj = len(rows), len(rows[0])
    normals = None
    if smooth:
        normals = [[None] * nj for _ in range(ni)]
        for i in range(ni):
            for j in range(nj):
                di = _sub(rows[min(i + 1, ni - 1)][j], rows[max(i - 1, 0)][j])
                dj = _sub(rows[i][min(j + 1, nj - 1)], rows[i][max(j - 1, 0)])
                normals[i][j] = _unit(_cross(dj, di))
    for i in range(ni - 1):
        for j in range(nj - 1):
            at = [(i, j), (i, j + 1), (i + 1, j + 1), (i + 1, j)]
            mat, uv = paint(i, j)
            pts = [rows[a][b] for a, b in at]
            _face(part, mat, pts, [uv[0], uv[3], uv[2], uv[1]], [normals[a][b] for a, b in at] if smooth else None)


def _slab_paint(name, ni, nj):
    """Cells of a slab's grid (i from its west lower edge over the crest to its east one, j from the front back) on the
    swatches of its picture."""
    along, across = SHEET

    def paint(i, j):
        qt, qu = int((i + .5) / (ni - 1) * across), int((j + .5) / (nj - 1) * along)

        def uv(a, b):
            return (b / (nj - 1) * along - qu, 1 - (a / (ni - 1) * across - qt))
        return "%s_%d%d" % (name, qu, qt), [uv(i, j), uv(i + 1, j), uv(i + 1, j + 1), uv(i, j + 1)]
    return paint


def _place_side(side, place):
    """Mirrors for the west side (side -1), then lays the point where `place` wants it."""
    def put(p):
        p = (p[0] * side, p[1], p[2])
        return place(p) if place else p
    return put


def _skin(part, rows, paint, side, smooth=True):
    """_grid with its rows laid so that the outside stays outside on the mirrored side."""
    if side > 0:
        _grid(part, rows, paint, smooth)
        return
    last = len(rows[0]) - 1

    def turned(i, j):
        mat, uv = paint(i, last - 1 - j)
        return mat, [uv[3], uv[2], uv[1], uv[0]]
    _grid(part, [row[::-1] for row in rows], turned, smooth)


def _swept(t):
    """How far back an edge lies on the arc, 1 near the crest and 0 at the lower edge; rounded at the crest, so that both
    sides meet without a corner."""
    return max(0.0, 1 - sqrt(t * t + .015)) ** 1.25


def slab(part, seed, arc, front, rear, lean=1.1, rise=(.90, 1.0), thick=.25, cells=(24, 8), base=1.5, jag=1.0,
         name="demolisher_slab", place=None):
    """One of the body's stone slabs, over the back from side to side in one piece, as Factorio's are: streaked and arched,
    its rear edge torn, near black where its lower corners broke off.

    part   forge.Part it is added to (register() first: _swatch pictures)
    arc    [(x, h), ...] from the crest (x 0) down to the lower edge, the east side, at the slab's full size
    front, rear   z of its front and rear edge at the lower edges; the crest lies about `lean` further back
    rise   its size at the front and at the rear: the rear edge stands over what comes behind it
    cells  its grid across and along; `jag`: how torn (0 none); `base`: the height it swells from
    place  (x, h, z) -> (x, h, z), to lay it somewhere else
    """
    register()
    rough = Jag(seed)
    put = _place_side(1, place)
    # (The picture's swatches meet on lines of the grid.)
    ni, nj = cells[0] // SHEET[1] * SHEET[1] + 1, cells[1] // SHEET[0] * SHEET[0] + 1

    def at(i, j, deep=0.0):
        t, u = abs(i / (ni - 1) * 2 - 1), j / (nj - 1)
        side = 1 if i * 2 >= ni - 1 else -1
        low = max(0.0, (t - .55) / .45)
        x, h = _along(arc, t)
        size = rise[0] + (rise[1] - rise[0]) * u + .022 * sin(pi * u) - .02 * u ** 6
        z = front + (rear - front) * u + lean * _swept(t)
        # The slab's middle line leaves the arc along its own outward direction.
        a, b = _along(arc, max(t - .04, 0)), _along(arc, min(t + .04, 1))
        nx, nh = -(b[1] - a[1]), b[0] - a[0]
        n = sqrt(nx * nx + nh * nh) or 1.0
        nx, nh = nx / n, nh / n
        bump = (.018 + .075 * low) * rough(i, j) * jag * (0 if 0 < j < nj - 1 and t < .3 else 1)
        if j == nj - 1:  # the torn rear edge, a bite out of it here and there
            z += jag * ((.10 + .16 * low) * rough(i, 91) - (.34 * low if rough(i, 92) > .35 else 0))
        if i in (0, ni - 1):  # the broken lower edges
            x += jag * .05 * rough(i, j, 93)
            h += jag * .13 * rough(i, j, 94)
        x, h = x * size + nx * (bump - deep), base + (h - base) * size + nh * (bump - deep)
        return (x * side, h, z)

    top = [[put(at(i, j)) for j in range(nj)] for i in range(ni)]
    _grid(part, top, _slab_paint(name, ni, nj))
    # Its thickness, seen at the rear and lower edges, and a hand's breadth of its underside.
    rear_rows = [[put(at(i, nj - 1)), put(_add(at(i, nj - 1, thick), (0, 0, -.06)))] for i in range(ni)]
    half = (ni - 1) // 2

    def torn(i, _j):  # (the picture once over each side)
        a = i % half / half
        return "demolisher_break", [(a, 1), (a + 1 / half, 1), (a + 1 / half, .55), (a, .55)]
    _grid(part, rear_rows, torn, False)
    for side, i in ((1, ni - 1), (-1, 0)):
        low_rows = [[put(at(i, j)), put(at(i, j, thick))] for j in range(nj - 1, -1, -1)]
        _skin(part, low_rows, lambda k, _j: ("demolisher_break", [(k / nj, .45), ((k + 1) / nj, .45), ((k + 1) / nj, .05), (k / nj, .05)]), side, False)


def plate(part, seed, line, front, rear, side=1, lean=.2, rise=(1.0, 1.0), thick=.16, cells=(3, 3), mat="demolisher_plate_0", place=None):
    """A broken plate of the lower rows: `line` [(x, h), ...] from its upper to its lower edge."""
    register()
    rough = Jag(seed)
    put = _place_side(side, place)
    ni, nj = cells[0] + 1, cells[1] + 1

    def at(i, j, deep=0.0):
        t, u = i / (ni - 1), j / (nj - 1)
        x, h = _along(line, t)
        size = rise[0] + (rise[1] - rise[0]) * u
        rim = i in (0, ni - 1) or j in (0, nj - 1)
        corner = i in (0, ni - 1) and j in (0, nj - 1)
        z = front + (rear - front) * u + lean * (1 - t) + (.09 * rough(i, j, 5) if rim else 0) + (.10 if corner and j == 0 else -.10 if corner else 0)
        h += .07 * rough(i, j, 6) if rim else 0
        return ((x + (.05 * rough(i, j, 7) if not rim else -.05) - deep) * size, h, z)

    _skin(part, [[put(at(i, j)) for j in range(nj)] for i in range(ni)],
          lambda i, j: (mat, [(j / (nj - 1), 1 - i / (ni - 1)), (j / (nj - 1), 1 - (i + 1) / (ni - 1)),
                              ((j + 1) / (nj - 1), 1 - (i + 1) / (ni - 1)), ((j + 1) / (nj - 1), 1 - i / (ni - 1))]), side, False)
    # Its rim, back into the dark.
    ring = [(i, 0) for i in range(ni)] + [(ni - 1, j) for j in range(1, nj)] + [(i, nj - 1) for i in range(ni - 2, -1, -1)] + \
        [(0, j) for j in range(nj - 2, 0, -1)]
    ring.append(ring[0])
    n = len(ring) - 1
    _skin(part, [[put(at(i, j, thick)), put(at(i, j))] for i, j in ring],
          lambda i, _j: (mat, [(i / n, .0), ((i + 1) / n, .0), ((i + 1) / n, .08), (i / n, .08)]), side, False)


def _shell(part, line, zs, mat="demolisher_core", lean=0.0, sizes=None):
    """The dark body under the slabs: `line` [(x, h), ...] from the crest to the ground, both sides, over the places `zs`."""
    both = [(-x, h) for x, h in line[::-1]] + [(x, h) for x, h in (line[1:] if line[0][0] < 1e-6 else line)]
    crest, foot = max(h for _, h in line), min(h for _, h in line)
    rows = []
    for x, h in both:
        up = (h - foot) / (crest - foot)
        rows.append([(x * (sizes[k] if sizes else 1), foot + (h - foot) * (sizes[k] if sizes else 1), z + lean * up) for k, z in enumerate(zs)])
    n, m = len(rows) - 1, len(zs) - 1
    _grid(part, rows, lambda i, j: (mat, [(j / m, 1 - i / n), (j / m, 1 - (i + 1) / n), ((j + 1) / m, 1 - (i + 1) / n), ((j + 1) / m, 1 - i / n)]))


def _seam(part, seed, points, side, wide=(.04, .08), mat="lava_demolisher", facing=(1.0, .35, 0.0)):
    """A length of lava in a groove: a wedge along `points` [(x, h, z), ...], thin at its ends, broken in its width."""
    rough = Jag(seed)
    put = _place_side(side, None)
    n = len(points) - 1
    face = _unit(facing)
    rows = []
    for k, p in enumerate(points):
        ahead = _unit(_sub(points[min(k + 1, n)], points[max(k - 1, 0)]))
        across = _unit(_cross(ahead, face))
        w = (wide[0] + (wide[1] - wide[0]) * (.5 + .5 * rough(k, 3))) * (.25 if k in (0, n) else 1) / 2
        rows.append([put(_add(p, across, -w)), put(_add(p, face, -.05)), put(_add(p, across, w))])
    paint = lambda i, j: (mat, [(i / n, j * .5), ((i + 1) / n, j * .5), ((i + 1) / n, j * .5 + .5), (i / n, j * .5 + .5)])  # noqa: E731
    _skin(part, rows, paint, side, False)


def _skirt(part, seed, side, line, zs, bulge=.10, sizes=None, mat="demolisher_dirt"):
    """The dirt along the ground: a lumpy strip from the lowest plates into the earth."""
    rough = Jag(seed)
    put = _place_side(side, None)
    rows = []
    for i, (x, h) in enumerate(line):
        row = []
        for j, z in enumerate(zs):
            s = sizes[j] if sizes else 1.0
            last = i == len(line) - 1
            row.append(put((x * s + (0 if last else bulge * rough(i, j)), h + (0 if last else .09 * rough(i, j, 2)), z + .08 * rough(i, j, 3))))
        rows.append(row)
    n = len(line) - 1

    def paint(i, j):  # (two steps along to a picture, which is about square)
        u = j % 2 / 2
        return mat, [(u, 1 - i / n * .8), (u, 1 - (i + 1) / n * .8), (u + .5, 1 - (i + 1) / n * .8), (u + .5, 1 - i / n * .8)]
    _skin(part, rows, paint, side, False)


def _rock(part, seed, at, size, mat="demolisher_break", turn=0.0):
    """A chip of stone: eight corners pulled about, narrower outwards; `turn` radians round the body's axis."""
    rough = Jag(seed)
    c = {}
    for k in range(8):
        s = (1 if k & 1 else -1, 1 if k & 2 else -1, 1 if k & 4 else -1)
        x, h, z = (e * d * (.38 + .12 * rough(k, a)) for a, (e, d) in enumerate(zip(s, size)))
        if turn and s[0] > 0:
            h, z = h * .62, z * .62
        c[k] = (at[0] + x * cos(turn) - h * sin(turn), at[1] + x * sin(turn) + h * cos(turn), at[2] + z)
    for quad in ((0, 4, 6, 2), (1, 3, 7, 5), (0, 1, 5, 4), (2, 6, 7, 3), (0, 2, 3, 1), (4, 5, 7, 6)):
        _face(part, mat, [c[k] for k in quad], [(.1, .1), (.4, .1), (.4, .4), (.1, .4)])


# --- The three parts -----------------------------------------------------------------------------------------------------

# A slab's line down the east side, crest to lower edge, and the rows of plates and the dirt below it.
ARC = [(0.0, 5.65), (.80, 5.62), (1.55, 5.50), (2.25, 5.20), (2.82, 4.76), (3.26, 4.20), (3.54, 3.56)]
UPPER = [(3.66, 3.36), (3.98, 2.76), (4.18, 2.12)]
LOWER = [(4.24, 1.96), (4.37, 1.32), (4.40, .66)]
GROUND = [(4.34, .74), (4.42, .30), (4.36, -.02), (4.20, SKIRT)]
CORE = [(0.0, 5.05), (1.5, 4.92), (2.6, 4.30), (3.25, 3.30), (3.70, 2.2), (3.95, 1.0), (3.95, SKIRT)]


def segment():
    register()
    model = forge.Model("demolisher-segment", bake_ao=True)
    p = model.body
    slab(p, 11, ARC, -2.72, .92, cells=(24, 8))
    slab(p, 21, ARC, .55, 2.72, rise=(.855, .835), cells=(12, 4), jag=.6)
    for k, side in enumerate((1, -1)):
        # (Front two outside, the third back where the next part's cover it.)
        for c, (a, b, r) in enumerate(((-3.22, -1.24, (.925, .965)), (-1.14, .84, (.965, 1.0)), (.94, 3.20, (.90, .88)))):
            fine = (3, 4) if c < 2 else (2, 2)
            plate(p, 31 + k * 10 + c, UPPER, a, b, side, .22, r, cells=fine, mat="demolisher_plate_%d" % ((c + k) % 3))
            plate(p, 51 + k * 10 + c, LOWER, a - .16, b - .16, side, .10, r, cells=fine, mat="demolisher_plate_%d" % ((c + k + 1) % 3))
        zs = [-3.36, -2.6, -1.9, -1.2, -.5, .2, .85, 1.6, 2.4, 3.2]
        _skirt(p, 71 + k, side, GROUND, zs, sizes=[.93, .94, .955, .97, .985, 1.0, 1.0, .92, .91, .90])
        # The seam under the slab: four lengths, and one between the rows of plates.
        for c, (a, b) in enumerate(((-2.45, -1.75), (-1.55, -.95), (-.70, .05), (.20, .72))):
            pts = [(3.50 * (.925 + .026 * (z + 2.45)) + .06, 3.46 + .03 * Jag(81 + k)(c, i), z) for i, z in ((i, a + (b - a) * i / 3) for i in range(4))]
            _seam(p, 83 + k * 5 + c, pts, side)
        _seam(p, 97 + k, [(4.17 * .985, 2.03 + .03 * (i % 2), -.95 + .42 * i) for i in range(4)], side, (.03, .05))
        # Chips where the slab broke off.
        for c in range(4):
            z = -2.0 + .85 * c + .2 * k
            _rock(p, 111 + k * 7 + c, ((3.60 * (.93 + .02 * c)) * side, 3.36, z), (.30, .26, .30))
    _shell(p, CORE, [-3.0, -1.2, .8, 3.0], lean=.8, sizes=[.93, .965, .93, .90])
    return model


def _tooth(part, seed, root, tip, side_way, thick, bend, rings=5, sides=6):
    """A pale fang from `root` to `tip`, bent by `bend` tiles towards `side_way` (a direction) in its middle."""
    ahead = _unit(_sub(tip, root))
    u = _unit(_cross(ahead, side_way))
    v = _cross(u, ahead)
    rough = Jag(seed)
    rows = [[] for _ in range(sides + 1)]
    for k in range(rings + 1):
        s = k / rings
        mid = _add(tuple(a + (b - a) * s for a, b in zip(root, tip)), _unit(side_way), bend * 4 * s * (1 - s))
        r = thick * (1 - s ** 1.6) * (1 + .10 * rough(k, 1)) + .015
        for i in range(sides + 1):
            a = -tau * (i % sides) / sides
            rows[i].append(_add(_add(mid, u, cos(a) * r), v, sin(a) * r * .8))
    _grid(part, rows, lambda i, j: ("demolisher_bone", [(i / sides, j / rings), ((i + 1) / sides, j / rings),
                                                        ((i + 1) / sides, (j + 1) / rings), (i / sides, (j + 1) / rings)]))


HEAD_ARC = [(0.0, 4.95), (.75, 4.91), (1.40, 4.76), (2.02, 4.42), (2.55, 3.92), (2.95, 3.30), (3.18, 2.62)]
BROW = [(0.0, 4.32), (.98, 4.26), (1.58, 4.08), (2.10, 3.68), (2.45, 3.14), (2.60, 2.56)]
MOUTH = (0.0, 2.02, -2.55)  # its middle, where the teeth stand
MOUTH_SIZE = (2.02, 1.62)


def head():
    register()
    model = forge.Model("demolisher-head", bake_ao=True)
    p = model.body
    _shell(p, [(0.0, 4.55), (1.3, 4.38), (2.25, 3.80), (2.80, 2.95), (3.10, 1.9), (3.25, .9), (3.20, SKIRT)],
           [-2.35, -1.5, -.4, 1.0, 2.4, 3.5], lean=.35, sizes=[.70, .84, .96, 1.0, .95, .80])
    # Three plates: the brow, the shoulder, and the saddle behind that goes under the first segment.
    slab(p, 211, BROW, -2.90, -1.35, lean=.55, rise=(.85, 1.05), thick=.30, cells=(24, 10), jag=.45, name="demolisher_hide")
    slab(p, 221, HEAD_ARC, -2.05, .10, lean=.90, rise=(.74, .985), thick=.30, cells=(28, 10), jag=.9, name="demolisher_hide")
    saddle = [(-x, h) for x, h in HEAD_ARC[:0:-1]] + HEAD_ARC
    rough = Jag(231)
    rows = []
    for i in range(25):
        x, h = _along(saddle, i / 24)
        up = max(0.0, (h - 2.6) / 2.35)
        row = []
        for j in range(9):
            u = j / 8
            size = .915 + .15 * u - .05 * max(0.0, u - .8) * 5
            row.append((x * size * (1.0 + .10 * min(1.0, u * 2)) + .03 * rough(i, j), 1.5 + (h - 1.5) * size + .03 * rough(j, i),
                        -.35 + 2.95 * u + 1.05 * up + (.14 * rough(i, 77) if j == 8 else 0)))
        rows.append(row)
    _grid(p, rows, _slab_paint("demolisher_hide", 25, 9))
    # Cheeks: brown plates below, two rows, as on the body.
    for k, side in enumerate((1, -1)):
        for c, (a, b, r) in enumerate(((-2.05, -.95, .86), (-.86, .45, .95), (.55, 2.20, 1.0))):
            plate(p, 241 + k * 10 + c, [(3.20, 2.52), (3.55, 1.98), (3.72, 1.42)], a, b, side, .18, (r - .02, r + .03), cells=(3, 3),
                  mat="demolisher_plate_%d" % ((c + k) % 2))  # (two of the three: a model has room for sixteen swatches)
            plate(p, 261 + k * 10 + c, [(3.76, 1.30), (3.86, .82), (3.86, .30)], a, b + .1, side, .08, (r - .02, r + .03), cells=(3, 3),
                  mat="demolisher_plate_%d" % ((c + k + 1) % 2))
        _skirt(p, 281 + k, side, [(3.78, .42), (3.86, .14), (3.80, -.06), (3.62, SKIRT)], [-2.1, -1.5, -.9, -.3, .4, 1.1, 1.8, 2.6, 3.3],
               sizes=[.80, .86, .92, .95, .98, 1.02, 1.0, .92, .80])
        # Lava at the rear edges of brow and shoulder, and under them.
        for c, (line, z0, lean, size) in enumerate(((BROW, -1.18, .55, 1.0), (HEAD_ARC, .22, .90, .95))):
            for s, (a, b) in enumerate(((.22, .52), (.60, .95))):
                pts = []
                for i in range(5):
                    t = a + (b - a) * i / 4
                    x, h = _along(line, t)
                    pts.append((x * size - .06, 1.5 + (h - 1.5) * size - .08, z0 + lean * _swept(t)))
                _seam(p, 291 + k * 9 + c * 3 + s, pts, side, (.05, .08), facing=(.6, .6, .5))
        _seam(p, 321 + k, [(3.14 * (.90 + .03 * i), 2.56, -1.55 + .42 * i) for i in range(5)], side, (.04, .08))
    # The mouth: gum, a dark throat, seven teeth above and seven below, the outer ones long, and cheek teeth behind them.
    cx, ch, cz = MOUTH
    around, tube = 20, 6
    rows = []
    for i in range(around + 1):
        a = tau * (i % around) / around
        rows.append([])
        for j in range(tube + 1):
            b = tau * (j % tube) / tube
            r = .34 + .05 * rough(i % around, j % tube, 4)
            rows[-1].append((cx + cos(a) * (MOUTH_SIZE[0] + cos(b) * r), ch + sin(a) * (MOUTH_SIZE[1] + cos(b) * r), cz + .15 + sin(b) * r * 1.5))
    _grid(p, rows, lambda i, j: ("demolisher_gum", [(i % 5 / 5, j / tube), ((i % 5 + 1) / 5, j / tube), ((i % 5 + 1) / 5, (j + 1) / tube), (i % 5 / 5, (j + 1) / tube)]))
    rows = [[(cx + cos(tau * (i % around) / around) * MOUTH_SIZE[0] * s, ch + sin(tau * (i % around) / around) * MOUTH_SIZE[1] * s, cz + d)
             for s, d in ((.95, .25), (.62, 1.1), (.05, 1.9))] for i in range(around + 1)]
    _grid(p, rows, lambda i, j: ("demolisher_core", [(0, 0), (1, 0), (1, 1), (0, 1)]))
    for k in range(14):
        a = tau * (k + .5) / 14
        long = 1.0 + .55 * abs(sin(a)) ** 2 * (1 if sin(a) < 0 or k % 2 else .75)
        root = (cx + cos(a) * MOUTH_SIZE[0], ch + sin(a) * MOUTH_SIZE[1], cz - .05)
        reach = min(.98 * long, 1.50)
        tip = (cx + cos(a) * MOUTH_SIZE[0] * (1.02 - .30 * abs(sin(a))), ch + sin(a) * MOUTH_SIZE[1] * .74, cz - reach)
        _tooth(p, 331 + k, root, tip, (cos(a), sin(a), 0.0), .27 + .07 * abs(sin(a)), .20 + .10 * abs(sin(a)))
        b = a + tau / 28
        above = max(0.0, sin(b))  # (those above stand before the brow, not up through it)
        out = (cx + cos(b) * (MOUTH_SIZE[0] + .22), ch + sin(b) * (MOUTH_SIZE[1] + .20 - .16 * above), cz + .16 - .38 * above)
        _rock(p, 361 + k, out, (.52, .86, .80), "demolisher_bone", b)
    return model


def tail():
    register()
    model = forge.Model("demolisher-tail", bake_ao=True)
    p = model.body
    arc = [(x * .90, 1.0 + (h - 1.0) * .84) for x, h in ARC]
    slab(p, 411, arc, -2.10, .70, lean=.95, rise=(.90, 1.0), cells=(16, 6), base=1.0)
    for k, side in enumerate((1, -1)):
        for c, (a, b, r) in enumerate(((-2.45, -.95, .93), (-.85, .75, .98))):
            plate(p, 421 + k * 5 + c, [(3.42, 2.72), (3.86, 1.62), (4.00, .52)], a, b, side, .25, (r - .02, r + .02), cells=(3, 2),
                  mat="demolisher_plate_%d" % ((c + k) % 3))
        for c, (a, b) in enumerate(((-1.95, -1.05), (-.75, .35))):
            _seam(p, 431 + k * 5 + c, [(3.28 + .05 * i, 2.86, a + (b - a) * i / 3) for i in range(4)], side)
    # The lump behind: rough rock that sinks into the ground, with crust over cooling cracks.
    rough = Jag(441)
    zs = [-2.4, -.6, .75, 1.7, 2.7, 3.7, 4.7, 5.5, 6.12]
    wide = [3.30, 3.62, 3.74, 3.62, 3.32, 2.92, 2.35, 1.55, .55]
    high = [3.30, 4.05, 4.62, 4.55, 4.05, 3.25, 2.25, 1.25, .30]
    n = 15
    rows = []
    for i in range(n + 1):
        a = pi * i / n
        row = []
        for j, z in enumerate(zs):
            bump = 1 + (.075 * rough(i, j) if 0 < i < n else 0)
            h = SKIRT + (high[j] - SKIRT) * sin(a) ** .8 * bump
            row.append((-cos(a) * wide[j] * bump, h, z + .20 * rough(j, i) * (0 < i < n and 0 < j < len(zs) - 1)))
        rows.append(row)

    def bark(i, j):  # one picture over three cells round and two along, the lowest ones earth
        u, v, k = j % 2 / 2, i % 3 / 3, i // 3 * 5 + j // 2 * 7
        return "demolisher_plate_%d" % (k % 3) if 3 <= i < n - 3 else "demolisher_dirt", \
            [(u, 1 - v), (u, 2 / 3 - v), (u + .5, 2 / 3 - v), (u + .5, 1 - v)]
    _grid(p, rows, bark)

    def on_lump(i, j, up):
        a, b = rows[i][j], (0.0, .8, rows[i][j][2])
        return _add(a, _unit(_sub(a, b)), up)
    for c, (i, j0, mat) in enumerate(((5, 3, "lava_demolisher_dim"), (10, 2, "lava_demolisher_dim"), (7, 4, "lava_demolisher_dim"), (12, 4, "lava_demolisher_dim"))):
        pts = [on_lump(i, j, .06) for j in range(j0, j0 + 3)]
        out = _unit(_sub(pts[1], (0.0, .8, pts[1][2])))
        _seam(p, 451 + c, pts, 1, (.07, .12), mat, facing=out)
    for side in (1, -1):
        _skirt(p, 461 + side, side, [(3.92, .62), (4.02, .22), (3.80, SKIRT)], [-2.60, -1.7, -.8, .1, 1.0, 1.9, 2.7], sizes=[.90, .96, 1.0, 1.0, .98, .93, .84])
    return model


PARTS = {"demolisher-head": head, "demolisher-segment": segment, "demolisher-tail": tail}


# --- Writing and checking ------------------------------------------------------------------------------------------------

def save(model, path):
    """forge's .glb with this model's materials named and the lava's own strength."""
    indices = {int(finish.GRID * u) + finish.GRID * int(finish.GRID * v) for part in model.parts
               for vertices, _ in part.groups.values() for _, _, (u, v) in vertices}
    glb = forge.GLB(tuple(sorted(indices)))
    for part in model.parts:
        glb.part(part, None, 0, model.bake_ao and part is model.body)
    for mat in glb.doc["materials"]:
        if mat["name"] == "alloy":
            mat["name"] = "rock_demolisher"
        elif mat["name"] == "lava_demolisher":
            mat["extensions"] = {"KHR_materials_emissive_strength": {"emissiveStrength": LAVA_STRENGTH}}
            glb.doc["extensionsUsed"] = ["KHR_materials_emissive_strength"]
    glb.save(Path(path))


def measure(path):
    """{"tris", "low", "high", "materials": {name: triangles}} of a .glb."""
    raw = Path(path).read_bytes()
    size = struct.unpack("<I", raw[12:16])[0]
    doc = json.loads(raw[20:20 + size])
    out = {"tris": 0, "low": [1e9] * 3, "high": [-1e9] * 3, "materials": {}}
    for mesh in doc["meshes"]:
        for prim in mesh["primitives"]:
            at = doc["accessors"][prim["attributes"]["POSITION"]]
            out["low"] = [min(a, b) for a, b in zip(out["low"], at["min"])]
            out["high"] = [max(a, b) for a, b in zip(out["high"], at["max"])]
            tris = doc["accessors"][prim["indices"]]["count"] // 3
            name = doc["materials"][prim["material"]]["name"]
            out["materials"][name] = out["materials"].get(name, 0) + tris
            out["tris"] += tris
    return out


def problems(name, got):
    """What is wrong with a measured model: its box, its triangles, its materials."""
    out = []
    low, high = BOXES[name]
    for axis in range(3):
        slack = .05 * (high[axis] - low[axis])
        if axis != 1 and abs(got["low"][axis] - low[axis]) > slack:
            out.append("%s starts at %.2f on axis %d, not %.2f" % (name, got["low"][axis], axis, low[axis]))
        if abs(got["high"][axis] - high[axis]) > slack:
            out.append("%s ends at %.2f on axis %d, not %.2f" % (name, got["high"][axis], axis, high[axis]))
    if abs(got["low"][1] - SKIRT) > .06:
        out.append("%s goes %.2f into the ground, not %.2f" % (name, got["low"][1], SKIRT))
    if got["tris"] > BUDGETS[name]:
        out.append("%s has %d triangles, more than %d" % (name, got["tris"], BUDGETS[name]))
    if "lava_demolisher" not in got["materials"] or "rock_demolisher" not in got["materials"]:
        out.append("%s lacks a material: %s" % (name, sorted(got["materials"])))
    return out


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, default=OUT, help="where the three .glb go")
    parser.add_argument("--check", action="store_true", help="only measure the files there")
    args = parser.parse_args(argv)
    wrong = []
    for name, build in PARTS.items():
        path = args.out / (name + ".glb")
        if not args.check:
            args.out.mkdir(parents=True, exist_ok=True)
            save(build(), path)
        got = measure(path)
        wrong += problems(name, got)
        print("%-20s %5d triangles %s, x %.2f..%.2f h %.2f..%.2f z %.2f..%.2f, %d KB" % (
            name, got["tris"], got["materials"], got["low"][0], got["high"][0], got["low"][1], got["high"][1],
            got["low"][2], got["high"][2], path.stat().st_size // 1024))
    for line in wrong:
        print("WRONG:", line)
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.exit(main())
