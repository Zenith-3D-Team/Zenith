#!/usr/bin/env python3
"""Cozy's kit of parts: soft-edged shapes and small details (bolts, vents, lamps, handles, gears,
hoses, gauges) that every detailed Cozy model is put together from, and the writer of its .glb.

Everything is made here from numbers: no picture and no shape comes from another pack.

    k = Kit()
    k.slab(0, 0, 0, 2.6, 0.3, 2.6, "slate_dark", r=0.3)     # a rounded plinth standing on the ground
    with k.side("s", 0.0, 0.6, 1.2):                         # the wall facing south, 1.2 from the middle
        k.vent(0.6, 0.3)                                     # local x right, z down, y out of the wall
    save(path, [Node("body", k)])

How a part looks, without any picture:
- **Edges.** Shapes have small bevels with rounded shading, and the bevel is painted a touch lighter
  than the faces (`EDGE`), as a brush would pick it out, so edges still read from the game's camera.
- **Shade.** Each part is a little darker at its foot (`FOOT`), and corners are darkened by the same
  baked occlusion Zenith's own models have (tools/models/bake.py). Both are vertex colours, which the
  client reads because the file has a second UV set (docs/MODEL-PACK-STANDARD.md, 7.4).
- **Colour.** One plain material per palette colour. The client merges plain materials into one draw.

Undersides nobody can see are left out unless `bot=True`.
"""

import math
import os
import sys
from contextlib import contextmanager

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
for _p in (HERE, os.path.dirname(HERE)):
    if _p not in sys.path:
        sys.path.insert(0, _p)

import bake  # noqa: E402  (tools/models/bake.py)
import build_cozy_pack as pack  # noqa: E402
import cozy_lift  # noqa: E402

# Vertex colours can only darken, so a plain face is painted at PLAIN and a bevel at 1.
PLAIN = 0.86
EDGE = 1.0
FOOT = 0.90
AO_FLOOR = 0.42

# Colours beyond build_cozy_pack.COZY_PALETTE: (hex, roughness, metal).
PALETTE = dict(pack.COZY_PALETTE)
PALETTE.update({
    "ink": ("#343B48", 0.86, 0.02),
    "iron": ("#8C97A3", 0.72, 0.10),
    "iron_light": ("#C3CDD6", 0.70, 0.10),
    "gold": ("#E8B44C", 0.60, 0.12),
    "ember": ("#E8743C", 0.70, 0.00),
    "lime_wash": ("#8DB97A", 0.82, 0.00),
    "moss_green": ("#6E9A62", 0.84, 0.00),
    "tomato": ("#D9584A", 0.80, 0.00),
    "tomato_dark": ("#A83F38", 0.82, 0.00),
    "denim": ("#4F86BD", 0.80, 0.02),
    "denim_dark": ("#386392", 0.82, 0.02),
    "plank": ("#C49A6C", 0.86, 0.00),
    "plank_dark": ("#9C7148", 0.88, 0.00),
    "plank_light": ("#D9B485", 0.86, 0.00),
    "copper_soft": ("#D08A5C", 0.74, 0.08),
    "earth": ("#9A7350", 0.95, 0.00), "earth_light": ("#B98F66", 0.95, 0.00),
    "stone_warm": ("#CDBFA8", 0.90, 0.00),
    "roller": ("#484E5A", 0.84, 0.04),
    "cork": ("#C08E5E", 0.90, 0.00),
    "screen": ("#2E4250", 0.45, 0.00),
    "clay": ("#C78A62", 0.82, 0.00), "clay_dark": ("#96613F", 0.84, 0.00),
    "lamp_green": ("#9BE58A", 0.50, 0.00),
    "lamp_red": ("#FF8A70", 0.50, 0.00),
    "lime": ("#C4EE70", 0.50, 0.00),
    "hazard": ("#F0C050", 0.80, 0.00),
    "pupil": ("#2A2E38", 0.40, 0.00),
})
# one colour and its shade for each tier
PALETTE.update({
    "tier_yellow": ("#EDC055", 0.80, 0.00), "tier_yellow_dark": ("#C48F3A", 0.82, 0.00),
    "tier_red": ("#DD6457", 0.80, 0.00), "tier_red_dark": ("#A8443E", 0.82, 0.00),
    "tier_blue": ("#5C9FDA", 0.80, 0.00), "tier_blue_dark": ("#3F74A8", 0.82, 0.00),
    "tier_green": ("#6CC07E", 0.80, 0.00), "tier_green_dark": ("#478F5B", 0.82, 0.00),
    "tier_white": ("#F0E9DC", 0.82, 0.00), "tier_white_dark": ("#B9AE9C", 0.84, 0.00),
    "tier_brown": ("#A97850", 0.84, 0.00), "tier_brown_dark": ("#7C5439", 0.86, 0.00),
    "tier_purple": ("#A67CCB", 0.82, 0.00), "tier_purple_dark": ("#7A569C", 0.84, 0.00),
    "tier_paint": ("#EDC055", 0.80, 0.00),  # the client paints this one in the tier's colour
})
ITEM = "item"  # the one material of items, white: see is_item
PALETTE[ITEM] = ("#FFFFFF", 0.72, 0.00)
EMISSIVE = dict(pack.COZY_EMISSIVE)
EMISSIVE.update({
    "lamp_green": [0.30, 0.72, 0.24],
    "lamp_red": [0.80, 0.26, 0.16],
    "lime": [0.42, 1.0, 0.06],  # the assembling machines' lamp, as shipped
})


def rotation(rx=0.0, ry=0.0, rz=0.0):
    return pack._rot_mat(rx, ry, rz)


def unit(v):
    v = np.asarray(v, dtype=np.float64)
    return v / max(float(np.linalg.norm(v)), 1e-12)


def _outline(sx, sz, r, segs):
    """A rounded rectangle, going round once; `segs` steps to a corner (1: cut corners)."""
    hx, hz = sx * 0.5, sz * 0.5
    r = max(min(r, hx * 0.999, hz * 0.999), 1e-4)
    pts = []
    for cx, cz, a0 in ((hx - r, hz - r, 0.0), (-hx + r, hz - r, 90.0), (-hx + r, -hz + r, 180.0), (hx - r, -hz + r, 270.0)):
        for i in range(segs + 1):
            a = math.radians(a0 + 90.0 * i / segs)
            pts.append((cx + r * math.cos(a), cz + r * math.sin(a)))
    return np.array(pts)


def _circle(r, n, phase=0.0):
    a = np.arange(n) * math.tau / n + phase
    return np.stack([np.cos(a) * r, np.sin(a) * r], axis=1)


def smooth_normals(tris, crease):
    """A normal per corner: the faces around the corner within `crease` degrees, big ones counting more."""
    n = len(tris)
    cr = np.cross(tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0])
    area = np.linalg.norm(cr, axis=1)
    fn = cr / np.maximum(area, 1e-14)[:, None]
    if crease <= 0.0:
        return np.repeat(fn[:, None], 3, axis=1)
    keys = np.round(tris.reshape(-1, 3) * 20000.0).astype(np.int64)
    _, vid = np.unique(keys, axis=0, return_inverse=True)
    vid = vid.reshape(-1)
    order = np.argsort(vid, kind="stable")
    face = order // 3
    start = np.flatnonzero(np.r_[True, np.diff(vid[order]) != 0])
    count = np.diff(np.r_[start, len(order)])
    # every pair of corners at one place
    rep = np.repeat(count, count)
    a = np.repeat(np.arange(len(order)), rep)
    first = np.repeat(np.repeat(start, count), rep)
    run = np.arange(len(a)) - np.repeat(np.cumsum(np.r_[0, rep[:-1]]), rep)
    b = first + run
    keep = np.einsum("ij,ij->i", fn[face[a]], fn[face[b]]) > math.cos(math.radians(crease))
    a, b = a[keep], b[keep]
    out = np.zeros((n * 3, 3))
    np.add.at(out, order[a], fn[face[b]] * area[face[b]][:, None])
    ln = np.linalg.norm(out, axis=1)
    bad = ln < 1e-12
    out[bad] = np.repeat(fn, 3, axis=0)[bad]
    ln[bad] = 1.0
    return (out / ln[:, None]).reshape(n, 3, 3)


class Kit:
    """Triangles in batches, each with a palette colour, a shade per corner and a joint."""

    def __init__(self):
        self.batches = []  # (mat, tris (n,3,3), normals (n,3,3), shade (n,3), joint)
        self._frame = [(np.eye(3), np.zeros(3))]
        self._joint = 0

    # --- where parts go -------------------------------------------------------------------------

    @contextmanager
    def at(self, x=0.0, y=0.0, z=0.0, rx=0.0, ry=0.0, rz=0.0, scale=1.0):
        rot, off = self._frame[-1]
        self._frame.append((rot @ rotation(rx, ry, rz) * scale, off + rot @ np.array([x, y, z], dtype=np.float64)))
        try:
            yield self
        finally:
            self._frame.pop()

    def side(self, face, along, y, out):
        """A wall's frame: x to the right as you look at it, z down, y out of the wall."""
        turn = {"s": 0.0, "e": math.pi * 0.5, "n": math.pi, "w": -math.pi * 0.5}[face]
        c, s = math.cos(turn), math.sin(turn)
        rot, off = self._frame[-1]
        wall = np.array([[c, 0.0, s], [0.0, 1.0, 0.0], [-s, 0.0, c]]) @ rotation(rx=math.pi * 0.5)
        here = np.array([c * along + s * out, y, -s * along + c * out])
        return self._in(rot @ wall, off + rot @ here)

    @contextmanager
    def _in(self, rot, off):
        self._frame.append((rot, off))
        try:
            yield self
        finally:
            self._frame.pop()

    @contextmanager
    def joint(self, index):
        old, self._joint = self._joint, index
        try:
            yield self
        finally:
            self._joint = old

    # --- the bottom layer -----------------------------------------------------------------------

    def emit(self, tris, mat, shade=None, crease=50.0, outward=None, foot=FOOT):
        """`tris` (n,3,3) in the current frame. `outward`: a point inside a convex shape, to turn faces by;
        False leaves them as they are wound."""
        tris = np.asarray(tris, dtype=np.float64).reshape(-1, 3, 3)
        shade = np.full((len(tris), 3), PLAIN) if shade is None else np.asarray(shade, dtype=np.float64)
        cr = np.cross(tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0])
        ok = np.linalg.norm(cr, axis=1) > 1e-10
        tris, shade, cr = tris[ok], shade[ok], cr[ok]
        if len(tris) == 0:
            return
        if outward is False:
            flip = np.zeros(len(tris), dtype=bool)
        elif outward is not None:
            flip = np.einsum("ij,ij->i", cr, tris.mean(axis=1) - np.asarray(outward, dtype=np.float64)) < 0.0
        else:
            volume = np.einsum("ij,ij->i", tris[:, 0], np.cross(tris[:, 1], tris[:, 2])).sum()
            flip = np.full(len(tris), volume < 0.0)
        tris[flip] = tris[flip][:, ::-1]
        shade[flip] = shade[flip][:, ::-1]
        rot, off = self._frame[-1]
        world = tris @ rot.T + off
        nrm = smooth_normals(world, crease)
        if foot < 1.0:
            y = world[:, :, 1]
            span = max(float(y.max() - y.min()), 1e-6)
            if span > 0.04:
                shade = shade * (foot + (1.0 - foot) * np.clip((y - y.min()) / span * 1.6, 0.0, 1.0))
        self.batches.append((mat, world, nrm, shade, self._joint))

    def flat(self, tris, mat, shade=PLAIN):
        """Loose faces that aren't a closed shape: wound as given (counter-clockwise seen from outside)."""
        tris = np.asarray(tris, dtype=np.float64).reshape(-1, 3, 3)
        rot, off = self._frame[-1]
        world = tris @ rot.T + off
        self.batches.append((mat, world, smooth_normals(world, 0.0), np.full((len(tris), 3), shade), self._joint))

    def take(self, other, mat_map=None):
        """Another kit's parts, in the current frame."""
        rot, off = self._frame[-1]
        scale = max(abs(np.linalg.det(rot)) ** (1.0 / 3.0), 1e-9)
        for mat, tris, nrm, shade, _j in other.batches:
            self.batches.append(((mat_map or {}).get(mat, mat), tris @ rot.T + off, nrm @ (rot / scale).T, shade, self._joint))

    def triangles(self):
        return sum(len(b[1]) for b in self.batches)

    # --- shapes ---------------------------------------------------------------------------------

    def loft(self, rings, mat, bot=False, top=True, crease=50.0, edge_bands=(), foot=FOOT, closed=True, wound=False):
        """Skins a stack of outlines with the same number of points; `edge_bands`: which bands are bevels.
        `wound`: the stack goes up the outside and down again inside, as a crater does."""
        rings = np.asarray(rings, dtype=np.float64)
        m, n = rings.shape[:2]
        tris, shade = [], []
        steps = n if closed else n - 1
        for i in range(m - 1):
            s = EDGE if i in edge_bands else PLAIN
            for j in range(steps):
                jn = (j + 1) % n
                a, b, c, d = rings[i, j], rings[i, jn], rings[i + 1, jn], rings[i + 1, j]
                tris += [(a, c, b), (a, d, c)]
                shade += [(s, s, s)] * 2
        for on, ring, turn in ((bot, rings[0], False), (top, rings[-1], True)):
            if on:
                for j in range(1, n - 1):
                    tris.append((ring[0], ring[j + 1], ring[j]) if turn else (ring[0], ring[j], ring[j + 1]))
                    shade.append((PLAIN,) * 3)
        self.emit(np.array(tris), mat, np.array(shade), crease=crease, foot=foot,
                  outward=False if wound else None if (bot and top) else self._inside(rings))

    @staticmethod
    def _inside(rings):
        return rings.reshape(-1, 3).mean(axis=0)

    def box(self, x, y, z, sx, sy, sz, mat, b=0.03, rx=0.0, ry=0.0, rz=0.0, bot=False, taper=1.0, foot=FOOT):
        """A bevelled box standing at y; `taper` scales its top. 30 triangles (44 with its underside), 10/12 with b=0."""
        hx, hy, hz = sx * 0.5, sy * 0.5, sz * 0.5
        b = min(b, hx * 0.6, hy * 0.6 if bot else hy * 1.2, hz * 0.6)
        tx, tz = taper if isinstance(taper, tuple) else (taper, taper)
        lo = b if bot else 0.0
        v = {}
        for i in (-1, 1):
            for j in (-1, 1):
                for l in (-1, 1):
                    by = b if j > 0 else lo
                    kx, kz = (tx, tz) if j > 0 else (1.0, 1.0)
                    v[i, j, l] = (np.array([i * hx * kx, j * (hy - by), l * (hz * kz - b)]),
                                  np.array([i * (hx * kx - b), j * hy, l * (hz * kz - b)]),
                                  np.array([i * (hx * kx - b), j * (hy - by), l * hz * kz]))
        quads, soft = [], []
        for s in (-1, 1):
            quads.append([v[s, -1, -1][0], v[s, 1, -1][0], v[s, 1, 1][0], v[s, -1, 1][0]])
            quads.append([v[-1, -1, s][2], v[1, -1, s][2], v[1, 1, s][2], v[-1, 1, s][2]])
            if s > 0 or bot:
                quads.append([v[-1, s, -1][1], v[1, s, -1][1], v[1, s, 1][1], v[-1, s, 1][1]])
        if b > 1e-5:
            for i in (-1, 1):
                for l in (-1, 1):
                    soft.append([v[i, -1, l][0], v[i, 1, l][0], v[i, 1, l][2], v[i, -1, l][2]])
                for j in ((-1, 1) if bot else (1,)):
                    soft.append([v[i, j, -1][0], v[i, j, 1][0], v[i, j, 1][1], v[i, j, -1][1]])
                    soft.append([v[-1, j, i][2], v[1, j, i][2], v[1, j, i][1], v[-1, j, i][1]])
        tris, shade = [], []
        for group, s in ((quads, PLAIN), (soft, EDGE)):
            for p, q, r, t in group:
                tris += [(p, q, r), (p, r, t)]
                shade += [(s, s, s)] * 2
        if b > 1e-5:
            for (i, j, l), c in v.items():
                if j > 0 or bot:
                    tris.append(c)
                    shade.append((EDGE,) * 3)
        with self.at(x, y + hy, z, rx, ry, rz):
            self.emit(np.array(tris), mat, np.array(shade), crease=60.0, outward=(0, 0, 0), foot=foot)

    def slab(self, x, y, z, sx, sy, sz, mat, r=0.12, b=0.04, segs=3, taper=1.0, bot=False, ry=0.0, rx=0.0, rz=0.0, foot=FOOT, lean=False):
        """A block with rounded corners seen from above and a soft top edge (one bevel instead of two with `lean`)."""
        tx, tz = taper if isinstance(taper, tuple) else (taper, taper)
        b = min(b, sy * 0.49)
        rows = [(0.0, -sy * 0.5, 1.0, 1.0)] if not bot else [(b, -sy * 0.5, 1.0, 1.0), (0.0, -sy * 0.5 + b, 1.0, 1.0)]
        if b > 1e-5:
            rows += [(0.0, sy * 0.5 - b, tx, tz)] + ([] if lean else [(b * 0.35, sy * 0.5 - b * 0.35, tx, tz)]) + [(b, sy * 0.5, tx, tz)]
        else:
            rows += [(0.0, sy * 0.5, tx, tz)]
        rings = []
        for inset, h, kx, kz in rows:
            o = _outline(sx * kx - 2 * inset, sz * kz - 2 * inset, max(r * min(kx, kz) - inset * 0.6, 0.004), segs)
            rings.append(np.stack([o[:, 0], np.full(len(o), h), o[:, 1]], axis=1))
        bands = [i for i in range(len(rows) - 1) if rows[i][0] != rows[i + 1][0]]
        with self.at(x, y + sy * 0.5, z, rx, ry, rz):
            self.loft(rings, mat, bot=bot, edge_bands=bands, foot=foot)

    def lathe(self, x, y, z, profile, mat, n=16, bot=False, top=True, rx=0.0, ry=0.0, rz=0.0, crease=40.0, edge_bands=(), phase=0.0, foot=FOOT, wound=False):
        """A turned shape: `profile` is [(radius, height above y)...] from the foot up."""
        rings = []
        for r, h in profile:
            c = _circle(max(r, 1e-4), n, phase)
            rings.append(np.stack([c[:, 0], np.full(n, h), c[:, 1]], axis=1))
        with self.at(x, y, z, rx, ry, rz):
            self.loft(rings, mat, bot=bot, top=top and profile[-1][0] > 1e-3, crease=crease, edge_bands=edge_bands, foot=foot, wound=wound)

    def cyl(self, x, y, z, r, h, mat, r2=None, b=0.02, n=12, bot=False, rx=0.0, ry=0.0, rz=0.0, top=True, phase=0.0, foot=FOOT):
        """A drum standing at (x, y, z) before it is turned; `r2` its top radius."""
        r2 = r if r2 is None else r2
        b = min(b, h * 0.45, r2 * 0.6)
        if b <= 1e-5:
            self.lathe(x, y, z, [(r, 0.0), (r2, h)], mat, n=n, bot=bot, top=top, rx=rx, ry=ry, rz=rz, crease=50.0, phase=phase, foot=foot)
            return
        prof = [(r - b, 0.0), (r, b)] if bot else [(r, 0.0)]
        prof += [(r2, h - b), (r2 - b, h)]
        self.lathe(x, y, z, prof, mat, n=n, bot=bot, top=top, rx=rx, ry=ry, rz=rz, crease=50.0,
                   edge_bands=(len(prof) - 2,) + ((0,) if bot else ()), phase=phase, foot=foot)

    def dome(self, x, y, z, r, h, mat, n=12, rows=4, rx=0.0, ry=0.0, rz=0.0, foot=FOOT):
        prof = [(r * math.cos(t), h * math.sin(t)) for t in np.linspace(0.0, math.pi * 0.5, rows + 1)]
        self.lathe(x, y, z, prof, mat, n=n, rx=rx, ry=ry, rz=rz, crease=60.0, foot=foot)

    def ball(self, x, y, z, rx, ry, rz, mat, n=12, rows=6, turn=(0.0, 0.0, 0.0), shade=None, foot=FOOT):
        """An egg centred on (x, y, z). `shade(unit point) -> 0..1` paints it."""
        t = np.linspace(-math.pi * 0.5, math.pi * 0.5, rows + 1)
        rings = np.array([[(rx * math.cos(a) * c, ry * math.sin(a), rz * math.cos(a) * s) for c, s in _circle(1.0, n)] for a in t])
        tris = []
        for i in range(rows):
            for j in range(n):
                jn = (j + 1) % n
                a, b, c, d = rings[i, j], rings[i, jn], rings[i + 1, jn], rings[i + 1, j]
                if i < rows - 1:
                    tris.append((a, c, d) if i else (a, c, d))
                if i > 0:
                    tris.append((a, b, c))
        tris = np.array(tris)
        sh = np.full((len(tris), 3), PLAIN)
        if shade is not None:
            sh = np.clip(shade(tris / np.array([rx, ry, rz])), 0.0, 1.0)
        with self.at(x, y, z, *turn):
            self.emit(tris, mat, sh, crease=80.0, outward=(0, 0, 0), foot=foot)

    def ring(self, x, y, z, r, thick, mat, n=16, m=6, rx=0.0, ry=0.0, rz=0.0, flat=1.0, half=False):
        """A tyre lying flat round (x, y, z); `half` leaves out its hidden lower half."""
        a = np.linspace(0.0, math.pi, m + 1) if half else np.arange(m) * math.tau / m
        prof = np.stack([r + thick * np.cos(a), thick * flat * np.sin(a)], axis=1)
        tris = []
        cs = _circle(1.0, n)
        pts = np.array([[(p[0] * c, p[1], p[0] * s) for p in prof] for c, s in cs])
        steps = m if not half else m
        for i in range(n):
            k = (i + 1) % n
            for j in range(steps):
                q = (j + 1) if half else (j + 1) % m
                tris += [(pts[i, j], pts[i, q], pts[k, q]), (pts[i, j], pts[k, q], pts[k, j])]
        tris = np.array(tris)
        mid = tris.mean(axis=1)
        axis = np.stack([mid[:, 0], np.zeros(len(mid)), mid[:, 2]], axis=1)
        axis *= r / np.maximum(np.linalg.norm(axis, axis=1), 1e-9)[:, None]
        cr = np.cross(tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0])
        bad = np.einsum("ij,ij->i", cr, mid - axis) < 0.0
        tris[bad] = tris[bad][:, ::-1]
        with self.at(x, y, z, rx, ry, rz):
            rot, off = self._frame[-1]
            world = tris @ rot.T + off
            self.batches.append((mat, world, smooth_normals(world, 80.0), np.full((len(tris), 3), 0.93), self._joint))

    def tube(self, points, r, mat, n=8, caps=True, bend=0, r2=None, shade=0.92):
        """A round bar or hose along `points`; `bend` puts that many smooth steps between them."""
        pts = np.asarray(points, dtype=np.float64)
        if bend and len(pts) > 2:
            ext = np.vstack([2 * pts[0] - pts[1], pts, 2 * pts[-1] - pts[-2]])
            out = []
            for i in range(1, len(ext) - 2):
                for t in np.arange(bend) / bend:
                    p0, p1, p2, p3 = ext[i - 1:i + 3]
                    out.append(0.5 * (2 * p1 + (p2 - p0) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t * t + (3 * p1 - p0 - 3 * p2 + p3) * t ** 3))
            pts = np.array(out + [pts[-1]])
        rad = np.linspace(r, r if r2 is None else r2, len(pts))
        tan = np.gradient(pts, axis=0)
        tan /= np.maximum(np.linalg.norm(tan, axis=1), 1e-12)[:, None]
        up = np.array([0.0, 1.0, 0.0]) if abs(tan[0][1]) < 0.9 else np.array([1.0, 0.0, 0.0])
        u = unit(np.cross(tan[0], up))
        rings = []
        for p, t, q in zip(pts, tan, rad):
            u = unit(u - np.dot(u, t) * t)
            w = np.cross(t, u)
            rings.append(p + _circle(q, n) @ np.stack([u, w]))
        rings = np.array(rings)
        tris = []
        for i in range(len(rings) - 1):
            for j in range(n):
                k = (j + 1) % n
                tris += [(rings[i, j], rings[i + 1, k], rings[i, k]), (rings[i, j], rings[i + 1, j], rings[i + 1, k])]
        if caps:
            for ring, rev in ((rings[0], False), (rings[-1], True)):
                for j in range(1, n - 1):
                    tris.append((ring[0], ring[j + 1], ring[j]) if rev else (ring[0], ring[j], ring[j + 1]))
        tris = np.array(tris)
        # outward: away from the nearest point of the middle line
        mid = tris.mean(axis=1)
        side = tris[:2 * n * (len(rings) - 1)]
        seg = np.repeat(np.arange(len(rings) - 1), 2 * n)
        cr = np.cross(side[:, 1] - side[:, 0], side[:, 2] - side[:, 0])
        centre = (pts[seg] + pts[seg + 1]) * 0.5
        turn = np.einsum("ij,ij->i", cr, mid[:len(side)] - centre) < 0.0
        if turn.mean() > 0.5:
            tris = tris[:, ::-1]
        rot, off = self._frame[-1]
        world = tris @ rot.T + off
        self.batches.append((mat, world, smooth_normals(world, 65.0), np.full((len(tris), 3), shade), self._joint))

    def prism(self, x, y, z, outline, h, mat, b=0.0, rx=0.0, ry=0.0, rz=0.0, bot=False, hole=None, crease=35.0, foot=FOOT):
        """A flat shape `h` thick: `outline` [(x, z)...] seen from above. `hole` (radius) needs an outline
        that goes once round the middle; a bevel `b` pulls the top edge in towards it."""
        o = np.asarray(outline, dtype=np.float64)
        area = 0.5 * np.sum(o[:, 0] * np.roll(o[:, 1], -1) - np.roll(o[:, 0], -1) * o[:, 1])
        if area < 0.0:
            o = o[::-1]
        n = len(o)

        def at_y(p, yy):
            return np.stack([p[:, 0], np.full(len(p), yy), p[:, 1]], axis=1)

        def inset(p, d):
            e = np.roll(p, -1, axis=0) - p
            e /= np.maximum(np.linalg.norm(e, axis=1), 1e-9)[:, None]
            nrm = np.stack([-e[:, 1], e[:, 0]], axis=1)
            m = nrm + np.roll(nrm, 1, axis=0)
            m /= np.maximum(np.linalg.norm(m, axis=1), 1e-9)[:, None]
            c = np.maximum(np.einsum("ij,ij->i", m, nrm), 0.45)
            return p + m * (d / c)[:, None]

        tris, shade = [], []

        def band(lo, hi, s):
            for j in range(n):
                k = (j + 1) % n
                tris.extend([(lo[j], hi[k], lo[k]), (lo[j], hi[j], hi[k])])
                shade.extend([(s,) * 3] * 2)

        low = at_y(o, 0.0)
        top2 = inset(o, b) if b > 0.0 else o
        if b > 0.0:
            band(low, at_y(o, h - b), PLAIN)
            band(at_y(o, h - b), at_y(top2, h), EDGE)
        else:
            band(low, at_y(o, h), PLAIN)
        top = at_y(top2, h)
        if hole:
            a = np.arctan2(top2[:, 1], top2[:, 0])
            q = np.stack([np.cos(a) * hole, np.sin(a) * hole], axis=1)
            band(top, at_y(q, h), PLAIN)
            band(at_y(q, h), at_y(q, 0.0), PLAIN * 0.8)
            if bot:
                band(at_y(q, 0.0), low, PLAIN)
        else:
            for a, c, d in _ears(top2):
                tris.append((top[a], top[d], top[c]))
                shade.append((PLAIN,) * 3)
                if bot:
                    tris.append((low[a], low[c], low[d]))
                    shade.append((PLAIN,) * 3)
        tris = np.array(tris)
        rot, off = self._frame[-1]
        with self.at(x, y, z, rx, ry, rz):
            rot, off = self._frame[-1]
            world = tris @ rot.T + off
            self.batches.append((mat, world, smooth_normals(world, crease), np.array(shade), self._joint))

    # --- small details: built on the frame's floor, y up out of it --------------------------------

    def bolt(self, x, z, r=0.035, mat="brass", h=None, y=0.0, n=6):
        """A bolt head with a soft top: 16 triangles with six sides."""
        h = r * 0.8 if h is None else h
        self.lathe(x, y, z, [(r, 0.0), (r * 0.62, h)], mat, n=n, crease=70.0, foot=1.0, edge_bands=(0,))

    def bolts(self, places, r=0.035, mat="brass", y=0.0, n=6):
        for x, z in places:
            self.bolt(x, z, r, mat, y=y, n=n)

    def panel(self, x, z, w, d, mat, h=0.03, r=0.05, bolts=None, y=0.0, bolt_r=0.022, segs=2):
        """A raised plate with rounded corners, a bolt in each if `bolts` names their colour."""
        self.slab(x, y, z, w, h, d, mat, r=r, b=min(h * 0.45, 0.02), segs=segs, foot=1.0)
        if bolts:
            ix, iz = w * 0.5 - bolt_r * 2.1, d * 0.5 - bolt_r * 2.1
            self.bolts([(x + i * ix, z + j * iz) for i in (-1, 1) for j in (-1, 1)], bolt_r, bolts, y=y + h)

    def vent(self, x, z, w, d, mat="ink", frame="iron", slats=4, slat=None, y=0.0, rim=0.035, h=0.04):
        """A framed louvre: dark behind, slats tilted across it."""
        self.frame(x, z, w, d, frame, rim=rim, h=h, y=y)
        iw, idp = w - rim * 2, d - rim * 2
        self.flat(_quad(x, y + 0.006, z, iw, idp), mat, 0.8)
        step = idp / slats
        for i in range(slats):
            self.box(x, y + 0.006, z - idp * 0.5 + step * (i + 0.5), iw, h * 0.9, step * 0.5, slat or frame, b=0.0, rx=0.5, foot=1.0)

    def frame(self, x, z, w, d, mat, rim=0.04, h=0.04, y=0.0, b=0.01):
        """A picture frame of four bars."""
        for s in (-1, 1):
            self.box(x, y, z + s * (d - rim) * 0.5, w, h, rim, mat, b=b, foot=1.0)
            self.box(x + s * (w - rim) * 0.5, y, z, rim, h, d - rim * 2, mat, b=0.0, foot=1.0)

    def grate(self, x, z, w, d, glow="hearth_glow", bar="ink", frame="slate_dark", bars=4, rim=0.05, h=0.06, y=0.0):
        """A fire door: glow behind upright bars."""
        self.frame(x, z, w, d, frame, rim=rim, h=h, y=y)
        iw, idp = w - rim * 2, d - rim * 2
        self.flat(_quad(x, y + 0.008, z, iw, idp), glow, 1.0)
        for i in range(bars):
            self.box(x - iw * 0.5 + iw * (i + 0.5) / bars, y + 0.008, z, iw / bars * 0.34, h * 0.7, idp, bar, b=0.0, foot=1.0)

    def lamp(self, x, z, r=0.05, mat="lamp_warm", base="slate_dark", y=0.0, n=8):
        self.cyl(x, y, z, r * 1.35, r * 0.5, base, b=r * 0.15, n=n, foot=1.0)
        self.dome(x, y + r * 0.5, z, r, r * 0.95, mat, n=n, rows=2, foot=1.0)

    def handle(self, x, z, w, mat="iron_light", r=0.018, out=0.06, y=0.0, turn=0.0, n=6):
        """A grab handle standing out of the wall."""
        with self.at(x, y, z, ry=turn):
            h = w * 0.5
            self.tube([(-h, 0.0, 0.0), (-h, out, 0.0), (h, out, 0.0), (h, 0.0, 0.0)], r, mat, n=n, caps=False)

    def gauge(self, x, z, r=0.09, mat="brass", face="cream", y=0.0, angle=0.6, n=12):
        self.lathe(x, y, z, [(r, 0.0), (r, 0.035), (r * 0.8, 0.05), (r * 0.78, 0.03)], mat, n=n, top=False, foot=1.0, edge_bands=(1,))
        self.cyl(x, y, z, r * 0.8, 0.03, face, b=0.0, n=n, foot=1.0)
        with self.at(x, y + 0.03, z, ry=angle):
            self.box(r * 0.24, 0.0, 0.0, r * 0.62, 0.008, r * 0.12, "tomato", b=0.0, foot=1.0)
        self.bolt(x, z, r * 0.14, "ink", y=y + 0.03, h=0.014)

    def gear(self, x, y, z, r, h, mat, teeth=10, hub="brass", depth=0.2, hole=0.0, b=0.012, spokes=0, dark="ink", bot=False):
        """A toothed wheel with soft tooth tops, a raised hub and, with `spokes`, a dished web."""
        out = gear_outline(r, teeth, depth)
        rim = r * (1.0 - depth)
        if spokes:
            inner = rim * 0.74
            self.prism(x, y, z, out, h, mat, b=b, hole=inner, bot=bot)
            self.cyl(x, y, z, inner * 1.01, h * 0.35, dark, b=0.0, n=16, foot=1.0)
            for i in range(spokes):
                with self.at(x, y, z, ry=math.tau * i / spokes):
                    self.box(inner * 0.55, h * 0.3, 0.0, inner * 0.95, h * 0.5, r * 0.17, mat, b=min(b, 0.01), foot=1.0)
            self.cyl(x, y, z, r * 0.27, h * 1.15, mat, b=b, n=12, foot=1.0)
        else:
            self.prism(x, y, z, out, h, mat, b=b, hole=hole or None, bot=bot)
        if hub:
            self.cyl(x, y, z, r * 0.16, h * 1.35, hub, b=0.01, n=8, foot=1.0)

    def chimney(self, x, y, z, r, h, mat, cap, n=12, band=None, dark="ink"):
        """A stack with a flared, open top."""
        self.cyl(x, y, z, r, h, mat, r2=r * 0.86, b=0.0, n=n, top=False)
        t = y + h
        self.lathe(x, t - r * 0.35, z, [(r * 0.9, 0.0), (r * 1.16, r * 0.12), (r * 1.16, r * 0.42), (r * 1.04, r * 0.54), (r * 0.76, r * 0.54), (r * 0.72, r * 0.2)],
                   cap, n=n, top=False, edge_bands=(0, 2), foot=1.0, bot=False)
        self.flat([[(x, t - r * 0.12, z), *q] for q in _fan(x, t - r * 0.12, z, r * 0.74, n)], dark, 0.7)
        if band:
            self.lathe(x, y + h * 0.45, z, [(r * 0.95, 0.0), (r * 1.04, 0.015), (r * 1.03, r * 0.22), (r * 0.93, r * 0.22 + 0.015)], band, n=n, top=False, foot=1.0)

    def hazard(self, x, z, w, d, y=0.0, h=0.012, n=5, a="hazard", b="ink"):
        """A strip of slanted warning stripes."""
        step, lean = w / n, d * 0.6
        for i in range(n * 2 + 1):
            x0 = -w * 0.5 + step * (i * 0.5) - lean * 0.5
            x1 = x0 + step * 0.5
            c = lambda q: min(max(q, -w * 0.5), w * 0.5)
            p = [(x + c(x0 + lean), y + h, z - d * 0.5), (x + c(x0), y + h, z + d * 0.5), (x + c(x1), y + h, z + d * 0.5), (x + c(x1 + lean), y + h, z - d * 0.5)]
            self.flat([(p[0], p[1], p[2]), (p[0], p[2], p[3])], a if i % 2 else b, 0.95)


def _quad(x, y, z, w, d):
    a, b, c, e = ((x + i * w * 0.5, y, z + j * d * 0.5) for i, j in ((-1, -1), (-1, 1), (1, 1), (1, -1)))
    return [(a, b, c), (a, c, e)]


def _fan(x, y, z, r, n):
    c = _circle(r, n)
    return [((x + c[(i + 1) % n, 0], y, z + c[(i + 1) % n, 1]), (x + c[i, 0], y, z + c[i, 1])) for i in range(n)]


def _ears(p):
    """Triangles filling a simple polygon that goes counter-clockwise (x right, z down the page)."""
    idx = list(range(len(p)))
    out = []

    def cross(a, b, c):
        return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])

    guard = 0
    while len(idx) > 3 and guard < 10000:
        guard += 1
        for i in range(len(idx)):
            a, b, c = idx[i - 1], idx[i], idx[(i + 1) % len(idx)]
            if cross(p[a], p[b], p[c]) <= 1e-12:
                continue
            if any(cross(p[a], p[b], p[q]) >= -1e-12 and cross(p[b], p[c], p[q]) >= -1e-12 and cross(p[c], p[a], p[q]) >= -1e-12
                   for q in idx if q not in (a, b, c)):
                continue
            out.append((a, b, c))
            idx.pop(i)
            break
        else:
            break
    out.append(tuple(idx[:3]))
    return out


def gear_outline(r, teeth, depth=0.2, land=0.34):
    """Teeth with slanted flanks: four points each."""
    ri = r * (1.0 - depth)
    pts = []
    for i in range(teeth):
        a = math.tau * i / teeth
        w = math.tau / teeth
        for da, rr in ((-0.34, ri), (-land * 0.5, r), (land * 0.5, r), (0.34, ri)):
            pts.append((math.cos(a + da * w) * rr, math.sin(a + da * w) * rr))
    return pts


# --- writing the file ---------------------------------------------------------------------------


class Node:
    """A node of the file: its kit (or None), where it stands, its children and its joint list."""

    def __init__(self, name, kit=None, at=(0.0, 0.0, 0.0), parent=None):
        self.name, self.kit, self.at, self.parent = name, kit, tuple(float(v) for v in at), parent


def extensions(materials):
    return sorted({e for m in materials for e in m.get("extensions", {})})


def _material(name):
    hexc, rough, metal = PALETTE[name]
    glass = name == "Glass"
    lin = np.minimum(np.array(pack.hex_to_linear(hexc)) / (1.0 if glass else PLAIN), 1.0)
    doc = {"name": name, "pbrMetallicRoughness": {
        "baseColorFactor": [round(float(v), 5) for v in lin] + [0.42 if glass else 1.0],
        "metallicFactor": float(metal), "roughnessFactor": float(rough)}}
    if glass:
        doc["alphaMode"] = "BLEND"
        doc["doubleSided"] = True
    if name in EMISSIVE:
        doc["emissiveFactor"] = list(EMISSIVE[name][:3])
        if len(EMISSIVE[name]) > 3:  # brighter than 1
            doc["extensions"] = {"KHR_materials_emissive_strength": {"emissiveStrength": EMISSIVE[name][3]}}
    return doc


def occlude(kits):
    """Baked occlusion for kits standing at their offsets: [(kit, matrix 3x3, offset)] -> one array a kit."""
    cozy_lift.lift_kits(kits)
    parts = []
    for kit, rot, off in kits:
        for _m, tris, nrm, _s, _j in kit.batches:
            parts.append((tris @ rot.T + off, nrm @ rot.T))
    if not parts:
        return [np.zeros((0, 3)) for _ in kits]
    ao = bake.bake(np.concatenate([p[0] for p in parts]), np.concatenate([p[1] for p in parts]), up=1)[0]
    out, at = [], 0
    for kit, _r, _o in kits:
        n = kit.triangles()
        out.append(ao[at:at + n])
        at += n
    return out


def _add_u8(bb, arr):
    raw = np.round(np.clip(arr, 0.0, 1.0) * 255.0).astype(np.uint8)
    idx = bb.add_accessor(raw, "VEC4")
    bb.accessors[idx]["normalized"] = True
    return idx


def is_item(path):
    """Whether a file is an item's model. The client draws those by their corners' colours alone, all items in one
    material (item_models.gd), so an item's colours and its occlusion go there; only what glows is a surface of its own."""
    return os.path.basename(os.path.dirname(os.path.abspath(path))) == "items"


def item_colour(name, occ):
    """A palette colour (linear) for corners with the occlusion `occ`, against ITEM's white."""
    return np.minimum(np.array(pack.hex_to_linear(PALETTE[name][0])) / PLAIN, 1.0) * (occ ** 0.8)[..., None]


def primitives(bb, kit, ao, materials, index, skinned=False, item=False):
    """`kit`'s surfaces, one a colour, as glTF primitives in `bb`; `materials`/`index` are shared by the file."""
    prims, at, groups = [], 0, {}
    for mat, tris, nrm, shade, joint in kit.batches:
        n = len(tris)
        occ = AO_FLOOR + (1.0 - AO_FLOOR) * np.clip(ao[at:at + n], 0.0, 1.0)
        at += n
        if mat in EMISSIVE:
            occ, shade = np.ones_like(occ), np.ones_like(shade)
        tint = shade[:, :, None] * np.ones(3)
        if item and mat not in EMISSIVE:
            tint, occ, mat = tint * item_colour(mat, occ), np.ones_like(occ), ITEM
        row = np.concatenate([tris, nrm, tint, occ[:, :, None], np.full((n, 3, 1), float(joint))], axis=2)
        groups.setdefault(mat, []).append(row.reshape(-1, 11))
    for mat in sorted(groups):
        rows = np.concatenate(groups[mat])
        key = np.concatenate([np.round(rows[:, :3] * 16384), np.round(rows[:, 3:6] * 256), np.round(rows[:, 6:10] * 255), rows[:, 10:]], axis=1).astype(np.int64)
        _, first, inverse = np.unique(key, axis=0, return_index=True, return_inverse=True)
        v = rows[first]
        if mat not in index:
            index[mat] = len(materials)
            materials.append(_material(mat))
        pos = v[:, :3].astype(np.float32)
        nrm = v[:, 3:6] / np.maximum(np.linalg.norm(v[:, 3:6], axis=1), 1e-9)[:, None]
        attrs = {
            "POSITION": bb.add_accessor(pos, "VEC3", with_minmax=True),
            "NORMAL": bb.add_accessor(nrm.astype(np.float32), "VEC3"),
            "TEXCOORD_0": bb.add_accessor(np.stack([v[:, 0] + v[:, 2], v[:, 1]], axis=1).astype(np.float32), "VEC2"),
            "COLOR_0": _add_u8(bb, v[:, 6:10]),
            "TEXCOORD_1": bb.add_accessor(np.tile(np.array([[0.0, 0.5]], dtype=np.float32), (len(v), 1)), "VEC2"),
        }
        if skinned:
            joints = np.zeros((len(v), 4), dtype=np.uint8)
            joints[:, 0] = v[:, 10].astype(np.uint8)
            weights = np.zeros((len(v), 4), dtype=np.float32)
            weights[:, 0] = 1.0
            attrs["JOINTS_0"] = bb.add_accessor(joints, "VEC4")
            attrs["WEIGHTS_0"] = bb.add_accessor(weights, "VEC4")
        idx = inverse.reshape(-1).astype(np.uint16 if len(v) < 65535 else np.uint32)
        prims.append({"attributes": attrs, "indices": bb.add_accessor(idx, "SCALAR", target=34963), "material": index[mat], "mode": 4})
    return prims


def save(path, nodes):
    """Writes a new model from its nodes (a Kit alone is one node named after the file)."""
    if isinstance(nodes, Kit):
        nodes = [Node(os.path.basename(path)[:-4], nodes)]
    names = [n.name for n in nodes]

    def offset(n):
        o = np.array(n.at)
        while n.parent is not None:
            n = nodes[names.index(n.parent)]
            o = o + np.array(n.at)
        return o

    kits = [(n.kit, np.eye(3), offset(n)) for n in nodes if n.kit is not None]
    aos = iter(occlude(kits))
    bb, materials, index = pack.BinBuilder(), [], {}
    docs, meshes = [], []
    for n in nodes:
        d = {"name": n.name}
        if any(abs(v) > 1e-9 for v in n.at):
            d["translation"] = list(n.at)
        kids = [i for i, c in enumerate(nodes) if c.parent == n.name]
        if kids:
            d["children"] = kids
        if n.kit is not None:
            d["mesh"] = len(meshes)
            meshes.append({"name": n.name, "primitives": primitives(bb, n.kit, next(aos), materials, index, item=is_item(path))})
        docs.append(d)
    _write(path, bb, {"scenes": [{"name": "Scene", "nodes": [i for i, n in enumerate(nodes) if n.parent is None]}],
                      "nodes": docs, "meshes": meshes, "materials": materials,
                      **({"extensionsUsed": extensions(materials)} if extensions(materials) else {})})
    return sum(k.triangles() for k, _r, _o in kits)


def _write(path, bb, doc):
    full = {"asset": {"version": "2.0", "generator": pack.GENERATOR}, "scene": 0, **doc,
            "buffers": [{"byteLength": len(bb.buf)}], "bufferViews": bb.views, "accessors": bb.accessors}
    os.makedirs(os.path.dirname(path), exist_ok=True)
    pack.write_glb(path, full, bb.buf)


def _accessor(doc, blob, i):
    a = doc["accessors"][i]
    bv = doc["bufferViews"][a["bufferView"]]
    dt = {5126: "<f4", 5123: "<u2", 5125: "<u4", 5121: "u1", 5120: "i1", 5122: "<i2"}[a["componentType"]]
    n = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16}[a["type"]]
    off = bv.get("byteOffset", 0) + a.get("byteOffset", 0)
    size = np.dtype(dt).itemsize * n
    step = bv.get("byteStride", size)
    raw = np.frombuffer(blob, dtype="u1", count=step * (a["count"] - 1) + size, offset=off)
    raw = np.lib.stride_tricks.as_strided(raw, (a["count"], size), (step, 1))
    return np.frombuffer(raw.tobytes(), dtype=dt).reshape(a["count"], n)


def redress(src, path, kits):
    """The model at `src` with new meshes: its nodes, pivots, clips and skins stay to the bit, and each node
    in `kits` {node name: Kit} gets that kit, built in the node's own space (a skinned one in the skin's).
    Every node with a mesh must be named, so none is lost by accident; None leaves it empty."""
    doc, blob = pack.read_glb(src)
    nodes = [dict(n) for n in doc["nodes"]]
    have = {n["name"] for n in nodes if "mesh" in n}
    if have != set(kits):
        raise ValueError(f"{os.path.basename(src)}: meshes on {sorted(have)}, kits for {sorted(kits)}")
    world = {}

    def visit(i, parent):
        from part_colors import node_matrix
        world[i] = parent @ node_matrix(nodes[i])
        for c in nodes[i].get("children", []):
            visit(c, world[i])

    for r in doc["scenes"][doc.get("scene", 0)]["nodes"]:
        visit(r, np.eye(4))
    todo = [(i, kits[n["name"]]) for i, n in enumerate(nodes) if "mesh" in n and kits[n["name"]] is not None]
    aos = occlude([(k, np.eye(3) if "skin" in nodes[i] else world[i][:3, :3], np.zeros(3) if "skin" in nodes[i] else world[i][:3, 3]) for i, k in todo])
    bb, materials, index, meshes = pack.BinBuilder(), [], {}, []
    for n in nodes:
        n.pop("mesh", None)
    for (i, k), ao in zip(todo, aos):
        nodes[i]["mesh"] = len(meshes)
        meshes.append({"name": nodes[i]["name"], "primitives": primitives(bb, k, ao, materials, index, skinned="skin" in nodes[i])})
    finish(path, bb, doc, blob, nodes, meshes, materials)
    return sum(k.triangles() for _i, k in todo)


def finish(path, bb, doc, blob, nodes, meshes, materials, extra=None):
    """Writes `doc`'s scene with new meshes; its skins and clips are copied over as they are."""
    out = {"scenes": doc["scenes"], "nodes": nodes, "meshes": meshes, "materials": materials, **(extra or {})}
    if any("extensions" in m for m in materials):
        out["extensionsUsed"] = extensions(materials)
    copied = {}

    def copy(a):
        if a not in copied:
            src_a = doc["accessors"][a]
            copied[a] = bb.add_accessor(_accessor(doc, blob, a), src_a["type"], target=None)
            for key in ("min", "max", "normalized"):
                if key in src_a:
                    bb.accessors[copied[a]][key] = src_a[key]
        return copied[a]

    if doc.get("skins"):
        out["skins"] = [{**s, "inverseBindMatrices": copy(s["inverseBindMatrices"])} for s in doc["skins"]]
    if doc.get("animations"):
        out["animations"] = [{**a, "samplers": [{**s, "input": copy(s["input"]), "output": copy(s["output"])} for s in a["samplers"]]} for a in doc["animations"]]
    if doc.get("extras"):
        out["extras"] = doc["extras"]
    _write(path, bb, out)
