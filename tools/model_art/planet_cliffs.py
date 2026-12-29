"""What the cliffs of Vulcanus, Fulgora and Gleba and the crater cliffs share: the pieces' contract, a body swept along
the cliff's line, and what lies on it (stones, plates, folds, roots). The looks are in cliffs_vulcanus.py,
cliffs_fulgora.py and cliffs_gleba.py; each writes its own pieces into the Placeholders pack.

The contract (client/tests/model_packs_test.gd _cliffs()): a cliff stands in a cell of 4 x 4 tiles and runs from the
middle of one edge to the middle of another, high ground on its left. Five pieces: sides, outer, inner, exit, entrance.
Where two cells meet every piece has the same cross-section (Family.profile), and nothing goes past that edge, so any
piece joins any.

A crater's wall is no such chain but eight parts round a ring (RING), one every eighth of a turn, and the game leaves one
out in more than half of all craters, sometimes five. So a part joins nothing: it is almost two eighths long, highest in
its middle, and runs out into rubble at both ends, under its neighbours or in the open. Four parts are made (RING_PARTS);
turned half round they are the other four.

Coordinates are forge.py's: x east, y north, z up. `s` is tiles along the cliff, `r` tiles from its line towards the low
ground, `u` a place on the cross-section (3.5: halfway between its points 3 and 4; beyond its ends: tiles out on the
ground).

The shapes and pictures are made here from numbers and noise. Factorio's sprites were only measured: how wide, how high,
how light. Needs numpy and Pillow (the repo's .venv); no game, no Godot.
"""
from __future__ import annotations

import argparse
from bisect import bisect_right
from dataclasses import dataclass, field
import json
from math import atan2, cos, degrees, floor, hypot, pi, radians, sin, sqrt, tau
from pathlib import Path
import random
import struct
import sys
from typing import Callable

import numpy as np
from PIL import Image

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import finish  # noqa: E402
import forge  # noqa: E402

OUT = HERE.parents[1] / "client/assets/models/packs/placeholders"
JOINT = 0.12     # tiles from a joint within which a cliff's own unevenness fades to nothing
CLEAR = 0.035    # what isn't the shared cross-section keeps this far from a joint
CELL = 1.94      # and from the cell's corner, which the corner pieces turn round
RING = 7.0       # tiles from a crater's middle to its wall (data/space-age, crater_radius)
RING_FLAT = sqrt(.5)  # and as much less north and south: Factorio's projection_constant
RING_REACH = 42.  # degrees of the ring a part covers to each side of its middle
RING_FADE = .36   # and the share of its length over which it runs out at each end
RING_PARTS = {"ring-n": ("sides", 0.), "ring-ne": ("sides-ne", 45.), "ring-e": ("sides-e", 90.), "ring-nw": ("sides-nw", -45.)}
PIECES = ("sides", "outer", "inner", "exit", "entrance")


# --- Pictures: rock swatches of our own beside finish.py's ----------------------------------------------------------

SKINS: dict[str, dict] = {}
_other_tiles = finish.tile


def skin(name: str, colour: str, rough=.93, **look) -> str:
    """A rock swatch whose mean colour is `colour` (sRGB). `look`: see _rock."""
    finish.PALETTE[name] = (colour, 0., rough)
    SKINS[name] = look
    return name


def _tile(name, spec):
    return _rock(name, spec, **SKINS[name]) if name in SKINS else _other_tiles(name, spec)


finish.tile = _tile


def _linear(c):
    c = np.asarray(c, float)
    return np.where(c <= .04045, c / 12.92, ((c + .055) / 1.055) ** 2.4)


def _srgb(c):
    return np.where(c <= .0031308, c * 12.92, 1.055 * np.maximum(c, 0.) ** (1 / 2.4) - .055)


def _rock(name, spec, folds=0., ribs=0., warp=1., blocks=0, clods=.4, fine=.3, contrast=.5, relief=1., cracks=None):
    """A swatch's colour, occlusion/roughness/metal and normal pictures. `folds`: ledges up its height, `ribs`: along its
    length, both bent by `warp`; `blocks`: broken into so many pieces with dark cracks; `clods` and `fine`: coarse and
    fine grain; `contrast`: how much of the relief shows in the colour."""
    n = finish.N
    rng = np.random.default_rng(list(name.encode()))

    def grain(k):
        small = Image.fromarray((rng.random((k, k)) * 255).astype(np.uint8), "L")
        return np.asarray(small.resize((n, n), Image.Resampling.BICUBIC), float) / 255 - .5

    y, x = np.mgrid[0:n, 0:n] / n
    bend = warp * (2.6 * grain(4) + 1.3 * grain(8) + .5 * grain(17))
    h = clods * (.9 * grain(7) + .8 * grain(15)) + fine * (.7 * grain(38) + .5 * grain(n))
    if folds:
        # Ledges, each with a sharp upper lip and a hollow under it.
        at = (y * folds + bend + .9 * grain(5)) % 1.
        h = h + .95 * (1. - at) ** 1.7 * np.minimum(1., at / .10) * (.45 + 1.3 * (grain(6) + .5))
    if ribs:
        at = (x * ribs + bend + .9 * grain(5)) % 1.
        h = h + .95 * np.sin(pi * at) ** .7 * (.45 + 1.3 * (grain(6) + .5))
    gap = np.zeros((n, n))
    if blocks:
        seeds = rng.random((blocks, 2))
        far = np.stack([np.hypot(x - a + .05 * bend, 1.5 * (y - b) + .05 * bend) for a, b in seeds])
        order = np.sort(far, 0)
        gap = np.clip(1 - (order[1] - order[0]) / .035, 0, 1)
        h = h + .5 * rng.random(blocks)[far.argmin(0)] - 1.1 * gap
    h = (h - h.mean()) / max(h.std(), 1e-6)
    light = np.clip(1 + contrast * .42 * h, .12, 2.6)[..., None]
    want = _linear(np.array(tuple(bytes.fromhex(spec[0]))) / 255)
    tint = 1 + .10 * np.stack([grain(5), np.zeros((n, n)), -grain(5)], -1)
    colour = want * light * tint
    if cracks:
        colour = colour * (1 - .8 * gap[..., None]) + _linear(np.array(tuple(bytes.fromhex(cracks))) / 255) * .8 * gap[..., None]
    colour *= want / colour.mean((0, 1))
    low = np.clip(-h, 0, 2)
    ao = np.clip(1 - .22 * low - .3 * gap, .3, 1)
    rough = np.clip(spec[2] + .02 * h, .7, 1)
    orm = np.stack([ao, rough, np.zeros((n, n))], -1)
    k = .16 * relief
    dx = (np.roll(h, 1, 1) - np.roll(h, -1, 1)) * k * 1.6
    dy = (np.roll(h, -1, 0) - np.roll(h, 1, 0)) * k * 1.6
    dx[:, (0, -1)] = 0
    dy[(0, -1), :] = 0
    size = np.sqrt(dx * dx + dy * dy + 1)
    normal = np.stack([dx / size, dy / size, 1 / size], -1) * .5 + .5
    return tuple(Image.fromarray(np.rint(np.clip(a, 0, 1) * 255).astype(np.uint8), "RGB")
                 for a in (_srgb(np.clip(colour, 0, 1)), orm, normal))


# --- Small tools ----------------------------------------------------------------------------------------------------

def smooth(a, b, x):
    t = min(1., max(0., (x - a) / (b - a)))
    return t * t * (3. - 2. * t)


def between(a, b, t):
    return tuple(p + (q - p) * t for p, q in zip(a, b))


class Noise:
    """Smooth noise, -1 to 1, one bump a unit, the same every time."""

    def __init__(self, seed):
        self.seed, self.kept = seed, {}

    def _at(self, i, j):
        if (i, j) not in self.kept:
            self.kept[i, j] = random.Random(f"{self.seed}/{i}/{j}").uniform(-1., 1.)
        return self.kept[i, j]

    def __call__(self, x, y=0.):
        i, j = floor(x), floor(y)
        a, b = smooth(0, 1, x - i), smooth(0, 1, y - j)
        low = self._at(i, j) * (1 - a) + self._at(i + 1, j) * a
        return low if b == 0. else low * (1 - b) + (self._at(i, j + 1) * (1 - a) + self._at(i + 1, j + 1) * a) * b


class Line:
    """The line a piece runs along, `s` from 0 to `length`."""

    def __init__(self, kind):
        self.kind, self.ring = kind, kind in RING_PARTS
        if self.ring:
            # Tiles along the flattened ring, by degrees: it is no circle, so they have to be added up.
            middle = RING_PARTS[kind][1]
            self.turns = [radians(middle - RING_REACH + 2. * RING_REACH * i / 400) for i in range(401)]
            self.runs = [0.]
            for a, b in zip(self.turns, self.turns[1:]):
                self.runs.append(self.runs[-1] + hypot(RING * (sin(b) - sin(a)), RING * RING_FLAT * (cos(b) - cos(a))))
            self.middle = RING * sin(radians(middle)), RING * RING_FLAT * cos(radians(middle))
        self.length = self.runs[-1] if self.ring else {"sides": 4., "outer": pi, "inner": pi, "exit": 3., "entrance": 3.}[kind]
        self.starts, self.ends = kind != "entrance" and not self.ring, kind != "exit" and not self.ring  # joined there
        self.planes = [(p, t if first else forge.mul(t, -1)) for first, joined, s in
                       ((True, self.starts, 0.), (False, self.ends, self.length)) if joined for p, t in (self.at(s),)]

    def at(self, s):
        """The point and the way the cliff runs there."""
        t = s / self.length
        if self.kind == "outer":  # round the cell's north-west corner, high ground inside
            a = radians(-90. + 90. * t)
            return (-2. + 2. * cos(a), 2. + 2. * sin(a)), (-sin(a), cos(a))
        if self.kind == "inner":  # round its south-west corner, high ground outside
            a = radians(90. - 90. * t)
            return (-2. + 2. * cos(a), -2. + 2. * sin(a)), (sin(a), -cos(a))
        if self.ring:  # clockwise, seen from above: the outside on its left
            i = min(399, max(0, bisect_right(self.runs, s) - 1))
            a = self.turns[i] + (self.turns[i + 1] - self.turns[i]) * (s - self.runs[i]) / (self.runs[i + 1] - self.runs[i])
            way = hypot(cos(a), RING_FLAT * sin(a))
            return (RING * sin(a) - self.middle[0], RING * RING_FLAT * cos(a) - self.middle[1]), (cos(a) / way, -RING_FLAT * sin(a) / way)
        return ((-1. if self.kind == "entrance" else -2.) + s, 0.), (1., 0.)

    def whole(self, s):
        """1 where the cliff has its full height, down to 0 where an exit, an entrance or a crater's part runs out."""
        t = s / self.length
        if self.ring:
            return smooth(0., RING_FADE, t) * smooth(0., RING_FADE, 1. - t)
        return 1. - smooth(.25, 1., t) if self.kind == "exit" else smooth(0., .75, t) if self.kind == "entrance" else 1.

    def width(self, s):
        """How wide the cliff is at `s`, of its full width."""
        return .06 + .94 * self.whole(s) ** .7

    def calm(self, s):
        """0 at a joint, 1 from JOINT tiles on."""
        d = min(s if self.starts else 9., self.length - s if self.ends else 9.)
        return smooth(0., JOINT, d)

    def place(self, s, r, z):
        (x, y), (tx, ty) = self.at(min(self.length, max(0., s)))
        over = s - min(self.length, max(0., s))  # beyond an open end: straight on
        return x + ty * r + tx * over, y - tx * r + ty * over, z

    def room(self, p):
        """Tiles from a point to the nearest joint, and to the corner of the cell the piece turns round."""
        out = min(((p[0] - x) * ix + (p[1] - y) * iy for (x, y), (ix, iy) in self.planes), default=9.)
        if self.kind in ("outer", "inner"):
            out = min(out, hypot(p[0] + 2., p[1] - (2. if self.kind == "outer" else -2.)) - (2. - CELL))
        return out

    def kept_in(self, p, margin=CLEAR):
        """The point, moved off the joints if it is nearer than `margin`."""
        x, y, z = p
        for _ in range(2):
            for (px, py), (ix, iy) in self.planes:
                d = (x - px) * ix + (y - py) * iy
                if d < margin:
                    x, y = x + ix * (margin - d), y + iy * (margin - d)
        return x, y, max(0., z)


# --- A piece --------------------------------------------------------------------------------------------------------

@dataclass
class Family:
    """One planet's cliffs. `profile`: the shared cross-section, (r, z) from the back's foot over the crest to the front's;
    `paint`: the swatch between each two of its points."""
    prefix: str                      # the prototype's name
    profile: tuple
    paint: tuple
    build: Callable                  # build(piece): all that is on the model
    height: tuple                    # least and most of a whole piece's highest point
    budget: int                      # triangles
    cap: str                         # the swatch of a cut end
    seeds: dict = field(default_factory=dict)  # piece -> a number for another shape of the same kind
    pieces: tuple = PIECES
    as_ground: tuple = ()            # by profile point: how much it is shaded as level ground (0 to 1)

    @property
    def material(self):
        # "cliff-": on the low ground, and wet like stone; "rock": no rust or worn paint (model_library.gd).
        return ("" if self.prefix.startswith("cliff-") else "cliff-") + self.prefix + "-rock"


class Piece(forge.Model):
    """A cliff piece being made. The body first (sweep), then what lies on it."""

    def __init__(self, family: Family, kind: str):
        super().__init__(f"{family.prefix}-{RING_PARTS[kind][0] if kind in RING_PARTS else kind}")
        self.family, self.kind, self.line = family, kind, Line(kind)
        self.rng = random.Random(f"{self.name}/{family.seeds.get(kind, 0)}")
        self.noise = Noise(self.name + str(family.seeds.get(kind, 0)))
        self.stations, self.rings = [], []

    # the body

    def sweep(self, steps, wear, soft=.5, period=1.1):
        """The cross-section swept along the line in `steps` steps. `wear(s, k, r, z)` gives point k its place there, faded
        out at the joints and, with the height, where the cliff runs out. `soft`: how rounded its shading is; `period`:
        tiles a swatch covers."""
        line, profile = self.line, self.family.profile
        inner = [i / steps for i in range(1, steps)]
        spots = [min(1., max(0., t + self.rng.uniform(-.3, .3) / steps)) for t in inner]
        a = JOINT if line.starts else 0.
        b = line.length - (JOINT if line.ends else 0.)
        self.stations = [0.] * (a > 0) + [a] + [a + (b - a) * t for t in spots] + [b] + [line.length] * (b < line.length)
        for s in self.stations:
            calm, whole = line.calm(s), line.whole(s)
            ring = []
            for k, (r, z) in enumerate(profile):
                if calm > 0.:
                    wr, wz = wear(s, k, r, z)
                    r, z = r + (wr - r) * calm, z + (wz - z) * calm
                if whole < 1.:
                    r, z = r * line.width(s), z * whole
                p = line.place(s, r, max(0., z) if 0 < k < len(profile) - 1 else 0.)
                ring.append(p if calm == 0. else line.kept_in(p, min(CLEAR, .3 * JOINT)))
            self.rings.append(ring)
        self._skin_body(soft, period)

    def _skin_body(self, soft, period):
        rings, m = self.rings, len(self.family.profile)
        count = len(rings)
        up = self.family.as_ground or (0.,) * m
        faces = {}
        shared = {}
        for i in range(count - 1):
            for k in range(m - 1):
                a, b, c, d = rings[i][k], rings[i][k + 1], rings[i + 1][k + 1], rings[i + 1][k]
                n = forge.cross(forge.sub(c, a), forge.sub(d, b))
                faces[i, k] = n
                for key in ((i, k), (i, k + 1), (i + 1, k + 1), (i + 1, k)):
                    shared[key] = forge.add(shared.get(key, forge.O), n)
        # A whole number of swatches there and back along the piece, so the picture goes on into the next one.
        along = 2 * max(1, round(self.line.length / period / 2)) / self.line.length
        run = [0.]
        for (r0, z0), (r1, z1) in zip(self.family.profile, self.family.profile[1:]):
            run.append(run[-1] + hypot(r1 - r0, z1 - z0))

        def normal(i, k, face):
            s = self.stations[i]
            if self.line.calm(s) == 0.:
                n = self._joint_normal(s, k)
            else:
                n = forge.unit(forge.add(forge.mul(forge.unit(face), 1. - soft), forge.mul(_unit(shared[i, k]), soft)))
            return forge.unit(forge.add(forge.mul(n, 1. - up[k]), forge.mul(forge.Z, up[k])))

        for (i, k), face in faces.items():
            corners = [(i, k), (i, k + 1), (i + 1, k + 1), (i + 1, k)]
            if _apart(rings[i][k], rings[i + 1][k + 1]) > _apart(rings[i][k + 1], rings[i + 1][k]):
                corners = corners[1:] + corners[:1]
            for tri in (corners[:3], (corners[0], corners[2], corners[3])):
                paint = self.paint(sum(self.stations[a] for a, _ in tri) / 3., sum(b for _, b in tri) / 3.)
                pts = [rings[a][b] for a, b in tri]
                n = forge.cross(forge.sub(pts[1], pts[0]), forge.sub(pts[2], pts[0]))
                if forge.dot(n, n) < 1e-12:
                    continue
                uv = [(_there_and_back(self.stations[a] * along), _there_and_back(run[b] / period + self.drift(self.stations[a]))) for a, b in tri]
                self.body.face(paint, pts, uv, [normal(a, b, n) for a, b in tri])
        for first, joined, ring in ((True, self.line.starts, rings[0]), (False, self.line.ends, rings[-1])):
            if joined:
                _, t = self.line.at(0. if first else self.line.length)
                out = (-t[0], -t[1], 0.) if first else (t[0], t[1], 0.)
                pts = list(ring) if first else ring[::-1]
                if _area(pts, out) < 0:
                    pts.reverse()
                for tri in forge.triangulate(pts, out):
                    self.body.face(self.family.cap, [pts[q] for q in tri], [(.2, .2), (.8, .2), (.5, .8)], [out] * 3)

    def paint(self, s, u):
        """The swatch of a triangle of the body whose middle is at (s, u). A family's build may put its own rule here."""
        return self.family.paint[int(u)]

    def drift(self, s):
        """How far the picture slides up or down the cliff at `s`, so its ledges don't run dead level."""
        return .45 * self.noise(s * 1.3, 90) * self.line.calm(s)

    def _joint_normal(self, s, k):
        """A joint's normal lies across the cliff and is the same on both of its sides."""
        profile = self.family.profile
        (r0, z0), (r1, z1) = profile[max(0, k - 1)], profile[min(len(profile) - 1, k + 1)]
        _, (tx, ty) = self.line.at(s)
        nr, nz = -(z1 - z0), r1 - r0
        return forge.unit((ty * nr, -tx * nr, nz))

    def on(self, s, u):
        """The body's surface at (s, u): the point and the way out of it."""
        i = min(len(self.stations) - 2, max(0, bisect_right(self.stations, s) - 1))
        a, b = self.stations[i], self.stations[i + 1]
        t = min(1., max(0., (s - a) / max(b - a, 1e-9)))
        last = len(self.family.profile) - 1
        if u < 0. or u > last:
            foot = between(self.rings[i][0 if u < 0. else last], self.rings[i + 1][0 if u < 0. else last], t)
            _, (tx, ty) = self.line.at(min(self.line.length, max(0., s)))
            out = u if u < 0. else u - last
            return (foot[0] + ty * out, foot[1] - tx * out, 0.), forge.Z
        k = min(last - 1, int(u))
        v = u - k
        p, q = self.rings[i], self.rings[i + 1]
        point = between(between(p[k], p[k + 1], v), between(q[k], q[k + 1], v), t)
        n = forge.cross(forge.sub(q[k + 1], p[k]), forge.sub(q[k], p[k + 1]))
        return point, _unit(n)

    def top(self, s, r):
        """How high the body is at (s, r), 0 on open ground."""
        if not 0. <= s <= self.line.length:
            return 0.
        (x, y), (tx, ty) = self.line.at(s)
        cut = [self.on(s, k)[0] for k in range(len(self.family.profile))]
        across = [(p[0] - x) * ty - (p[1] - y) * tx for p in cut]
        best = 0.
        for a, b, p, q in zip(across, across[1:], cut, cut[1:]):
            if min(a, b) <= r <= max(a, b) and a != b:
                best = max(best, p[2] + (q[2] - p[2]) * (r - a) / (b - a))
        return best

    def lying(self, s, r, sunk=.015):
        """The place at (s, r), on whatever is there."""
        return self.line.place(s, r, max(0., self.top(s, r) - sunk))

    def anywhere(self, beyond=0.):
        """A chance place along the piece, or up to `beyond` tiles past its open end."""
        return self.rng.uniform(0. if self.line.starts else -beyond, self.line.length + (0. if self.line.ends else beyond))

    # what lies on it

    def stone(self, at, size, paints, sides=5, flat=.7):
        """An angular stone: `paints` its shaded sides, its lit ones and its top. Left out where it would stick out."""
        if self.line.room(at) < size * 1.25 + CLEAR:
            return
        rng = self.rng
        turn, x, y, z = rng.uniform(0., tau), *at
        big = size > .11
        rows = ((0., 1.),) + (((.55, 1.06), (1., .52)) if big else ((1., .6),))
        rings = []
        for high, wide in rows:
            rings.append([(x + cos(turn + tau * i / sides) * size * wide * rng.uniform(.78, 1.15),
                           y + sin(turn + tau * i / sides) * size * wide * rng.uniform(.78, 1.15),
                           max(0., z + size * flat * (high * 1.35 * rng.uniform(.8, 1.2) - .12))) for i in range(sides)])
        for low, high in zip(rings, rings[1:]):
            for i in range(sides):
                j = (i + 1) % sides
                self.flat(paints[(i + (high is rings[-1])) % 2], [low[i], low[j], high[j], high[i]])
        self.flat(paints[2], rings[-1])

    def plate(self, at, way, size, thick, paints, sides=5):
        """A broken plate lying across `way`: `paints` its rim and its face. Left out as a stone is."""
        if self.line.room(at) < max(size) * 1.2 + CLEAR:
            return
        rng = self.rng
        u, v = forge.basis(forge.unit(way), forge.Y)
        turn = rng.uniform(0., tau)
        rim = []
        for i in range(sides):
            a = turn + tau * i / sides + rng.uniform(-.25, .25)
            d = forge.add(forge.mul(u, cos(a) * size[0] * rng.uniform(.7, 1.1)), forge.mul(v, sin(a) * size[1] * rng.uniform(.7, 1.1)))
            rim.append(forge.add(at, d))
        lift = forge.mul(forge.unit(way), thick)
        top = [_grounded(forge.add(forge.add(at, forge.mul(forge.sub(p, at), .9)), lift)) for p in rim]
        rim = [_grounded(p) for p in rim]
        for i in range(sides):
            j = (i + 1) % sides
            self.flat(paints[0], [rim[i], rim[j], top[j], top[i]])
        self.flat(paints[1], top)

    def flat(self, paint, points, span=.9):
        """A flat face of its own on a random patch of its swatch, `span` tiles a swatch; as triangles if it isn't level."""
        rng = self.rng
        n = forge.O
        for i in range(1, len(points) - 1):
            n = forge.add(n, forge.cross(forge.sub(points[i], points[0]), forge.sub(points[i + 1], points[0])))
        if forge.dot(n, n) < 1e-14:
            return
        u, v = forge.basis(forge.unit(n))
        flat = [(forge.dot(p, u) / span, forge.dot(p, v) / span) for p in points]
        lo = [min(c[i] for c in flat) for i in (0, 1)]
        wide = max(max(c[i] for c in flat) - lo[i] for i in (0, 1))
        shrink = 1. / max(1., wide)
        off = [rng.uniform(0., 1. - wide * shrink) for _ in (0, 1)]
        uv = [tuple((c[i] - lo[i]) * shrink + off[i] for i in (0, 1)) for c in flat]
        uv = [tuple(min(1., max(0., c)) for c in pair) for pair in uv]
        for i in range(1, len(points) - 1):
            tri = (0, i, i + 1)
            c = forge.cross(forge.sub(points[i], points[0]), forge.sub(points[i + 1], points[0]))
            if forge.dot(c, c) > 1e-12:
                self.body.face(paint, [points[q] for q in tri], [uv[q] for q in tri], [forge.unit(c)] * 3)

    def fold(self, spots, half, high, paint):
        """A thin raised fold along (s, u) places on the body, lying on it, pointed at both ends."""
        pts = [self.on(s, u) for s, u in spots]
        last = len(pts) - 1
        rows = []
        for i, (p, n) in enumerate(pts):
            along = _unit(forge.sub(pts[min(last, i + 1)][0], pts[max(0, i - 1)][0]))
            side = _unit(forge.cross(n, along))
            w = half * min(1., .25 + 2.2 * min(i, last - i) / max(1, last))
            h = high * min(1., .1 + 2.2 * min(i, last - i) / max(1, last))
            sunk = forge.add(p, forge.mul(n, -.012))
            rows.append([self.line.kept_in(q) for q in (forge.add(sunk, forge.mul(side, w)), forge.add(p, forge.mul(n, h)),
                                                        forge.add(sunk, forge.mul(side, -w)))])
        for a, b in zip(rows, rows[1:]):
            for k in (0, 1):
                self._outward(paint, [a[k], a[k + 1], b[k + 1], b[k]], pts[0][1])

    def _outward(self, paint, quad, way):
        n = _area_normal(quad)
        if forge.dot(n, way) < 0:
            quad = quad[::-1]
        self.flat(paint, quad)

    def tube(self, points, radii, paints, sides=4):
        """A root: a tube through `points`, thinner to its end, `paints` a swatch for each of its lengths."""
        points = [self.line.kept_in(p, r + CLEAR) for p, r in zip(points, radii)]
        kept = [0]
        for i in range(1, len(points)):
            if _apart(points[i], points[kept[-1]]) > .02:
                kept.append(i)
        if len(kept) < 3:
            return
        points, radii = [points[i] for i in kept], [radii[i] for i in kept]
        paints = [paints[min(i, len(paints) - 1)] for i in kept]
        ways = [forge.unit(forge.sub(b, a)) for a, b in zip(points, points[1:])]
        u, _ = forge.basis(ways[0])
        run, before = 0., None
        for i, p in enumerate(points):
            w = _unit(forge.add(ways[max(0, i - 1)], ways[min(i, len(ways) - 1)]))
            u = _unit(forge.sub(u, forge.mul(w, forge.dot(u, w))))
            v = forge.cross(w, u)
            spokes = [forge.add(forge.mul(u, cos(tau * j / sides)), forge.mul(v, sin(tau * j / sides))) for j in range(sides)]
            ring = [forge.add(p, forge.mul(d, radii[i])) for d in spokes]
            if before is not None:
                run += _apart(points[i - 1], p)
                (old, was), last = before, i == len(points) - 1
                for j in range(sides):
                    q = (j + 1) % sides
                    v0, v1 = _there_and_back((run - _apart(points[i - 1], p)) / .8), _there_and_back(run / .8)
                    if last:
                        self._tri(paints[i - 1], [old[j], old[q], p], [(v0, j / sides), (v0, (j + 1) / sides), (v1, (j + .5) / sides)],
                                  [was[j], was[q], w])
                        continue
                    uv = [(v0, j / sides), (v0, (j + 1) / sides), (v1, (j + 1) / sides), (v1, j / sides)]
                    pts, ns = [old[j], old[q], ring[q], ring[j]], [was[j], was[q], spokes[q], spokes[j]]
                    for tri in ((0, 1, 2), (0, 2, 3)):
                        self._tri(paints[i - 1], [pts[t] for t in tri], [uv[t] for t in tri], [ns[t] for t in tri])
            before = ring, spokes

    def _tri(self, paint, pts, uv, normals):
        c = forge.cross(forge.sub(pts[1], pts[0]), forge.sub(pts[2], pts[0]))
        if forge.dot(c, c) > 1e-14:
            self.body.face(paint, [_grounded(p, -.05) for p in pts], uv, normals)

    # the file

    def triangles(self):
        return sum(len(i) for part in self.parts for _, i in part.groups.values()) // 3

    def points(self):
        """Every corner as Godot has it: x east, y up, z south."""
        return [v[0] for part in self.parts for vertices, _ in part.groups.values() for v in vertices]

    def swatches(self):
        names = list(finish.PALETTE)
        return {names[_index(v[2])] for part in self.parts for vertices, _ in part.groups.values() for v in vertices}

    def save(self, path):
        for part in self.parts:
            for key, (vertices, order) in list(part.groups.items()):
                part.groups[key] = _once(vertices, order)
        super().save(path)
        path = Path(path)
        raw = path.read_bytes()
        size = struct.unpack_from("<I", raw, 12)[0]
        doc = json.loads(raw[20:20 + size])
        assert [m["name"] for m in doc["materials"]] == ["alloy"], self.name
        doc["materials"][0]["name"] = self.family.material
        text = json.dumps(doc, separators=(",", ":"), allow_nan=False).encode()
        text += b" " * (-len(text) % 4)
        rest = raw[20 + size:]
        path.write_bytes(struct.pack("<4sIIII", b"glTF", 2, 20 + len(text) + len(rest), len(text), 0x4e4f534a) + text + rest)


def _unit(v):
    size = sqrt(forge.dot(v, v))
    return forge.mul(v, 1. / size) if size > 1e-9 else forge.Z


def _apart(a, b):
    d = forge.sub(a, b)
    return sqrt(forge.dot(d, d))


def _area_normal(points):
    n = forge.O
    for i in range(1, len(points) - 1):
        n = forge.add(n, forge.cross(forge.sub(points[i], points[0]), forge.sub(points[i + 1], points[0])))
    return n


def _area(points, way):
    return forge.dot(_area_normal(points), way)


def _grounded(p, least=0.):
    return p[0], p[1], max(least, p[2])


def _there_and_back(x):
    """A swatch laid end to end, every second one turned round, so its picture goes on without a seam."""
    return abs(x % 2. - 1.)


def _index(uv):
    return int(finish.GRID * uv[0]) + finish.GRID * int(finish.GRID * uv[1])


def _once(vertices, order):
    """The same corners, each kept once."""
    seen, out = {}, []
    for v in vertices:
        key = tuple(round(c, 6) for part in v for c in part)
        if key not in seen:
            seen[key] = len(out)
            out.append(v)
    keys = [seen[tuple(round(c, 6) for part in v for c in part)] for v in vertices]
    return out, [keys[i] for i in order]


# --- Checks (as client/tests/model_packs_test.gd _planet_cliffs() reads the files) ----------------------------------

def edges(kind):
    """[tiles in from the edge, tiles towards the low ground] of a Godot point, for each edge a piece is joined at."""
    if kind in RING_PARTS:
        return {}
    out = {} if kind == "entrance" else {"start": lambda p: (p[0] + 2., p[2])}
    if kind in ("sides", "entrance"):
        out["end"] = lambda p: (2. - p[0], p[2])
    elif kind != "exit":
        sign = 1. if kind == "outer" else -1.
        out["end"] = lambda p: (2. + sign * p[2], sign * p[0])
    return out


def seen_from_above(piece, grain=.02):
    """How much of a piece's outline from straight above each swatch covers, as a share."""
    names = list(finish.PALETTE)
    tris = [([vertices[i][0] for i in order[t:t + 3]], names[_index(vertices[order[t]][2])])
            for part in piece.parts for vertices, order in part.groups.values() for t in range(0, len(order), 3)]
    size = int(16 / grain)
    height, paint = np.full((size, size), -9.), np.full((size, size), -1)
    kinds = sorted({name for _, name in tris})
    for (a, b, c), name in tris:
        den = (b[2] - c[2]) * (a[0] - c[0]) + (c[0] - b[0]) * (a[2] - c[2])
        if abs(den) < 1e-9:
            continue
        x0, x1 = (int((f(p[0] for p in (a, b, c)) + 8.) / grain) for f in (min, max))
        y0, y1 = (int((f(p[2] for p in (a, b, c)) + 8.) / grain) for f in (min, max))
        ys, xs = np.mgrid[y0:y1 + 2, x0:x1 + 2]
        px, py = xs * grain - 8., ys * grain - 8.
        u = ((b[2] - c[2]) * (px - c[0]) + (c[0] - b[0]) * (py - c[2])) / den
        v = ((c[2] - a[2]) * (px - c[0]) + (a[0] - c[0]) * (py - c[2])) / den
        z = u * a[1] + v * b[1] + (1. - u - v) * c[1]
        hit = (u >= 0) & (v >= 0) & (u + v <= 1) & (z > height[ys, xs])
        height[ys[hit], xs[hit]] = z[hit]
        paint[ys[hit], xs[hit]] = kinds.index(name)
    whole = max(1, int((paint >= 0).sum()))
    return {name: float((paint == i).sum()) / whole for i, name in enumerate(kinds)}


def ring_heights(pieces):
    """How high a crater's wall is, by whole 5 degrees clockwise from north: {part: {degrees: tiles}}, eight parts."""
    out = {}
    for piece in pieces:
        x, y = piece.line.middle
        for turned in (0, 180):
            heights = out[f"{piece.kind}+{turned}"] = {}
            for p in piece.points():
                # (the highest within half a tile of the ring's own line: its crest, no stone beside it)
                a, b = (p[0] + x) / RING, (y - p[2]) / (RING * RING_FLAT)
                if abs(hypot(a, b) - 1.) < .12:
                    at = round((degrees(atan2(a, b)) + turned) / 5.) * 5 % 360
                    heights[at] = max(heights.get(at, 0.), p[1])
    return out


def check_ring(pieces):
    """A crater's parts: whole they make a wall that is nowhere open, each one runs out at both ends, and where one is left
    out its neighbours all but meet."""
    parts = ring_heights(pieces)
    assert len(parts) == 8, parts.keys()
    wall = [max(part.get(at, 0.) for part in parts.values()) for at in range(0, 360, 5)]
    assert min(wall) >= .8, f"the ring is only {min(wall):.2f} tiles high at {5 * wall.index(min(wall))} degrees"
    gaps = []
    for name, part in parts.items():
        middle = RING_PARTS[name.split("+")[0]][1] + int(name.split("+")[1])
        ends = [part.get(round(middle + side * 40.) // 5 * 5 % 360, 0.) for side in (-1, 1)]
        assert max(ends) <= .5, f"{name} is still {max(ends):.2f} tiles high at its end"
        left = [max(other.get(at, 0.) for key, other in parts.items() if key != name) for at in range(0, 360, 5)]
        gaps.append(5 * sum(h < .25 for h in left))
        assert gaps[-1] <= 30, f"without {name} the ring is open for {gaps[-1]} degrees"
    return [f"{'the whole ring':<28} {min(wall):.2f} to {max(wall):.2f} high, open for {max(gaps)} degrees at most without one part"]


def check(pieces):
    """The contract, the heights, the triangles and one picture for all of a family's pieces. Raises, or returns lines."""
    lines, joints, pictures = [], {}, set()
    for piece in pieces:
        family, points = piece.family, piece.points()
        for name, seen in edges(piece.kind).items():
            at = [(*seen(p), p[1]) for p in points]
            past = -min(a[0] for a in at)
            assert past < .005, f"{piece.name} {name}: {past:.3f} past its edge"
            section = tuple(sorted({(round(r, 2) + 0., round(y, 2) + 0.) for d, r, y in at if abs(d) < .002}))
            assert len(section) == len(family.profile), f"{piece.name} {name}: {len(section)} points at its edge: {section}"
            joints.setdefault(section, []).append(piece.name + " " + name)
        low, high = min(p[1] for p in points), max(p[1] for p in points)
        assert low >= -.08, f"{piece.name}: {low:.3f} under the ground"
        assert family.height[0] <= high <= family.height[1], f"{piece.name}: {high:.2f} tiles high, not {family.height}"
        assert piece.triangles() <= family.budget, f"{piece.name}: {piece.triangles()} triangles, more than {family.budget}"
        pictures.add(tuple(sorted(piece.swatches())))
        wide = [seen(p)[1] for seen in list(edges(piece.kind).values())[:1] for p in points] if piece.kind == "sides" else []
        lines.append(f"{piece.name:<28} {piece.triangles():5d} triangles, {high:.2f} high"
                     + (f", {min(wide):.2f} to {max(wide):.2f} across" if wide else ""))
    ring = [piece for piece in pieces if piece.line.ring]
    if ring:
        lines += check_ring(ring)
    assert len(joints) == (len(ring) < len(pieces)), f"cross-sections differ: {joints}"
    assert len(pictures) == 1, f"pictures differ, so each piece would load its own: {pictures}"
    return lines


def make(family: Family):
    out = []
    for kind in family.pieces:
        piece = Piece(family, kind)
        family.build(piece)
        out.append(piece)
    return out


def main(doc, families: dict[str, Family]):
    parser = argparse.ArgumentParser(description=doc, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, default=OUT, help="where the .glb files go (default: the Placeholders pack)")
    parser.add_argument("--check", action="store_true", help="only check, write nothing")
    if len(families) > 1:
        parser.add_argument("--family", choices=families, help="only these (default: all)")
    args = parser.parse_args()
    for name, family in families.items():
        if getattr(args, "family", None) not in (None, name):
            continue
        pieces = make(family)
        print("\n".join(check(pieces)))
        if not args.check:
            for piece in pieces:
                piece.save(args.out / (piece.name + ".glb"))
