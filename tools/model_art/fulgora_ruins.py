"""Fulgora's big ruins, and the clay kit all its ruins are built from (fulgora_ruins_more.py has the smaller ones).

Our own shapes after Factorio's kinds: dark red-brown clay laid in irregular stones, cracked shells, round towers,
green and pink plates, torn grey pipes. Z-up tile coordinates (+X east, +Y north), saved ground-centred with -Z north.
A kind's shapes are `<name>.glb`, `<name>-1.glb`...: the client gives each ruin on the map one of them by its place.

  fulgoran-ruin-vault       a pit in a broken ring wall, the great dome's shell, a terrace with its tower, a domed machine
  fulgoran-ruin-attractor   the old lightning pylon
  fulgoran-ruin-stonehenge  the gatehouse with its two horns of pipe; -1 the broken fin
  fulgoran-ruin-colossal    the domed machine; -1 the windowed tower on its terrace
  fulgoran-ruin-huge        the slotted tower; -1 the spiked dome; -2 the chimney; -3 the basin

  python tools/model_art/fulgora_ruins.py <out dir>
"""
from functools import lru_cache
from io import BytesIO
from math import atan2, cos, pi, radians, sin, sqrt, tau
from pathlib import Path
import random
import zlib

import numpy as np
from PIL import Image

import finish
from forge import GLB, Model, O, X, Y, Z, add, basis, cross, dot, mul, rotate, sub, unit

ROOT = Path(__file__).resolve().parents[2]
PACK = ROOT / "model-packs" / "foundry"

# Triangles at most, as tools/models/specs.py has them.
BUDGET = 8000
BUDGETS = {"fulgoran-ruin-vault": 20000}


def _lerp(a, b, t):
    return tuple(x + (y - x) * t for x, y in zip(a, b))


def _dist(a, b):
    return sqrt((a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2 + (a[2] - b[2]) ** 2)


def _clamp(v, lo, hi):
    return lo if v < lo else (hi if v > hi else v)


# ---------------------------------------------------------------------------
# The clay kit: cracked shells, towers, rubble and pits, and the one page of colours all of it is painted from
# ---------------------------------------------------------------------------

# Colour (sRGB, before light), metallic, roughness, how the swatch is painted (_clay_page). Measured on Factorio's
# ruins: the vault's mean is 59, 37, 31, its brightest tenth 135, 88, 75; the towers' lit sides 150, 95, 80.
CLAY = {
    "ruin_sun": ((124, 75, 61), 0.0, .90, "stone"),
    "ruin_a": ((94, 55, 44), 0.0, .92, "stone"),
    "ruin_b": ((76, 44, 35), 0.0, .92, "stone"),
    "ruin_c": ((59, 33, 27), 0.0, .93, "stone"),
    "ruin_inner": ((39, 23, 18), 0.0, .95, "stone"),
    "ruin_deep": ((24, 15, 13), 0.0, .97, "stone"),
    "ruin_core": ((104, 62, 49), 0.0, .94, "stone"),
    "ruin_brick": ((89, 53, 42), 0.0, .92, "brick"),
    "ruin_soil": ((46, 27, 22), 0.0, .97, "soil"),
    "ruin_void": ((9, 7, 7), 0.0, .98, "soil"),
    "ruin_green": ((62, 71, 59), .18, .62, "plate"),
    "ruin_pink": ((90, 61, 61), .16, .60, "plate"),
    "ruin_dark": ((46, 48, 43), .28, .66, "plate"),
    "ruin_pipe": ((69, 66, 67), .42, .50, "metal"),
    "ruin_iron": ((50, 46, 45), .46, .60, "metal"),
    "ruin_holes": ((84, 59, 57), .20, .62, "holes"),
}
PIT_FLOOR = .05  # the pits' dark floor lies this high over the ground, which goes on under it
CLAY_TONES = ("ruin_a", "ruin_b", "ruin_a", "ruin_c", "ruin_b", "ruin_core")
LIT = ("ruin_sun", "ruin_core", "ruin_a", "ruin_core", "ruin_a", "ruin_sun", "ruin_b")  # the towers stand in the light
WORN = ("ruin_a", "ruin_b", "ruin_core", "ruin_a", "ruin_c", "ruin_b", "ruin_sun")  # the small ones less
# forge.Part.face asks finish.py where a swatch lies: these get places of their own there, behind its own.
finish.PALETTE.update({name: ("%02x%02x%02x" % rgb, metal, rough) for name, (rgb, metal, rough, _) in CLAY.items()})


@lru_cache(maxsize=1)
def _clay_page():
    """The kit's 4 x 4 page: base colour, occlusion-roughness-metal and normals, as JPEG. Every ruin carries the same
    bytes, so the client keeps one copy for all of them (model_textures.gd)."""
    n, pad = finish.N, finish.PAD
    pages = [np.zeros((4 * n, 4 * n, 3)) for _ in range(3)]
    y, x = np.mgrid[0:n, 0:n].astype(float)
    i, j = (x - pad) / (n - 2 * pad), (y - pad) / (n - 2 * pad)

    def smooth(a, b, t):
        t = np.clip((t - a) / (b - a), 0.0, 1.0)
        return t * t * (3.0 - 2.0 * t)

    for index, (name, (rgb, metal, rough, kind)) in enumerate(CLAY.items()):
        rng = np.random.default_rng(zlib.crc32(name.encode()))

        def noise(cells):
            grid = rng.random((cells, cells)).astype(np.float32)
            return np.asarray(Image.fromarray(grid).resize((n, n), Image.Resampling.BICUBIC), dtype=float) - .5

        cloud, mottle, grit = noise(5), noise(17), noise(64)
        away = 2.0 * np.hypot(i - .5, j - .5)  # 0 in a stone's middle, 1 on its joint
        shade = 1.0 + .20 * cloud + .16 * mottle + .13 * grit
        relief = .9 * mottle + .7 * grit
        dark = np.zeros((n, n))
        colour = np.empty((n, n, 3))
        colour[:] = rgb
        gloss = np.full((n, n), rough)
        steel = np.full((n, n), metal)
        if kind in ("stone", "brick"):
            if kind == "brick":
                away = 2.0 * np.maximum(abs(i - .5), abs(j - .5))
            joint = smooth(.80, .99, away + .10 * mottle)
            pits = smooth(.36, .50, noise(29)) * smooth(.0, .2, noise(5))
            cracks = smooth(.020, .004, abs(noise(6) + .35 * noise(13))) * smooth(-.10, .12, noise(4))
            dark = np.clip(.86 * joint + .42 * pits + .55 * cracks, 0.0, .93)
            worn = smooth(.55, .80, away) * (1.0 - joint)
            shade += .13 * worn
            relief += -3.4 * joint - 1.5 * pits - 1.7 * cracks
        elif kind == "soil":
            pits = smooth(.05, .30, mottle)
            dark = .55 * pits
            shade += .3 * grit
            relief += 1.6 * mottle
        else:
            # Verdigris with patches of pink oxide on it, and the seam round a plate.
            bloom = smooth(-.12, .34, .8 * noise(11) + .7 * mottle + .4 * grit) if kind == "plate" else smooth(.12, .30, noise(9)) * .6
            other = {"ruin_green": (112, 68, 72), "ruin_pink": (66, 70, 60)}.get(name, (78, 58, 54))
            colour += (np.array(other, dtype=float) - colour) * (.62 * bloom)[..., None]
            dark = .82 * smooth(.86, 1.0, away + .05 * mottle) if kind == "plate" else dark
            relief += -2.2 * dark
            gloss += .10 * bloom + .10 * mottle
            steel *= 1.0 - .7 * bloom
            if kind == "holes":
                u, v = (i * 3.0) % 1.0, (j * 3.0) % 1.0
                hole = smooth(.33, .27, np.hypot(u - .5, v - .5))
                dark = .96 * hole
                relief += -3.0 * hole
        colour = colour * shade[..., None]
        colour += (np.array((20, 12, 10), dtype=float) - colour) * dark[..., None]
        orm = np.stack((1.0 - .55 * dark, np.clip(gloss + .05 * grit, .2, 1.0), steel * (1.0 - dark)), axis=2)
        height = np.pad(relief, 1, mode="edge")
        slope = .55
        gx, gy = (height[1:-1, :-2] - height[1:-1, 2:]) * slope, (height[2:, 1:-1] - height[:-2, 1:-1]) * slope
        flat = np.stack((gx, gy, np.ones((n, n))), axis=2)
        flat /= np.linalg.norm(flat, axis=2, keepdims=True)
        at = np.s_[index // 4 * n:(index // 4 + 1) * n, index % 4 * n:(index % 4 + 1) * n]
        for page, cell in zip(pages, (colour, 255.0 * orm, 127.5 + 127.5 * flat)):
            page[at] = cell
    result = []
    for page in pages:
        stream = BytesIO()
        Image.fromarray(np.clip(np.rint(page), 0, 255).astype(np.uint8)).save(stream, "JPEG", quality=88, subsampling=0)
        result.append(stream.getvalue())
    return result


class _ClayFile(GLB):
    """forge.py's writer with the kit's page in place of finish.py's."""

    def __init__(self):
        names = list(finish.PALETTE)
        self.swatches = {names.index(name): i for i, name in enumerate(CLAY)}
        self.data = bytearray()
        self.doc = {k: [] for k in ("nodes", "meshes", "accessors", "bufferViews", "materials", "textures", "images")}
        self.doc.update(asset={"version": "2.0", "generator": "Zenith Foundry"}, scene=0, scenes=[{"nodes": []}])
        self.clip = {"name": "working", "channels": [], "samplers": []}
        for i, picture in enumerate(_clay_page()):
            self.doc["images"].append(dict(bufferView=self.buffer(picture), mimeType="image/jpeg"))
            self.doc["textures"].append(dict(source=i))


class ClayModel(Model):
    """A ruin of the clay kit: one still part, its occlusion baked."""

    def __init__(self, name):
        super().__init__(name, bake_ao=True)

    def save(self, path):
        """A decorative's name starts with its folder, decoratives/, which is made here."""
        out = _ClayFile()
        for part in self.parts:
            out.part(part, None, 0, self.bake_ao)
        Path(path).parent.mkdir(parents=True, exist_ok=True)
        out.save(Path(path))


def _put(p, mat, points, normals, uv):
    """One face, turned the way its normals point and left out where it has no area (a cell the ground cuts, a dome's top)."""
    kept = [i for i in range(len(points)) if _dist(points[i], points[i - 1]) > 1e-4]
    if len(kept) < 3:
        return
    points, normals, uv = ([seq[i] for i in kept] for seq in (points, normals, uv))
    for i in range(2, len(points)):
        n = cross(sub(points[i - 1], points[0]), sub(points[i], points[0]))
        if dot(n, n) < 1e-12:
            return
    if dot(n, tuple(map(sum, zip(*normals)))) < 0:
        points, normals, uv = points[::-1], normals[::-1], uv[::-1]
    p.face(mat, points, uv, normals)


def _blend(a, ka, b, kb):
    v = add(mul(a, ka), mul(b, kb))
    return unit(v) if dot(v, v) > 1e-9 else a


def _lens(p, mat, loop, middle, normal, rng, soft=.75, reach=.495):
    """A stone seen from outside: a fan from its raised middle, dark towards the joint round it (the swatches are
    painted in circles), its corners' normals leaning out, so it looks round. `reach`: how near its swatch's dark rim it comes (.495: all)."""
    turn = rng.uniform(0, tau)
    n = len(loop)
    total = [0.0]
    for i in range(n):
        total.append(total[-1] + _dist(loop[i], loop[(i + 1) % n]))
    if total[-1] < 1e-3:
        return
    rim = [turn + tau * s / total[-1] for s in total]
    uv = [(.5 + reach * cos(a), .5 + reach * sin(a)) for a in rim]
    lean = []
    for q in loop:
        out = sub(q, middle)
        out = sub(out, mul(normal, dot(out, normal)))
        lean.append(_blend(normal, 1.0, unit(out), soft) if dot(out, out) > 1e-9 else normal)
    for i in range(n):
        k = (i + 1) % n
        _put(p, mat, [middle, loop[i], loop[k]], [normal, lean[i], lean[k]], [(.5, .5), uv[i], uv[i + 1]])


class Shell:
    """Masonry on a curved surface: courses of irregular stones, each sharing its joints with the ones beside it, so
    there is no gap and no second surface behind. `at(u, v, w)` gives the point: u round the surface (or along it),
    counterclockwise from above, v from the foot up, w tiles out of it. `keep(u, v)` says which stones still stand."""

    def __init__(self, at, around, courses, rng, *, closed=True, jitter=.30, levels=None, merge=.14):
        self.at, self.rng, self.closed = at, rng, closed
        self.count, self.courses = 2 * around, courses
        levels = levels or [i / courses for i in range(courses + 1)]
        self.knots = {}
        for j in range(courses + 1):
            free = 0 < j < courses
            step = min(levels[j] - levels[j - 1] if j else 1.0, levels[j + 1] - levels[j] if j < courses else 1.0)
            for k in range(self.count + (0 if closed else 1)):
                side = closed or 0 < k < self.count
                self.knots[k, j] = (rng.uniform(-jitter, jitter) / self.count if side else 0.0,
                                    levels[j] + (rng.uniform(-jitter, jitter) * step if free else 0.0))
        self.cells = []
        for j in range(courses):
            marks = [(j % 2) + 2 * i for i in range(around + 1)]
            if not closed and j % 2:
                marks = [0] + marks[:-1] + [self.count]
            row = [[a, b] for a, b in zip(marks, marks[1:])]
            i = 0
            while i < len(row) - 1:
                if rng.random() < merge:
                    row[i][1] = row.pop(i + 1)[1]
                i += 1
            for a, b in row:
                self.cells.append(tuple([(k, j) for k in range(a, b + 1)] + [(k, j + 1) for k in range(b, a - 1, -1)]))

    def uv(self, knot):
        k, j = knot
        off, v = self.knots[k % self.count if self.closed else k, j]
        return k / self.count + off, v

    def point(self, knot, w=0.0):
        return self.at(*self.uv(knot), w)

    def key(self, knot):
        return (knot[0] % self.count if self.closed else knot[0], knot[1])

    def normal(self, u, v):
        return unit(sub(self.at(u, v, .05), self.at(u, v, 0.0)))

    def ring(self, j, w=0.0):
        """Course line j's points, counterclockwise from above."""
        return [self.point((k, j), w) for k in range(self.count + (0 if self.closed else 1))]

    def draw(self, p, tones=CLAY_TONES, *, keep=None, wall=0.0, inner="ruin_inner", rim="ruin_core", puff=.035,
             groove=0.0, foot=False):
        """`wall`: how thick it is: with one, the inside is laid too and the broken edges show their stones. `groove`:
        how far a stone's face stands back from its joints (0: it only bulges, a third of the triangles)."""
        rng = self.rng
        edges = {}
        for cell in self.cells:
            spots = [self.uv(q) for q in cell]
            u, v = (sum(s[i] for s in spots) / len(spots) for i in (0, 1))
            if keep and not keep(u % 1.0 if self.closed else u, v):
                continue
            loop = [self.at(*s, 0.0) for s in spots]
            n = self.normal(u, v)
            tone = tones(u, v) if callable(tones) else rng.choice(tones)
            middle = self.at(u, v, puff * rng.uniform(.6, 1.5))
            if groove:
                inset = []
                for s, q in zip(spots, loop):
                    t = min(.40, groove / max(1e-3, _dist(q, middle)))
                    inset.append(self.at(s[0] + (u - s[0]) * t, s[1] + (v - s[1]) * t, puff * .8))
                self._sides(p, tone, loop, inset, middle, n)
                _lens(p, tone, inset, middle, n, rng, .30, .40)
            else:
                _lens(p, tone, loop, middle, n, rng)
            if wall:
                back = [self.at(*s, -wall) for s in spots][::-1]
                _lens(p, inner(u, v) if callable(inner) else inner, back, self.at(u, v, -wall - puff * .5), mul(n, -1), rng)
                centre = self.at(u, v, 0.0)
                for a, b in zip(cell, cell[1:] + cell[:1]):
                    ka, kb = self.key(a), self.key(b)
                    if (kb, ka) in edges:
                        del edges[kb, ka]
                    else:
                        edges[ka, kb] = (a, b, centre)
        for a, b, centre in edges.values():
            if a[1] == b[1] == 0 and not foot:
                continue
            self._edge(p, rim(*self.uv(a)) if callable(rim) else rim, a, b, centre, wall)

    def _sides(self, p, tone, loop, inset, middle, n):
        for i in range(len(loop)):
            k = (i + 1) % len(loop)
            a, b = (_blend(unit(sub(q, middle)), .8, n, .5) for q in (loop[i], loop[k]))
            _put(p, tone, [loop[i], loop[k], inset[k], inset[i]], [a, b, _blend(a, .3, n, 1.0), _blend(b, .3, n, 1.0)],
                 [(.02, .5), (.02, .45), (.11, .45), (.11, .5)])

    def _edge(self, p, mat, a, b, centre, wall):
        quad = [self.point(a), self.point(b), self.point(b, -wall), self.point(a, -wall)]
        mid = mul(add(add(quad[0], quad[1]), add(quad[2], quad[3])), .25)
        n = cross(sub(quad[2], quad[0]), sub(quad[3], quad[1]))
        if dot(n, n) < 1e-10:
            return
        n = unit(n)
        if dot(n, sub(mul(add(quad[0], quad[1]), .5), centre)) < 0:
            quad.reverse()
            n = mul(n, -1)
        _lens(p, mat, quad, add(mid, mul(n, .16 * wall + .02)), n, self.rng)


def _profile(points):
    """(radius, height) at v along a polyline, by its length."""
    marks = [0.0]
    for a, b in zip(points, points[1:]):
        marks.append(marks[-1] + sqrt((a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2))

    def at(v):
        t = v * marks[-1]
        for i in range(len(points) - 1):
            if t <= marks[i + 1] or i == len(points) - 2:
                return _lerp(points[i], points[i + 1], (t - marks[i]) / max(1e-9, marks[i + 1] - marks[i]))
    return at


def _toward(way):
    """The turn that lays an upright body along `way`."""
    way = unit(way)
    e, f = basis(way) if abs(way[2]) < .9999 else (X, Y)
    return lambda q: add(add(mul(e, q[0]), mul(f, q[1])), mul(way, q[2]))


def _dome(radius, rise, low=0.0, high=1.0):
    """The profile of a dome `rise` high over a foot `radius` wide, from share `low` to `high` of the quarter turn."""
    def at(v):
        a = .5 * pi * (low + (high - low) * v)
        return radius * cos(a), rise * sin(a)
    return at


def _round(centre, profile, *, start=0.0, span=tau, squash=1.0, lean=(0.0, 0.0), move=None, shape=None, floor=-.03):
    """A surface turned about an upright axis: `profile(v)` gives radius and height, `squash` narrows it north-south,
    `lean` moves it sideways by its height, `move` turns the finished point (a fallen tower), `shape(angle)` widens the
    circle to another plan."""
    def at(u, v, w):
        (r0, z0), (r1, z1), (r, z) = profile(v - .004), profile(v + .004), profile(v)
        dr, dz = r1 - r0, z1 - z0
        size = sqrt(dr * dr + dz * dz) or 1.0
        r, z = r + w * dz / size, z - w * dr / size
        a = start + span * u
        if shape:
            r *= shape(a)
        q = (r * cos(a) + lean[0] * z, r * sin(a) * squash + lean[1] * z, z)
        if move:
            q = move(q)
        q = add(centre, q)
        return (q[0], q[1], max(floor, q[2]))
    return at


def _curve(points, steps=8):
    """A smooth line through the points (Catmull-Rom)."""
    if len(points) == 2:
        return [_lerp(points[0], points[1], i / steps) for i in range(steps + 1)]
    ends = [sub(mul(points[0], 2), points[1]), *points, sub(mul(points[-1], 2), points[-2])]
    out = []
    for a, b, c, d in zip(ends, ends[1:], ends[2:], ends[3:]):
        for i in range(steps):
            t = i / steps
            out.append(tuple(.5 * (2 * q + (r - o) * t + (2 * o - 5 * q + 4 * r - s) * t * t
                                   + (3 * q - o - 3 * r + s) * t ** 3) for o, q, r, s in zip(a, b, c, d)))
    return out + [points[-1]]


def _limb(points, radii, *, side=X, floor=-.03):
    """A thick limb along a line (an arch, a leaning tower): `radii(v)` gives its half widths across: towards `side`
    and square to it."""
    line = _curve(points, 10)
    marks = [0.0]
    for a, b in zip(line, line[1:]):
        marks.append(marks[-1] + _dist(a, b))

    def at(u, v, w):
        t = _clamp(v, 0.0, 1.0) * marks[-1]
        i = 0
        while i < len(line) - 2 and t > marks[i + 1]:
            i += 1
        centre = _lerp(line[i], line[i + 1], (t - marks[i]) / max(1e-9, marks[i + 1] - marks[i]))
        ahead = unit(sub(line[min(len(line) - 1, i + 2)], line[max(0, i - 1)]))
        e = unit(sub(side, mul(ahead, dot(side, ahead))))
        f = cross(ahead, e)
        rx, ry = radii(v)
        a = tau * u
        q = add(centre, add(mul(e, (rx + w) * cos(a)), mul(f, (ry + w) * sin(a))))
        return (q[0], q[1], max(floor, q[2]))
    return at


def _disc(p, mat, loop, rng, *, up=Z, rise=0.0, seams=False):
    """A flat or domed floor inside a ring of points, counterclockwise seen from `up`."""
    middle = add(mul(tuple(map(sum, zip(*loop))), 1.0 / len(loop)), mul(up, rise))
    if seams:
        _lens(p, mat, loop, middle, up, rng, .2)
        return
    size = max(_dist(q, middle) for q in loop) * 2.05
    e, f = basis(up)
    uv = [(.5 + dot(sub(q, middle), e) / size, .5 + dot(sub(q, middle), f) / size) for q in loop]
    for i in range(len(loop)):
        k = (i + 1) % len(loop)
        _put(p, mat, [middle, loop[i], loop[k]], [up] * 3, [(.5, .5), uv[i], uv[k]])


def _stone(p, mat, centre, size, rng, rot=O, jitter=.16, floor=-.03, foot=True):
    """A loose stone: a knocked-about brick with round shading, 12 triangles (10 without its underside)."""
    corners = []
    for s in ((-1, -1, -1), (1, -1, -1), (1, 1, -1), (-1, 1, -1), (-1, -1, 1), (1, -1, 1), (1, 1, 1), (-1, 1, 1)):
        q = tuple(.5 * d * (c * (1.0 - (.12 if s[2] > 0 and i < 2 else 0.0)) + rng.uniform(-jitter, jitter))
                  for i, (c, d) in enumerate(zip(s, size)))
        q = add(centre, rotate(q, rot))
        corners.append((q[0], q[1], max(floor, q[2])))
    middle = mul(tuple(map(sum, zip(*corners))), .125)
    for face in ((4, 5, 6, 7), (0, 1, 5, 4), (1, 2, 6, 5), (2, 3, 7, 6), (3, 0, 4, 7), (3, 2, 1, 0))[:6 if foot else 5]:
        quad = [corners[i] for i in face]
        n = cross(sub(quad[2], quad[0]), sub(quad[3], quad[1]))
        if dot(n, n) < 1e-10:
            continue
        n = unit(n)
        _put(p, mat, quad, [_blend(n, 1.0, unit(sub(q, middle)), .55) for q in quad],
             [(.21, .21), (.79, .21), (.79, .79), (.21, .79)])


def _pebble(p, mat, centre, size, rng, rot=O, jitter=.10, floor=-.03, fine=False, mid=False):
    """A worn block: a brick whose six sides bulge and whose edges are rubbed round, 24 triangles (`mid`: 48, `fine`: 144)."""
    grid = 2 if fine or mid else 1
    half = mul(size, .5)
    wild = [[rng.uniform(-jitter, jitter) for _ in range(3)] for _ in range(8)]

    def at(q):
        """A point of the unit cube's skin, blown up towards a ball and knocked about like the corners round it."""
        ball = unit(q)
        round_ = [c * .60 + s * 1.20 * .40 for c, s in zip(q, ball)]
        for i, knock in enumerate(wild):
            w = 1.0
            for axis in range(3):
                w *= .5 * (1.0 + q[axis] * (1 if i >> axis & 1 else -1))
            round_ = [c + w * k for c, k in zip(round_, knock)]
        v = add(centre, rotate(tuple(c * h for c, h in zip(round_, half)), rot))
        return (v[0], v[1], max(floor, v[2]))

    for axis in range(3):
        for side in (-1, 1):
            def place(a, c):
                q = [0.0, 0.0, 0.0]
                q[axis], q[(axis + 1) % 3], q[(axis + 2) % 3] = side, a * side, c
                return tuple(q)
            steps = [-1.0 + 2.0 * k / grid for k in range(grid + 1)]
            loop = ([(s, -1.0) for s in steps[:-1]] + [(1.0, s) for s in steps[:-1]]
                    + [(-s, 1.0) for s in steps[:-1]] + [(-1.0, -s) for s in steps[:-1]])
            points = [at(place(*s)) for s in loop]
            normal = rotate(unit(place(0.0, 0.0)), rot)
            middle = add(at(place(0.0, 0.0)), mul(normal, .05 * min(size)))
            if middle[2] <= floor + 1e-6 and normal[2] < -.5:
                continue
            if fine:
                inner = [at(place(a * .62, c * .62)) for a, c in loop]
                for i in range(len(loop)):
                    k = (i + 1) % len(loop)
                    out = [unit(sub(points[j], centre)) for j in (i, k)]
                    _put(p, mat, [points[i], points[k], inner[k], inner[i]],
                         [_blend(normal, .75, out[0], .75), _blend(normal, .75, out[1], .75), _blend(normal, 1.0, out[1], .22), _blend(normal, 1.0, out[0], .22)],
                         [(.12, .5), (.12, .46), (.19, .46), (.19, .5)])
                _lens(p, mat, inner, middle, normal, rng, .28, .32)
            else:
                _lens(p, mat, points, middle, normal, rng, .75, .43)


def _rubble(p, spots, rng, tones=("ruin_a", "ruin_b", "ruin_core", "ruin_c")):
    """Fallen stones: (x, y, how far they lie apart, how many, how big) for each heap."""
    for x, y, reach, count, size in spots:
        for _ in range(count):
            a, d = rng.uniform(0, tau), reach * sqrt(rng.random())
            s = size * rng.uniform(.55, 1.25)
            _stone(p, rng.choice(tones), (x + d * cos(a), y + d * sin(a), s * .22), (s * rng.uniform(.8, 1.4), s, s * rng.uniform(.5, .9)),
                   rng, (rng.uniform(-.35, .35), rng.uniform(-.35, .35), rng.uniform(0, tau)), foot=False)


def _wall(p, line, height, thick, rng, *, size=.55, tones=CLAY_TONES, drop=0.0):
    """A straight or bent low wall of loose-laid stones along a line; `drop`: the share of stones that are missing."""
    line = _curve(line, 6) if len(line) > 2 else [_lerp(line[0], line[1], i / 12) for i in range(13)]
    marks = [0.0]
    for a, b in zip(line, line[1:]):
        marks.append(marks[-1] + _dist(a, b))
    courses = max(1, round(height / (size * .62)))
    for c in range(courses):
        t = -size * .25 * (c % 2)
        while t < marks[-1]:
            long = size * rng.uniform(.8, 1.25)
            mid = _clamp(t + long / 2, 0.0, marks[-1])
            i = max(k for k in range(len(marks) - 1) if marks[k] <= mid)
            q = _lerp(line[i], line[i + 1], (mid - marks[i]) / max(1e-9, marks[i + 1] - marks[i]))
            d = sub(line[i + 1], line[i])
            tall = height / courses
            t += long
            if c and rng.random() < drop * c / max(1, courses - 1):
                continue
            _stone(p, rng.choice(tones), (q[0], q[1], q[2] + (c + .5) * tall), (long * 1.04, thick * rng.uniform(.9, 1.1), tall * 1.10),
                   rng, (0, 0, atan2(d[1], d[0]) + rng.uniform(-.09, .09)), .10, foot=False)


def _tube(p, mat, points, r, *, n=6, steps=4, mouth=False, foot=False, tip=1.0):
    """A bent pipe with round shading. `mouth`: its last end is open and dark, `foot`: its first; `tip`: how much of its
    width is left at the last end."""
    line = _curve(points, steps) if len(points) > 2 else list(points)
    ahead = [unit(sub(line[min(i + 1, len(line) - 1)], line[max(i - 1, 0)])) for i in range(len(line))]
    e, _ = basis(ahead[0])
    length = 0.0
    rings = []
    for i, (q, d) in enumerate(zip(line, ahead)):
        e = unit(sub(e, mul(d, dot(e, d))))
        f = cross(d, e)
        length += _dist(line[i - 1], q) if i else 0.0
        size = r * (1.0 + (tip - 1.0) * i / (len(line) - 1))
        out = [add(mul(e, cos(tau * k / n)), mul(f, sin(tau * k / n))) for k in range(n)]
        rings.append(([add(q, mul(o, size)) for o in out], out, abs((length / 1.2) % 2.0 - 1.0)))
    for (a, na, va), (b, nb, vb) in zip(rings, rings[1:]):
        for k in range(n):
            h = (k + 1) % n
            u0, u1 = abs(2.0 * k / n - 1.0), abs(2.0 * (k + 1) / n - 1.0)
            _put(p, mat, [a[k], a[h], b[h], b[k]], [na[k], na[h], nb[h], nb[k]], [(u0, va), (u1, va), (u1, vb), (u0, vb)])
    for loop, d, dark in ((rings[-1][0], ahead[-1], mouth), (rings[0][0][::-1], mul(ahead[0], -1), foot)):
        if dark:
            q = mul(tuple(map(sum, zip(*loop))), 1.0 / n)
            lip = [add(q, mul(sub(c, q), .68)) for c in loop]
            for k in range(n):
                h = (k + 1) % n
                _put(p, mat, [loop[k], loop[h], lip[h], lip[k]], [d] * 4, [(.25, .25), (.4, .25), (.4, .35), (.25, .35)])
            loop = [sub(c, mul(d, .10 * r)) for c in lip]
        _put(p, "ruin_void" if dark else mat, loop, [d] * n, [(.5 + .4 * cos(tau * k / n), .5 + .4 * sin(tau * k / n)) for k in range(n)])


def _lathe(p, centre, sections, n=12, *, axis=Z, start=0.0):
    """A turned body of metal: (material, [(radius, height), ...]) for each stretch, smooth along it, along `axis`."""
    axis = unit(axis)
    e, f = (X, Y) if abs(axis[2]) > .9999 else basis(axis)
    for mat, points in sections:
        rows = []
        for i, (r, z) in enumerate(points):
            (r0, z0), (r1, z1) = points[max(0, i - 1)], points[min(len(points) - 1, i + 1)]
            size = sqrt((r1 - r0) ** 2 + (z1 - z0) ** 2) or 1.0
            nr, nz = (z1 - z0) / size, (r0 - r1) / size
            row = []
            for k in range(n):
                a = start + tau * k / n
                o = add(mul(e, cos(a)), mul(f, sin(a)))
                row.append((add(centre, add(mul(o, r), mul(axis, z))), unit(add(mul(o, nr), mul(axis, nz)))))
            rows.append(row)
        for i, (low, high) in enumerate(zip(rows, rows[1:])):
            for k in range(n):
                h = (k + 1) % n
                quad = [low[k], low[h], high[h], high[k]]
                u0, u1 = (.22 + .56 * abs((s * 4 / n) % 2 - 1) for s in (k, k + 1))
                v0, v1 = .24 + .52 * (i % 2), .24 + .52 * ((i + 1) % 2)
                _put(p, mat, [q[0] for q in quad], [q[1] for q in quad], [(u0, v0), (u1, v0), (u1, v1), (u0, v1)])


def _circle(centre, r, n, axis=Z, start=0.0):
    e, f = (X, Y) if abs(unit(axis)[2]) > .9999 else basis(unit(axis))
    return [add(centre, add(mul(e, r * cos(start + tau * k / n)), mul(f, r * sin(start + tau * k / n)))) for k in range(n)]


def _porthole(p, centre, axis, r, rng, *, frame="ruin_dark", n=8, deep="ruin_void"):
    """A dark round opening in a frame that stands a little out of the wall."""
    axis = unit(axis)
    _lathe(p, centre, [(frame, [(r * 1.28, -.10), (r * 1.22, .05), (r * .98, .07), (r * .94, -.02)])], n, axis=axis)
    _disc(p, deep, _circle(add(centre, mul(axis, .012)), r * .97, n, axis), rng, up=axis)


def _fan(p, centre, axis, r, rng, blades=8):
    """The round fan on top of a dome: a dark well, its blades and the hub."""
    axis = unit(axis)
    _lathe(p, centre, [("ruin_iron", [(r * 1.15, -.08), (r * 1.10, .06), (r, .07), (r * .97, 0.0)])], 12, axis=axis)
    _disc(p, "ruin_void", _circle(centre, r * .98, 12, axis), rng, up=axis)
    e, f = (X, Y) if abs(axis[2]) > .9999 else basis(axis)
    for k in range(blades):
        a = tau * k / blades
        o, s = add(mul(e, cos(a)), mul(f, sin(a))), add(mul(e, -sin(a)), mul(f, cos(a)))
        near, far = add(centre, mul(o, r * .25)), add(centre, mul(o, r * .96))
        quad = [add(near, mul(axis, .025)), add(far, mul(axis, .025)), add(add(far, mul(s, r * .20)), mul(axis, .055)),
                add(add(near, mul(s, r * .08)), mul(axis, .055))]
        _put(p, "ruin_pipe", quad, [axis] * 4, [(.1, .1), (.9, .1), (.9, .4), (.1, .4)])
    _lathe(p, centre, [("ruin_pipe", [(r * .30, 0.0), (r * .27, .12), (r * .12, .15), (0.0, .15)])], 8, axis=axis)


def _plate(p, mat, corners, thick, *, up=None):
    """A flat broken sheet: a polygon seen from `up` and its underside."""
    n = unit(cross(sub(corners[1], corners[0]), sub(corners[2], corners[0])))
    if up and dot(n, up) < 0:
        corners, n = corners[::-1], mul(n, -1)
    under = [sub(q, mul(n, thick)) for q in corners]
    size = max(_dist(a, b) for a in corners for b in corners) * 1.05
    e, f = basis(n)
    base = corners[0]
    low = [min(dot(sub(q, base), d) for q in corners) for d in (e, f)]
    uv = [tuple((dot(sub(q, base), d) - m) / size for d, m in zip((e, f), low)) for q in corners]
    _put(p, mat, list(corners), [n] * len(corners), uv)
    _put(p, mat, under[::-1], [mul(n, -1)] * len(corners), uv[::-1])
    for i in range(len(corners)):
        k = (i + 1) % len(corners)
        side = [corners[k], corners[i], under[i], under[k]]
        out = unit(cross(sub(side[1], side[0]), sub(side[2], side[0])))
        _put(p, mat, side, [out] * 4, [(.25, .30), (.65, .30), (.65, .36), (.25, .36)])


def _tangle(p, centre, reach, height, count, rng, r=.03, mats=("ruin_pipe", "ruin_iron", "ruin_dark")):
    """Torn rods sticking out of a broken top."""
    for _ in range(count):
        a, d = rng.uniform(0, tau), rng.uniform(.1, .8) * reach
        low = add(centre, (d * cos(a), d * sin(a), 0.0))
        b = a + rng.uniform(-1.2, 1.2)
        mid = add(low, (.25 * reach * cos(b), .25 * reach * sin(b), height * rng.uniform(.4, .7)))
        top = add(mid, (.45 * reach * cos(b), .45 * reach * sin(b), height * rng.uniform(-.1, .4)))
        _tube(p, rng.choice(mats), [low, mid, top], r * rng.uniform(.8, 1.3), n=4, steps=2)


# ---------------------------------------------------------------------------
# 1. fulgoran-ruin-vault (budget 20,000)
# ---------------------------------------------------------------------------

def _drum_scrap(p, centre, r, h, axis, mat, rng, *, hole=False):
    """A cast-off barrel of plates lying in the rubble."""
    axis = unit(axis)
    _lathe(p, centre, [(mat, [(r * .86, 0.0), (r, .16 * h), (r, .84 * h), (r * .86, h)])], 10, axis=axis)
    top = add(centre, mul(axis, h))
    _disc(p, "ruin_dark", _circle(centre, r * .86, 10, axis)[::-1], rng, up=mul(axis, -1))
    if hole:
        _lathe(p, top, [("ruin_dark", [(r * .86, 0.0), (r * .5, .02), (r * .44, -.14 * h)])], 10, axis=axis)
        _disc(p, "ruin_void", _circle(add(top, mul(axis, -.12 * h)), r * .46, 10, axis), rng, up=axis)
    else:
        _disc(p, mat, _circle(top, r * .86, 10, axis), rng, up=axis, rise=.10 * r, seams=True)


def _capsule(p, centre, profile, around, courses, rng, tones=("ruin_green", "ruin_pink", "ruin_pink", "ruin_green")):
    """A tall machine's body of riveted plates."""
    shell = Shell(_round(centre, profile), around, courses, rng, jitter=.12, merge=.05)
    shell.draw(p, tones, puff=.02)
    return shell


def build_fulgoran_ruin_vault(profile="zenith"):
    """A pit in a broken ring wall, the shell of the great dome beside it, a terrace with its tower, the domed machine in front."""
    rng = random.Random(23001)
    m = ClayModel("fulgoran-ruin-vault")
    b = m.body

    # The great dome's west side, open to the south-east, its broken edge laid in stones.
    def left(u, v):
        a = 360.0 * u
        crest = min(1.0, max(0.0, (a - 62.0) / 26.0), max(0.0, (222.0 - a) / 30.0)) * (.86 + .14 * sin(a * .11))
        return v < crest and not (118.0 < a < 142.0 and .50 < v < .70)

    dome = Shell(_round((-4.02, .48, 0.0), _dome(2.92, 3.00, 0.0, .54), squash=.86), 24, 6, rng, jitter=.34)
    dome.draw(b, keep=left, wall=.34, inner=lambda u, v: "ruin_inner" if v > .3 else "ruin_deep", puff=.05, rim="ruin_sun")
    _wall(b, [(-6.2, .55, 0), (-5.4, 1.35, 0), (-4.2, 1.7, 0)], .85, .34, rng, size=.6, tones=("ruin_c", "ruin_inner"), drop=.3)

    # The pit: a ring wall, low in front and high behind, its inside darkening down to a floor laid just over the ground.
    c, r, squash = (-1.32, -1.28, 0.0), 3.02, .86

    def ring(u, v):
        a = (360.0 * u + 90.0) % 360.0  # 0 east, 90 north
        back = max(0.0, cos(radians(a - 105.0)))
        crest = .24 + .76 * min(1.0, back * 1.9) + .13 * sin(a * .21) + .12 * sin(a * .093 + 1.0)
        if 322.0 < a < 346.0:
            crest = .10
        return v < crest

    pit = Shell(_round(c, _profile([(r + .10, 0.0), (r, .5), (r - .02, 2.05)]), start=.5 * pi, squash=squash, floor=0.0), 26, 7, rng,
                levels=[0.0, .13, .27, .42, .57, .72, .86, 1.0], jitter=.30)
    pit.draw(b, keep=ring, wall=.50, puff=.055, groove=.05, rim="ruin_sun",
             inner=lambda u, v: "ruin_void" if v < .12 else ("ruin_deep" if v < .30 else ("ruin_inner" if v < .75 else "ruin_c")))
    floor = [(c[0] + (r - .33) * cos(tau * k / 28), c[1] + (r - .33) * squash * sin(tau * k / 28), PIT_FLOOR) for k in range(28)]
    _disc(b, "ruin_void", floor, rng)
    # The dark arch in its far wall, and the pipe that hangs down into it.
    for k in range(7):
        a = radians(100.0 + k * 5.2)
        d = add(c, ((r - .56) * cos(a), (r - .56) * squash * sin(a), 0.0))
        tall, next_ = (.62 + .62 * sin(pi * i / 7) for i in (k, k + 1))
        q = add(c, ((r - .56) * cos(a + .091), (r - .56) * squash * sin(a + .091), 0.0))
        n = unit((c[0] - d[0], c[1] - d[1], 0.0))
        _put(b, "ruin_void", [add(d, (0, 0, PIT_FLOOR)), add(d, (0, 0, tall)), add(q, (0, 0, next_)), add(q, (0, 0, PIT_FLOOR))], [n] * 4,
             [(.2, .2), (.2, .8), (.8, .8), (.8, .2)])
    _tube(b, "ruin_pipe", [(1.35, .95, 1.75), (.75, .85, 1.72), (.35, .35, 1.42), (.30, -.05, .95), (-.35, -.35, .62), (-.55, -.55, .16)], .125,
          n=8, foot=True)

    # The wall that ran north-east from it, down to its corner pillar.
    _wall(b, [(1.15, .35, 0), (1.75, 1.35, 0), (2.10, 2.55, 0)], 1.75, .62, rng, size=.72, drop=.45)
    _wall(b, [(1.50, 2.62, 0), (1.52, 2.66, 0)], 2.55, .66, rng, size=.60, tones=("ruin_b", "ruin_a"))
    _wall(b, [(-1.9, 3.05, 0), (-.2, 3.15, 0)], .42, .42, rng, size=.62, drop=.2)

    # East: a round terrace with its stones round the edge, and on it the tall tower that leans over.
    terrace = Shell(_round((4.80, -.10, 0.0), _profile([(2.08, 0.0), (1.98, .7), (1.92, 1.42)]), squash=.88), 18, 4, rng)
    terrace.draw(b, keep=lambda u, v: v < (.50 if .52 < u < .74 else 1.0 if .06 < u < .40 else .76), wall=.40, puff=.05, rim="ruin_sun")
    _disc(b, "ruin_soil", [(4.80 + 1.66 * cos(tau * k / 18), -.10 + 1.46 * sin(tau * k / 18), .80) for k in range(18)], rng, rise=.10)
    tower = Shell(_round((5.86, .82, .55), _profile([(.92, 0.0), (.74, 1.0), (.66, 1.9), (.72, 2.5), (.92, 3.0), (.95, 3.3)]),
                         squash=.80, lean=(-.09, .02)), 8, 9, rng, jitter=.26)
    tower.draw(b, puff=.05, groove=.045)
    _disc(b, "ruin_a", tower.ring(9), rng, rise=.14, seams=True)
    for k in range(5):
        a = 2.2 + .62 * k
        _stone(b, "ruin_sun", (5.59 + .62 * cos(a), .90 + .50 * sin(a), 3.90), (.50, .42, .32), rng, (0, 0, a))
    _tube(b, "ruin_dark", [(3.55, .85, .92), (4.05, 1.25, 1.18), (4.75, 1.35, 1.42), (5.05, 1.42, 1.72)], .075, mouth=True)
    _tube(b, "ruin_pipe", [(3.45, .35, .95), (4.0, .1, .94), (4.6, .05, .98)], .055)
    _lathe(b, (4.75, .55, .88), [("ruin_pink", [(.34, 0.0), (.30, .08), (.16, .10), (.13, .02)])], 10)
    # The panel with its three round openings.
    tilt = unit((-.10, -.62, .78))
    for k in range(3):
        at = (5.42 + .05 * k, -.62 - .42 * k, 1.42 - .33 * k)
        _porthole(b, at, tilt, .15, rng, n=10)
    _plate(b, "ruin_green", [(5.10, -.25, 1.66), (5.78, -.25, 1.72), (5.86, -1.72, .55), (5.20, -1.72, .50)], .10, up=tilt)
    _wall(b, [(6.35, -.9, 0), (6.45, -1.9, 0), (5.95, -2.9, 0)], 1.25, .62, rng, size=.72, drop=.35)
    _wall(b, [(2.95, -.45, 0), (2.72, -1.35, 0), (3.10, -2.35, 0)], 1.05, .50, rng, size=.62, drop=.4)

    # In front: the machine under its dome, on its own round foot.
    at = (4.42, -3.40)
    foot = Shell(_round((*at, 0.0), _profile([(1.12, 0.0), (1.10, .42), (.92, .68)])), 11, 2, rng)
    foot.draw(b, puff=.05, groove=.05, tones=("ruin_a", "ruin_sun", "ruin_b"))
    _disc(b, "ruin_c", foot.ring(2), rng)
    _lathe(b, (*at, .66), [("ruin_dark", [(.86, 0.0), (.86, .10), (.74, .14)]), ("ruin_void", [(.70, .14), (.70, .34)]),
                           ("ruin_dark", [(.80, .32), (.82, .42), (.74, .46)])], 16)
    for k in range(12):
        a = tau * k / 12
        b.box("ruin_dark", (at[0] + .76 * cos(a), at[1] + .76 * sin(a), .90), (.07, .10, .24), rot=(0, 0, a))
    body = _capsule(b, (*at, 1.08), _profile([(.72, 0.0), (.80, .35), (.80, 1.15), (.70, 1.60), (.46, 1.92), (.22, 2.02)]), 7, 7, rng)
    _disc(b, "ruin_dark", body.ring(7), rng, rise=.02)
    _porthole(b, (at[0] - .50, at[1] - .62, 2.10), (-.62, -.76, .15), .12, rng)
    _tube(b, "ruin_pipe", [(at[0], at[1], 3.02), (at[0] + .02, at[1], 3.38), (at[0] + .26, at[1] - .05, 3.58), (at[0] + .50, at[1] - .10, 3.46)], .135,
          n=8, mouth=True)
    _tube(b, "ruin_pipe", [(at[0] + .66, at[1] + .20, 2.62), (at[0] + .98, at[1] + .15, 2.36), (at[0] + .96, at[1] + .05, 1.60)], .10, mouth=True)
    _tube(b, "ruin_pipe", [(at[0] + .78, at[1] - .15, 1.42), (at[0] + 1.05, at[1] - .25, 1.10), (at[0] + 1.20, at[1] - .35, .45), (at[0] + 1.32, at[1] - .45, .02)],
          .12)
    _tube(b, "ruin_pink", [(at[0] - .72, at[1] + .12, 1.35), (at[0] - 1.25, at[1] + .25, 1.32)], .19, n=8, mouth=True)

    # Between them: a well, a valve, the wreck of a pump, low walls.
    well = (1.62, -2.32)
    ring_ = Shell(_round((*well, 0.0), _profile([(.62, 0.0), (.60, .85)])), 6, 2, rng)
    ring_.draw(b, wall=.24, puff=.04, inner="ruin_deep", rim="ruin_sun")
    _disc(b, "ruin_void", _circle((*well, .30), .40, 10), rng)
    _tube(b, "ruin_pink", [(2.48, -2.35, .02), (2.46, -2.35, .75), (2.38, -2.38, 1.12)], .19, n=8, mouth=True)
    _drum_scrap(b, (2.90, -2.95, .32), .30, .55, (.9, .2, .1), "ruin_pink", rng, hole=True)
    b.box("ruin_dark", (2.35, -4.02, .22), (.80, .55, .42), bevel=.05, rot=(0, .06, .15))
    for dx, dy in ((-.24, .05), (.02, -.12), (.25, .08)):
        _tube(b, "ruin_pipe", [(2.35 + dx, -4.02 + dy, .40), (2.33 + dx, -4.10 + dy, .72), (2.44 + dx, -4.38 + dy, .66), (2.46 + dx, -4.55 + dy, .05)], .06)
    _wall(b, [(.75, -3.72, 0), (1.85, -3.42, 0), (3.25, -3.25, 0)], .52, .46, rng, size=.60, drop=.3)
    _wall(b, [(2.0, -2.72, 0), (3.0, -2.95, 0)], .55, .44, rng, size=.55, drop=.3)

    # South-west: a wall fallen flat, and three barrels of the machine.
    for row in range(3):
        for k in range(4):
            x, y = -6.35 + .80 * k - .10 * row, -3.42 + .42 * k - .52 * row
            if rng.random() < .85:
                _stone(b, rng.choice(("ruin_a", "ruin_sun", "ruin_b")), (x, y, .13 + .03 * k), (.80, .50, .28), rng,
                       (rng.uniform(-.1, .1), rng.uniform(-.16, .05), .46 + rng.uniform(-.1, .1)), foot=False)
    _drum_scrap(b, (-5.08, -4.42, .02), .40, .62, (.12, -.15, 1.0), "ruin_pink", rng)
    _drum_scrap(b, (-3.92, -4.38, .03), .54, .44, (.15, -.28, 1.0), "ruin_green", rng, hole=True)
    Shell(_round((-3.02, -4.02, 0.0), _dome(.40, .46)), 5, 3, rng, jitter=.1).draw(b, ("ruin_green",), puff=.01)
    _tube(b, "ruin_dark", [(-3.75, -3.45, .02), (-3.70, -3.42, .42), (-3.50, -3.25, .62), (-3.42, -3.15, .40)], .14, n=8, mouth=True)
    for k in range(5):
        _plate(b, "ruin_dark", [(-5.65 + .10 * k, -1.62 - .13 * k, .16), (-4.55 + .06 * k, -1.52 - .15 * k, .10), (-4.55 + .06 * k, -1.61 - .15 * k, .10),
                                (-5.65 + .10 * k, -1.71 - .13 * k, .16)], .05, up=Z)
    # A tank left standing on the dome's edge.
    _lathe(b, (-2.42, 2.95, .0), [("ruin_dark", [(.38, 0.0), (.36, .5), (.34, .72)]), ("ruin_green", [(.36, .72), (.36, 1.10), (.20, 1.32), (.17, 1.44)]),
                                 ("ruin_pipe", [(.24, 1.42), (.24, 1.54), (.14, 1.56), (.13, 1.48)])], 10)

    _rubble(b, [(-1.0, 1.95, 1.0, 9, .34), (2.7, .6, .8, 16, .32), (3.0, 1.9, .9, 10, .36), (-6.35, -1.25, .55, 9, .42), (-4.3, -3.0, .9, 14, .30),
                (-5.8, -4.2, .8, 8, .26), (.4, -4.35, .7, 7, .24), (3.4, -4.6, .5, 5, .24), (6.4, -3.4, .5, 7, .36), (4.2, 1.95, 1.1, 8, .34),
                (-5.3, .1, .8, 7, .36)], rng)
    return m


# ---------------------------------------------------------------------------
# 2. fulgoran-ruin-attractor (budget 8,000)
# ---------------------------------------------------------------------------

def build_fulgoran_ruin_attractor(profile="zenith"):
    """The old lightning pylon: a plated column on a crumbled clay foot, a collar of plates, a pierced cone, a ball on top."""
    rng = random.Random(23002)
    m = ClayModel("fulgoran-ruin-attractor")
    b = m.body
    foot = Shell(_round((.02, 0, 0), _profile([(.98, 0.0), (.94, .35), (.80, .74)]), squash=.88), 7, 4, rng, jitter=.36)
    foot.draw(b, ("ruin_b", "ruin_c", "ruin_a", "ruin_b"), wall=.20, puff=.06, groove=.05, inner="ruin_deep", rim="ruin_b",
              keep=lambda u, v: v < .92 + .3 * sin(tau * u * 2) and not (.62 < u < .72 and v < .55))
    _disc(b, "ruin_c", [(.02 + .80 * cos(tau * k / 12), .70 * sin(tau * k / 12), .56) for k in range(12)], rng, rise=.08)
    _pebble(b, "ruin_b", (.62, -.42, .30), (.62, .56, .62), rng, (0, 0, .3))

    # The column: broad pink plates between dark straps, a rounded shoulder, a dark neck.
    body = Shell(_round(O, _profile([(.60, .55), (.63, 1.2), (.60, 2.35), (.54, 2.72), (.38, 2.92)])), 6, 4, rng, jitter=.05, merge=0.0)
    body.draw(b, ("ruin_pink", "ruin_pink", "ruin_pink", "ruin_green"), puff=.012)
    for z, r in ((.72, .655), (1.42, .655), (2.42, .625)):
        _lathe(b, O, [("ruin_dark", [(r - .03, z - .05), (r, z - .035), (r, z + .035), (r - .03, z + .05)])], 14)
    for k in range(6):
        t = tau * k / 6 + .3
        b.box("ruin_dark", (.63 * cos(t), .63 * sin(t), 1.62), (.05, .07, 1.66), rot=(0, 0, t))
    _lathe(b, O, [("ruin_dark", [(.40, 2.88), (.36, 2.98)]), ("ruin_iron", [(.33, 2.98), (.33, 3.46)])], 12)
    for k in range(8):
        t = tau * k / 8
        b.box("ruin_green", (.35 * cos(t), .35 * sin(t), 3.20), (.06, .10, .46), rot=(0, 0, t))

    # The collar: heavy plates round it, one gone.
    _lathe(b, O, [("ruin_dark", [(.42, 3.42), (.60, 3.52), (.60, 4.14), (.44, 4.24)])], 14)
    for k in range(7):
        t = radians(-160 + 46 * k)
        ring = [(.70 * cos(t + s * radians(21)), .70 * sin(t + s * radians(21))) for s in (-1, 0, 1)]
        for (x0, y0), (x1, y1) in zip(ring, ring[1:]):
            _plate(b, "ruin_green" if k % 3 else "ruin_pink", [(x0, y0, 3.50), (x1, y1, 3.50), (x1 * .97, y1 * .97, 4.18), (x0 * .97, y0 * .97, 4.18)], .10, up=(x0, y0, 0))
        b.box("ruin_dark", (.71 * cos(t), .71 * sin(t), 3.84), (.05, .16, .22), rot=(0, 0, t))

    # The pierced cone, and the ball that calls the lightning.
    _lathe(b, O, [("ruin_pink", [(.50, 4.20), (.47, 4.32), (.32, 5.02), (.30, 5.08)]), ("ruin_dark", [(.34, 5.04), (.35, 5.12), (.26, 5.16)])], 16)
    for z, count, turn in ((4.42, 9, 0.0), (4.62, 8, .35), (4.82, 8, .1), (4.98, 7, .3)):
        r = .47 - .15 * (z - 4.32) / .70
        for k in range(count):
            t = turn + tau * k / count
            way = unit((cos(t), sin(t), .21))
            _disc(b, "ruin_void", _circle((r * 1.03 * cos(t), r * 1.03 * sin(t), z), .050, 6, way), rng, up=way)
    ball = Shell(_round((0, 0, 5.12), lambda v: (.49 * cos(pi * (v - .5) * .97), .48 + .49 * sin(pi * (v - .5) * .97))), 6, 6, rng, jitter=.03, merge=0.0)
    ball.draw(b, ("ruin_pink", "ruin_pink", "ruin_dark"), puff=.02)

    # Two grey elbows from its west side into the ground, the mast on the east, the little dish on its stalk.
    _tube(b, "ruin_pipe", [(-.40, -.16, 1.62), (-.72, -.26, 1.72), (-.98, -.34, 1.94), (-1.10, -.38, 1.30), (-1.16, -.40, .02)], .12, n=8)
    _tube(b, "ruin_pipe", [(-.34, -.40, 1.60), (-.56, -.58, 1.52), (-.78, -.62, 1.12), (-.84, -.64, .02)], .11, n=8)
    for x, y in ((-1.16, -.40), (-.84, -.64)):
        _lathe(b, (x, y, 0.0), [("ruin_iron", [(.18, 0.0), (.18, .12), (.13, .16)])], 9)
    _tube(b, "ruin_pink", [(.70, -.10, .70), (.72, -.10, 1.55), (.70, -.10, 2.12)], .085, n=6)
    for z in (1.0, 1.35, 1.75):
        b.box("ruin_dark", (.71, -.10, z), (.22, .20, .07))
    _tube(b, "ruin_dark", [(.62, -.14, 1.98), (.82, -.18, 2.32), (1.06, -.22, 2.78)], .035, n=5)
    _lathe(b, (1.06, -.22, 2.74), [("ruin_pink", [(.0, .0), (.06, .04), (.06, .10), (0.0, .14)])], 6)
    _tube(b, "ruin_iron", [(-.36, -.20, 3.05), (-.62, -.34, 3.30), (-.80, -.36, 3.98), (-.86, -.36, 4.18)], .032, n=5)
    way = unit((-.62, -.46, .64))
    _lathe(b, (-.86, -.36, 4.20), [("ruin_pipe", [(.05, -.04), (.23, .06), (.24, .10), (.17, .11), (.05, .06)])], 12, axis=way)
    _rubble(b, [(.15, -.95, .4, 5, .20), (-.55, .55, .3, 3, .20)], rng, tones=("ruin_b", "ruin_c"))
    return m


# ---------------------------------------------------------------------------
# 3. fulgoran-ruin-stonehenge (budget 8,000), two shapes
# ---------------------------------------------------------------------------

def build_fulgoran_ruin_stonehenge(profile="zenith"):
    """The gatehouse: three pillars grown into one block, a belt of green plates round its head, two horns of pipe."""
    rng = random.Random(23003)
    m = ClayModel("fulgoran-ruin-stonehenge")
    b = m.body

    def plan(a):
        """A long block with a fat pillar in the middle of its front."""
        side = 1.0 / max(abs(cos(a)), abs(sin(a)) * 1.02, .74)
        front = max(0.0, 1.0 - ((a - 1.5 * pi) / .42) ** 2)
        groove = sum(max(0.0, 1.0 - abs(a - 1.5 * pi - s * .52) / .13) for s in (-1, 1))
        return side + .16 * front - .10 * groove

    block = Shell(_round(O, _profile([(1.22, 0.0), (1.16, 1.0), (1.04, 2.55)]), squash=.76, shape=plan), 15, 8, rng, jitter=.26)
    block.draw(b, WORN, puff=.05, groove=.045)
    _disc(b, "ruin_c", block.ring(8), rng)
    for k in range(20):
        a = tau * k / 20
        r = 1.10 * plan(a)
        at = (r * cos(a), r * .76 * sin(a), 2.34)
        turn = atan2(sin(a) / .76, cos(a))
        if 1.38 * pi < a < 1.62 * pi:
            continue
        b.box("ruin_green" if k % 4 else "ruin_dark", at, (.18, .40, .38), bevel=.06, rot=(0, 0, turn))
        _lathe(b, add(at, (.09 * cos(turn), .09 * sin(turn), 0.0)), [("ruin_pink", [(.07, 0.0), (.06, .04), (0.0, .05)])], 5, axis=(cos(turn), sin(turn), 0.0))
    # The lamp's shell over the middle pillar.
    lamp = Shell(_round((.02, -1.05, 1.98), lambda v: (.36 * cos(pi * (v - .5) * .92), .38 + .42 * sin(pi * (v - .5) * .92))), 6, 5, rng, jitter=.14)
    lamp.draw(b, ("ruin_green", "ruin_pink", "ruin_dark"), puff=.02)
    _porthole(b, (-.02, -1.38, 2.20), (-.10, -1.0, -.12), .16, rng, frame="ruin_pink")
    for x, y, z, sx, sy, sz in ((-.92, .02, 2.74, .74, .80, .62), (-.22, .10, 2.82, .72, .84, .56), (.40, .05, 2.76, .66, .82, .60), (.96, -.05, 2.70, .62, .74, .58),
                                (.10, .22, 3.20, .66, .54, .30), (-.52, -.32, 2.68, .50, .40, .44), (.70, -.42, 2.60, .60, .40, .42)):
        _pebble(b, rng.choice(WORN), (x, y, z), (sx, sy, sz), rng, (0, rng.uniform(-.1, .1), rng.uniform(-.2, .2)), fine=True)
    for x, top in ((-.82, (-.66, .16, 4.05)), (.62, (.86, .10, 3.95))):
        _lathe(b, (x, .08, 2.98), [("ruin_dark", [(.20, 0.0), (.20, .10), (.14, .14)])], 8)
        _tube(b, "ruin_pipe", [(x, .08, 2.95), (x + .02, .08, 3.45), top], .115, n=7, mouth=True)
    # The box on its front and the leads out of it, a small vent, the stones that fell.
    b.box("ruin_iron", (.56, -1.02, 1.52), (.32, .20, .62), bevel=.03, rot=(.05, 0, .1))
    _tube(b, "ruin_pink", [(.48, -1.08, 1.24), (.34, -1.20, .82), (.38, -1.28, .30), (.58, -1.32, .03)], .055, n=5)
    _tube(b, "ruin_pink", [(.64, -1.06, 1.24), (.66, -1.16, .70), (.92, -1.26, .22), (1.22, -1.16, .05)], .055, n=5)
    _porthole(b, (-.72, -1.04, .72), (-.15, -1.0, .1), .11, rng)
    _rubble(b, [(-.75, -1.25, .4, 8, .22), (1.35, -.7, .3, 5, .24), (-1.45, .1, .3, 3, .20)], rng)
    return m


def build_fulgoran_ruin_stonehenge_1(profile="zenith"):
    """The broken fin: a wall that climbs in steps from a low front pillar to its high back, pipes torn out of its side."""
    rng = random.Random(23103)
    m = ClayModel("fulgoran-ruin-stonehenge-1")
    b = m.body
    back = Shell(_limb([(.42, .72, 0.0), (.40, .70, 1.5), (.30, .62, 3.1), (.18, .55, 3.72)], lambda v: (.86 - .22 * v, .58 - .12 * v), side=unit((.9, .45, 0.0))), 8, 10, rng, jitter=.34)
    back.draw(b, WORN, puff=.08, groove=.05, wall=.22, inner="ruin_deep", rim="ruin_core", keep=lambda u, v: v < .84 + .16 * sin(tau * (u + .1)))
    _disc(b, "ruin_c", [add(q, (0, 0, -.55)) for q in back.ring(10, -.10)], rng)
    middle = Shell(_limb([(-.12, -.10, 0.0), (-.12, -.08, 1.3), (-.16, .02, 2.25)], lambda v: (.66 - .14 * v, .60 - .08 * v), side=X), 7, 7, rng, jitter=.34)
    middle.draw(b, WORN, puff=.08, groove=.05)
    _disc(b, "ruin_a", middle.ring(7), rng, rise=.08, seams=True)
    front = Shell(_limb([(-.10, -.98, 0.0), (-.12, -.92, .8), (-.18, -.80, 1.42)], lambda v: (.60 - .14 * v, .52 - .08 * v), side=X), 6, 5, rng, jitter=.32)
    front.draw(b, ("ruin_sun", "ruin_core", "ruin_a"), puff=.08, groove=.05)
    _disc(b, "ruin_sun", front.ring(5), rng, rise=.10, seams=True)
    for x, y, z, s in ((-.22, -.52, 1.72, .52), (-.18, .10, 2.52, .54), (.05, .42, 3.05, .50), (.36, .62, 3.70, .52), (-.10, .70, 3.52, .46)):
        _pebble(b, rng.choice(WORN), (x, y, z), (s * 1.1, s, s * .8), rng, (.1, .2, rng.uniform(0, 1.5)), fine=True)
    _capsule(b, (.62, .02, 1.55), _profile([(.05, 0.0), (.30, .08), (.34, .55), (.28, 1.05), (.05, 1.2)]), 5, 5, rng, ("ruin_dark", "ruin_green"))
    for points, r in ((((-.52, .35, 1.30), (-1.05, .32, 1.45), (-1.18, .30, 2.10), (-1.12, .28, 2.85), (-1.52, .30, 3.12)), .12), (((-1.14, .30, 2.45), (-1.42, .26, 2.62), (-1.40, .20, 2.15)), .10),
                      (((-1.10, .28, 2.80), (-.72, .30, 2.98)), .10), (((-.98, -.40, .42), (-1.05, -.42, .95), (-1.42, -.45, 1.42)), .11)):
        _tube(b, "ruin_pipe", points, r, n=7, mouth=True)
    pod = Shell(_round((-1.02, -.48, 0.0), lambda v: (.36 * cos(pi * (v - .5) * .94), .34 + .36 * sin(pi * (v - .5) * .94))), 6, 4, rng, jitter=.2)
    pod.draw(b, ("ruin_green", "ruin_dark"), puff=.02)
    for y, z in ((.1, .9), (.4, 1.3), (.3, .6)):
        _tube(b, "ruin_dark", [(.75, y, z), (1.12, y - .1, z - .1), (1.30, y - .15, .05)], .05, n=4)
    _rubble(b, [(-1.25, -.95, .4, 6, .22), (.85, -.45, .45, 10, .24), (1.05, .35, .3, 5, .26)], rng)
    return m


# ---------------------------------------------------------------------------
# 4. fulgoran-ruin-colossal (budget 8,000), two shapes
# ---------------------------------------------------------------------------

def _hoop(p, mat, centre, e, f, rx, ry, r, *, n=16, sides=5, start=0.0, span=tau):
    """A bent bar round an oval in the plane of e and f: a window's frame, a railing."""
    whole = abs(span - tau) < 1e-6
    points = [add(centre, add(mul(e, rx * cos(start + span * k / n)), mul(f, ry * sin(start + span * k / n)))) for k in range(n + 1)]
    rows = []
    for k, q in enumerate(points):
        a = points[(k - 1) % n] if whole else points[max(0, k - 1)]
        c = points[(k + 1) % n] if whole else points[min(n, k + 1)]
        ahead, out = unit(sub(c, a)), unit(sub(q, centre))
        side = unit(cross(ahead, out))
        rows.append([(add(q, mul(o, r)), o) for o in (add(mul(out, cos(tau * i / sides)), mul(side, sin(tau * i / sides))) for i in range(sides))])
    for k in range(n):
        for i in range(sides):
            h = (i + 1) % sides
            quad = [rows[k][i], rows[k][h], rows[k + 1][h], rows[k + 1][i]]
            u, v = .25 + .1 * i, abs((k * .37) % 2.0 - 1.0) * .8
            _put(p, mat, [q[0] for q in quad][::-1], [q[1] for q in quad][::-1], [(u, v), (u + .1, v), (u + .1, v + .15), (u, v + .15)][::-1])


def _band(p, mat, centre, r, low, high, start, span, *, n=8, squash=1.0, thick=.06):
    """A curved strip of sheet metal: its outside, its inside and its upper edge."""
    for k in range(n):
        ends = []
        for i in (k, k + 1):
            a = start + span * i / n
            out = unit((cos(a) * squash, sin(a), 0.0))
            q = add(centre, (r * cos(a), r * sin(a) * squash, 0.0))
            ends.append((q, out))
        (a, na), (b, nb) = ends
        lift, rise = (0.0, 0.0, low), (0.0, 0.0, high)
        u = (.02, .98) if k % 2 else (.98, .02)
        uv = [(u[0], .02), (u[1], .02), (u[1], .98), (u[0], .98)]
        _put(p, mat, [add(a, lift), add(b, lift), add(b, rise), add(a, rise)], [na, nb, nb, na], uv)
        ai, bi = add(a, mul(na, -thick)), add(b, mul(nb, -thick))
        _put(p, mat, [add(bi, lift), add(ai, lift), add(ai, rise), add(bi, rise)], [mul(nb, -1), mul(na, -1), mul(na, -1), mul(nb, -1)], uv)
        _put(p, mat, [add(a, rise), add(b, rise), add(bi, rise), add(ai, rise)], [Z] * 4, [(.25, .30), (.65, .30), (.65, .36), (.25, .36)])


def build_fulgoran_ruin_colossal(profile="zenith"):
    """The domed machine: a round clay base, the torn hull standing over its back, green bowls and torn ribs inside."""
    rng = random.Random(23004)
    m = ClayModel("fulgoran-ruin-colossal")
    b = m.body

    base = Shell(_round((0.0, -.15, 0.0), _profile([(3.18, 0.0), (3.05, .6), (2.86, 1.45)]), squash=.84), 24, 4, rng)
    base.draw(b, puff=.055, wall=.38, keep=lambda u, v: v < .80 + .22 * sin(17.0 * u) - (.35 if .70 < u < .80 else 0.0))
    _disc(b, "ruin_deep", [(2.72 * cos(tau * k / 20), -.15 + 2.28 * sin(tau * k / 20), .72) for k in range(20)], rng)

    def hull(u, v):
        a = 360.0 * u
        return v < (1.0 if a < 140.0 or a > 330.0 else .92 - (a - 140.0) / 60.0 if a < 200.0 else .10 if a < 285.0 else (a - 285.0) / 48.0)

    back = Shell(_round((.58, .42, .30), _dome(2.62, 3.15, .02, .90), squash=.80), 16, 9, rng, jitter=.34)
    back.draw(b, lambda u, v: rng.choice(("ruin_green", "ruin_green", "ruin_dark", "ruin_pink") if v > .52 else ("ruin_c", "ruin_dark", "ruin_b", "ruin_inner")),
              keep=hull, wall=.20, inner="ruin_deep", rim="ruin_dark", puff=.06)

    # The great bowl turned on its side inside the hull, with its cluster of openings, and the ball beside it.
    def tip(q):
        return rotate(q, (.62, -.42, 0.0))

    bowl = Shell(_round((.48, -.12, 2.05), _dome(1.52, 1.30, 0.0, .88), move=tip), 9, 5, rng, jitter=.24)
    bowl.draw(b, ("ruin_green", "ruin_green", "ruin_pink"), puff=.03, wall=.10, inner="ruin_deep", rim="ruin_dark")
    _disc(b, "ruin_green", bowl.ring(5), rng, up=unit(tip(Z)), seams=True)
    for k in range(7):
        a, d = tau * k / 6, .30 if k < 6 else 0.0
        way = unit((-.10 + d * cos(a), -1.0, .52 + d * sin(a)))
        spot = tip((1.0, 0.0, 0.0))
        at = add((.48, -.12, 2.05), mul(way, 1.40))
        if dot(spot, spot):
            _porthole(b, at, way, .10, rng, n=6, frame="ruin_pink")
    ball = Shell(_round((-1.10, -.55, 1.18), lambda v: (.66 * cos(pi * (v - .5) * .94), .66 + .66 * sin(pi * (v - .5) * .94))), 6, 5, rng, jitter=.2)
    ball.draw(b, ("ruin_pink", "ruin_green"), puff=.02)
    _porthole(b, (-.78, -1.10, 1.92), (.45, -.85, .12), .15, rng, frame="ruin_pipe")
    _porthole(b, (-1.22, -1.20, 1.90), (-.18, -.97, .10), .13, rng, frame="ruin_pipe")

    # The perforated belt, the torn ribs on the left.
    _band(b, "ruin_holes", (.1, -.25, 0.0), 2.35, 1.18, 1.72, radians(196), radians(128), n=10, squash=.80)
    for x, y, h, r in ((-1.62, .35, 3.05, .13), (-1.95, -.18, 2.72, .12), (.62, -1.55, 2.35, .11), (-2.45, .30, 2.55, .10)):
        _tube(b, "ruin_pipe", [(x, y, .75), (x - .12, y + .05, .5 * h + .4), (x - .05, y + .12, h)], r, tip=.8, n=5)
    _plate(b, "ruin_holes", [(-2.60, .55, 1.35), (-2.22, .42, 1.40), (-2.35, .72, 2.95), (-2.68, .80, 2.90)], .06, up=(0, -1, 0))

    # The broken clay tower and its neighbours on the front.
    tower = Shell(_round((-2.05, -1.42, 0.0), _profile([(.74, 0.0), (.62, 1.0), (.58, 2.05)])), 7, 6, rng)
    tower.draw(b, puff=.05, wall=.20, inner="ruin_deep", rim="ruin_sun", tones=("ruin_a", "ruin_core", "ruin_b"),
               keep=lambda u, v: v < .78 + .3 * sin(tau * u * 2 + 1.0))
    _wall(b, [(-.10, -2.18, 1.05), (.42, -2.12, 1.05)], 1.10, .42, rng, size=.52, tones=("ruin_a", "ruin_core"))
    _wall(b, [(.95, -2.15, .9), (1.9, -1.75, .9)], .75, .42, rng, size=.52, drop=.4)
    for a in (-128, -112, -74, -58):
        t = radians(a)
        b.box("ruin_green", (3.0 * cos(t), -.15 + 2.55 * sin(t), .98), (.16, .56, .34), bevel=.05, rot=(0, 0, t))
    # The fan's housing low in the front, the barrel and its foot, pipes on the ground.
    b.box("ruin_brick", (-.42, -2.72, .36), (.86, .42, .72), bevel=.09)
    _plate(b, "ruin_holes", [(-.74, -2.95, .40), (-.10, -2.95, .40), (-.10, -2.90, .66), (-.74, -2.90, .66)], .04, up=(0, -1, 0))
    _fan(b, (-.42, -2.94, .24), (0, -1, .1), .20, rng, blades=7)
    foot = Shell(_round((1.52, -2.42, 0.0), _profile([(.82, 0.0), (.80, .35), (.62, .58)])), 8, 2, rng)
    foot.draw(b, puff=.05, tones=("ruin_core", "ruin_a"))
    _disc(b, "ruin_c", foot.ring(2), rng)

    def lean(q):
        return rotate(q, (.10, -.20, 0.0))

    barrel = Shell(_round((1.52, -2.42, .52), _profile([(.42, 0.0), (.50, .25), (.50, 1.05), (.36, 1.42), (.24, 1.50)]), move=lean), 6, 5, rng, jitter=.14)
    barrel.draw(b, ("ruin_pink", "ruin_dark", "ruin_green"), puff=.02)
    _porthole(b, add((1.52, -2.42, .52), lean((0, 0, 1.50))), lean(Z), .19, rng, frame="ruin_pipe")
    _tube(b, "ruin_pipe", [(-1.55, -2.62, .02), (-1.50, -2.66, .42), (-1.22, -2.52, .72), (-1.02, -2.35, .62)], .13, n=7, foot=True)
    _tube(b, "ruin_pipe", [(.42, -3.05, .12), (.62, -2.98, .20), (1.12, -2.98, .20)], .14, n=7, foot=True)
    _tube(b, "ruin_pink", [(1.12, -2.98, .20), (1.52, -2.98, .20)], .17, n=7, mouth=True)
    _drum_scrap(b, (-3.02, -1.75, .30), .30, .52, (-.6, -.5, .15), "ruin_green", rng, hole=True)
    _tube(b, "ruin_dark", [(-2.75, -.70, 1.55), (-3.10, -.95, 1.75), (-3.35, -.90, 1.45)], .16, n=6, mouth=True)

    _rubble(b, [(-2.6, -2.0, .6, 7, .30), (2.75, -1.55, .6, 8, .34), (0.0, -2.9, 1.2, 5, .20), (3.0, .9, .5, 5, .34), (-3.35, .2, .3, 3, .28)], rng)
    return m


def build_fulgoran_ruin_colossal_1(profile="zenith"):
    """The windowed tower: a leaning clay slab with an oval opening on a curved terrace, a broken pot beside it."""
    rng = random.Random(23104)
    m = ClayModel("fulgoran-ruin-colossal-1")
    b = m.body

    # The pot, its shoulder broken open.
    pot = Shell(_round((-2.18, .10, 0.0), _profile([(1.62, 0.0), (1.52, .55), (1.18, 1.35), (.86, 1.85)]), squash=.90), 14, 6, rng)
    pot.draw(b, wall=.16, puff=.03, inner="ruin_deep", rim="ruin_c", tones=("ruin_a", "ruin_a", "ruin_b", "ruin_core"),
             keep=lambda u, v: v < .84 + .22 * sin(tau * u * 3) and not (.60 < u < .66 and .28 < v < .44))
    _hoop(b, "ruin_green", (-2.18, .10, 1.62), X, Y, .98, .88, .055, n=14, start=radians(150), span=radians(250))
    for a in (30, 85, 140, 200):
        t = radians(a)
        _tube(b, "ruin_pipe", [(-2.18 + .95 * cos(t), .10 + .85 * sin(t), 1.60), (-2.18 + .55 * cos(t), .10 + .5 * sin(t), 2.02), (-1.95, .30, 2.20)], .035, n=4)
    _tangle(b, (-1.95, .30, 2.05), .35, .40, 5, rng)
    _disc(b, "ruin_void", [(-2.18 + 1.42 * cos(tau * k / 14), .10 + 1.27 * sin(tau * k / 14), PIT_FLOOR) for k in range(14)], rng)

    # The terrace: smooth courses, a bent rail along its edge, the grating at its west end.
    terrace = Shell(_round((.55, -.72, 0.0), _profile([(2.62, 0.0), (2.52, .42), (2.38, .46), (2.32, .88)]), squash=.76), 17, 3, rng, jitter=.18)
    terrace.draw(b, puff=.025, tones=("ruin_a", "ruin_b", "ruin_c"))
    _disc(b, "ruin_c", terrace.ring(3), rng, seams=False)
    _hoop(b, "ruin_green", (.55, -.72, .92), X, Y, 2.30, 1.75, .085, n=18, start=radians(172), span=radians(160))
    for k in range(6):
        t = radians(196 + 4.5 * k)
        b.box("ruin_void", (.55 + 2.55 * cos(t), -.72 + 1.94 * sin(t), .46), (.10, .09, .56), rot=(0, 0, t))

    # The slab with the oval opening: its sides stay a hand thick.
    at = _limb([(.10, -.35, .62), (.16, -.28, 1.7), (.28, -.12, 2.80), (.34, -.05, 3.40)],
               lambda v: (1.26 - .30 * v * v, .72 - .20 * v), side=unit((1.0, .16, 0.0)))

    def window(u, v):
        return ((v - .52) / .36) ** 2 + (((u - .75) % 1.0 if u > .25 else u + .25) - (0.0 if u >= .75 else 1.0 if u > .25 else 0.0)) ** 2 / .105 ** 2 > 1.0

    slab = Shell(at, 15, 10, rng, jitter=.16, merge=.20)
    slab.draw(b, keep=window, wall=.16, puff=.03, inner="ruin_inner", rim="ruin_b", tones=("ruin_a", "ruin_a", "ruin_b", "ruin_core"))
    _disc(b, "ruin_c", slab.ring(10), rng, rise=.10, seams=True)
    _wall(b, [(-.39, -.05, 3.32), (1.01, .02, 3.32)], .26, .60, rng, size=.42, tones=("ruin_a", "ruin_b"), drop=.2)
    front, tall = [at(.75, v, .05) for v in (.20, .84)], unit((0, .18, 1.0))
    mid = mul(add(front[0], front[1]), .5)
    _hoop(b, "ruin_green", mid, unit((1.0, .16, 0.0)), tall, .56, .5 * _dist(front[0], front[1]), .06, n=20)

    # Pipes in arches over its back.
    for x, y, reach, high, r in ((.62, .30, 1.30, 4.15, .085), (.95, .35, .72, 3.55, .065), (-.55, .28, -.32, 3.70, .06), (1.45, .55, .62, 3.80, .07)):
        _tube(b, "ruin_pipe", [(x - .35, y - .10, 3.0), (x, y, high - .25), (x + reach * .5, y + .08, high), (x + reach, y + .12, high - .75),
                               (x + reach + .04, y + .12, high - 2.3)], r, n=5, steps=3)

    # The hill of broken walls behind it.
    hill = Shell(_round((2.15, .75, 0.0), _dome(1.72, 2.55, 0.0, .80), squash=.82), 11, 6, rng, jitter=.38)
    hill.draw(b, puff=.10, wall=.24, inner="ruin_deep", rim="ruin_c", tones=("ruin_c", "ruin_b", "ruin_inner", "ruin_dark"),
              keep=lambda u, v: v < .72 + .30 * sin(tau * u * 2.0 + 2.2))
    _disc(b, "ruin_deep", [(2.15 + 1.5 * cos(tau * k / 12), .75 + 1.2 * sin(tau * k / 12), PIT_FLOOR) for k in range(12)], rng)
    _rubble(b, [(2.55, -.35, .8, 12, .40), (2.0, 1.2, .7, 6, .46), (-1.2, -1.6, .8, 9, .26), (1.6, -2.35, 1.0, 8, .28), (-.55, -.95, .5, 9, .16), (3.1, .7, .5, 5, .36)], rng)
    for x, y, s in ((2.75, -1.75, .55), (1.45, -2.45, .42), (3.15, .1, .36)):
        t = rng.uniform(0, tau)
        _plate(b, "ruin_green", [(x + s * cos(t + k * 1.7), y + .8 * s * sin(t + k * 1.7), .10 + .16 * (k % 2)) for k in range(4)][:3], .05, up=Z)
    return m


# ---------------------------------------------------------------------------
# 5. fulgoran-ruin-huge (budget 8,000), four shapes
# ---------------------------------------------------------------------------

def _lintel(p, centre, r, z, start, span, rng, *, squash=1.0, gap=.46, count=5, tones=LIT):
    """A long dark slot round a tower between two courses that swell out: the lower one is its sill."""
    _band(p, "ruin_void", centre, r + .10, z, z + gap, start, span, n=count + 1, squash=squash)
    for k in range(count):
        a = start + span * (k + .5) / count
        turn = (0, 0, atan2(sin(a) * squash, cos(a)))
        long = r * span / count * 1.06
        for high, out, tall in ((z + gap + .13, .10, .30), (z - .10, .13, .26)):
            q = add(centre, ((r + out) * cos(a), (r + out) * sin(a) * squash, high))
            _stone(p, rng.choice(tones), q, (.26, long, tall), rng, turn, .05, foot=high > z)


def _bracket(p, root, way, long, wide, rng, *, slots=6):
    """A clay beam standing out of a wall on a curved foot, its top cut through with slots."""
    way = unit(way)
    side = unit(cross(Z, way))
    tip = add(root, mul(way, long))
    a, b = mul(side, wide / 2), mul(side, -wide / 2)
    top = [add(root, b), add(tip, b), add(tip, a), add(root, a)]
    _plate(p, "ruin_brick", top, .22, up=Z)
    for s in (a, b):
        curve = [add(add(root, s), mul(Z, -.22)), add(add(tip, s), mul(Z, -.22)), add(add(root, mul(way, long * .45)), add(s, mul(Z, -.62))),
                 add(add(root, s), mul(Z, -1.35))]
        n = unit(s)
        curve = curve if dot(cross(sub(curve[1], curve[0]), sub(curve[2], curve[0])), n) > 0 else curve[::-1]
        for i in (1, 2):
            _put(p, "ruin_brick", [curve[0], curve[i], curve[i + 1]], [n] * 3, [(.1, .9), (.9, .9), (.3, .2)])
    under = [add(tip, mul(Z, -.22)), add(add(root, mul(way, long * .45)), mul(Z, -.62)), add(root, mul(Z, -1.35))]
    for q, r in zip(under, under[1:]):
        n = unit(cross(sub(r, q), side))
        quad = [add(q, a), add(q, b), add(r, b), add(r, a)]
        if dot(cross(sub(quad[1], quad[0]), sub(quad[2], quad[0])), n) < 0:
            quad.reverse()
        n = n if n[2] < 0 else mul(n, -1)
        if dot(cross(sub(quad[1], quad[0]), sub(quad[2], quad[0])), n) < 0:
            quad.reverse()
        _put(p, "ruin_c", quad, [n] * 4, [(.1, .1), (.9, .1), (.9, .9), (.1, .9)])
    for k in range(slots):
        q = add(add(root, mul(way, long * (.16 + .80 * k / slots))), mul(Z, .012))
        d, s = mul(way, long * .26 / slots), mul(side, wide * .32)
        _put(p, "ruin_void", [sub(sub(q, s), d), sub(add(q, d), s), add(add(q, d), s), add(sub(q, d), s)], [Z] * 4,
             [(.3, .3), (.7, .3), (.7, .7), (.3, .7)])


def _spike(p, root, way, long, rng, r=.10):
    """A dome's lightning point: its socket, body and needle, with a red-brown lead hanging off it."""
    _lathe(p, root, [("ruin_iron", [(r * 1.5, -.04), (r * 1.4, .10), (r * .8, .14)]), ("ruin_pipe", [(r * .85, .14), (r, .36), (r * .55, .48)]),
                     ("ruin_pipe", [(r * .30, .48), (r * .12, long)])], 6, axis=way)


def _broken_top(p, shell, courses, rng, reach, *, height=.55, count=9):
    ring = [add(q, (0, 0, -.80)) for q in shell.ring(courses, -.12)]
    _disc(p, "ruin_void", ring, rng)
    middle = mul(tuple(map(sum, zip(*ring))), 1.0 / len(ring))
    _tangle(p, middle, reach, height + .55, count, rng)
    return add(middle, (0, 0, .55))


def build_fulgoran_ruin_huge(profile="zenith"):
    """The slotted tower: a round clay foot, a tall slab cut by three dark slots, torn rods in its broken top, a jib."""
    rng = random.Random(23005)
    m = ClayModel("fulgoran-ruin-huge")
    b = m.body
    foot = Shell(_round((.05, 0.0, 0.0), _profile([(2.72, 0.0), (2.58, .9), (2.12, 1.85), (1.90, 2.22)]), squash=.82), 19, 6, rng)

    def whole(u, v):
        a = 360.0 * u
        return not (((a - 243.0) / 17.0) ** 2 + ((v - .72) / .30) ** 2 < 1.0)

    foot.draw(b, LIT, keep=whole, wall=.22, puff=.05, groove=.05, inner="ruin_deep")
    _disc(b, "ruin_b", foot.ring(6), rng, rise=.04, seams=False)
    _disc(b, "ruin_void", [(1.9 * cos(tau * k / 12), 1.5 * sin(tau * k / 12), .5) for k in range(12)], rng)

    r = _profile([(1.52, 0.0), (1.42, 1.6), (1.32, 3.1), (1.20, 3.92)])
    slab = Shell(_round((-.22, .12, 2.08), r, squash=.86, lean=(-.035, .02)), 11, 9, rng)

    def crown(u, v):
        a = 360.0 * u
        return v < .93 + .12 * sin(tau * u + 2.2) and not (225.0 < a < 262.0 and v < .16)

    slab.draw(b, LIT, keep=crown, wall=.20, puff=.05, groove=.05, inner="ruin_deep", rim="ruin_sun")
    middle = _broken_top(b, slab, 9, rng, .78, height=.75, count=11)
    for k, z in enumerate((2.62, 3.72, 4.78)):
        _lintel(b, (-.22 - .035 * (z - 2.08), .12, 0.0), r((z - 2.08) / 3.94)[0], z, radians(-92), radians(98), rng, squash=.86)
    _bracket(b, (-1.42, .42, 4.05), (-1.0, .22, 0.0), 1.42, .46, rng)
    # A box and torn leads on its face, the wreck in the hole below.
    b.box("ruin_dark", (-.98, -.92, 4.72), (.28, .18, .48), bevel=.03, rot=(0, 0, -.6))
    for k in range(4):
        x = -.72 + .10 * k
        _tube(b, "ruin_pink", [add(middle, (-.35 + .1 * k, -.5, .15)), (x - .12, -1.10, 5.35), (x - .16, -1.24, 4.30 - .35 * k)], .035, n=4, steps=3)
    for x, y, z, way in ((-1.12, -1.75, 1.20, (-.55, -.7, .30)), (-.82, -1.80, 1.55, (.2, -.9, -.25)), (-1.38, -1.55, 1.62, (-.6, -.5, -.1))):
        _drum_scrap(b, (x, y, z), .20, .42, way, rng.choice(("ruin_pipe", "ruin_pink", "ruin_green")), rng, hole=True)
    _tube(b, "ruin_pipe", [(-1.05, -1.65, 1.15), (-1.55, -2.10, 1.02), (-1.72, -2.25, .98)], .14, n=7, mouth=True)
    # The jib on the east side with its rope and weight.
    _tube(b, "ruin_dark", [(1.55, -.75, 2.0), (2.15, -.92, 2.62), (3.05, -1.08, 2.88)], .10, n=5, tip=.6)
    _tube(b, "ruin_iron", [(1.40, -.60, 2.72), (3.05, -1.08, 2.94)], .025, n=4)
    b.box("ruin_pipe", (3.08, -1.09, 2.86), (.22, .16, .20), bevel=.02)
    _tube(b, "ruin_iron", [(3.10, -1.10, 2.80), (3.10, -1.10, 1.92)], .018, n=4)
    _lathe(b, (3.10, -1.10, 1.62), [("ruin_pipe", [(0.0, 0.0), (.07, .04), (.07, .26), (.03, .32)])], 6)
    # Pipes round its foot.
    _tube(b, "ruin_pipe", [(1.62, -1.72, 1.12), (1.72, -1.95, 1.12), (1.78, -2.02, .55), (1.70, -2.12, .16), (1.0, -2.38, .15), (.25, -2.42, .15)], .12, n=7, mouth=True)
    _tube(b, "ruin_dark", [(-.95, -2.30, .10), (-.85, -2.36, .42), (-.48, -2.42, .38), (-.30, -2.44, .20)], .11, n=6, mouth=True, foot=True)
    for a in (-108, -96, -84):
        t = radians(a)
        _stone(b, "ruin_sun", (.05 + 2.16 * cos(t), 1.80 * sin(t), 1.72), (.18, .40, .44), rng, (0, -.45, atan2(sin(t) * .82, cos(t))), .05)
    _rubble(b, [(-2.35, -1.75, .7, 9, .30), (-1.7, -2.45, .5, 6, .22), (2.45, -1.2, .5, 4, .26), (-1.25, -1.55, .4, 6, .34)], rng)
    return m


def build_fulgoran_ruin_huge_1(profile="zenith"):
    """The spiked dome: a tower of clay under a green ball of plates set with lightning points."""
    rng = random.Random(23105)
    m = ClayModel("fulgoran-ruin-huge-1")
    b = m.body
    prof = _profile([(2.62, 0.0), (2.45, .8), (2.08, 2.2), (1.92, 3.20)])
    tower = Shell(_round((0.0, 0.0, 0.0), prof, squash=.86), 18, 8, rng)
    tower.draw(b, LIT, puff=.05, groove=.045)
    _disc(b, "ruin_dark", tower.ring(8), rng)
    _band(b, "ruin_holes", O, 1.86, 3.18, 3.56, 0.0, tau, n=18, squash=.90)
    _hoop(b, "ruin_dark", (0, 0, 3.58), X, Y, 1.92, 1.74, .07, n=20)
    dome = Shell(_round((0.0, 0.0, 3.52), lambda v: (2.02 * cos(radians(-8 + 90 * v)), .30 + 1.98 * sin(radians(-8 + 90 * v))), squash=.92), 12, 6, rng, jitter=.24)
    dome.draw(b, ("ruin_green", "ruin_green", "ruin_dark", "ruin_green", "ruin_pink"), puff=.03, groove=.04)
    _disc(b, "ruin_green", dome.ring(6), rng, rise=.02)
    _lathe(b, (0, 0, 5.72), [("ruin_iron", [(.28, 0.0), (.26, .14), (.15, .18)])], 8)
    _spike(b, (0, 0, 5.86), Z, 1.15, rng, r=.14)
    for k, a in enumerate((-160, -122, -84, -38, 0, 42, 90, 138, 178)):
        t, up = radians(a), .30 + .25 * (k % 2) + (.35 if sin(radians(a)) > .3 else 0.0)
        way = unit((cos(t), sin(t) * .92, up))
        _spike(b, add((0, 0, 3.82), (way[0] * 1.95, way[1] * 1.95 * .94, way[2] * 1.95)), way, .95, rng, r=.10)
    for k in range(7):
        a, d = tau * k / 6, .17 if k < 6 else 0.0
        way = unit((-.22 + d * cos(a) * .9, -1.0, .30 + d * sin(a)))
        _porthole(b, add((0, 0, 3.82), (way[0] * 2.08, way[1] * 2.08 * .92, way[2] * 2.05)), way, .12, rng, n=6, frame="ruin_pink")
    # Its broken window, the turret at its side, the belt of plates.
    out = unit((-.06, -1.0, .24))
    _hoop(b, "ruin_dark", (-.12, -1.93, 2.32), X, unit((0, .24, 1.0)), .33, .56, .08, n=14)
    _disc(b, "ruin_void", [add((-.12, -1.92, 2.32), add(mul(X, .32 * cos(tau * k / 12)), mul(unit((0, .24, 1.0)), .55 * sin(tau * k / 12)))) for k in range(12)], rng, up=out)
    side = Shell(_round((-1.62, -1.22, 0.0), _profile([(.92, 0.0), (.72, 1.0), (.55, 1.9), (.52, 2.10)])), 7, 6, rng)
    side.draw(b, LIT, puff=.05)
    cap = Shell(_round((-1.62, -1.22, 2.06), _dome(.55, .52)), 5, 3, rng, jitter=.1)
    cap.draw(b, ("ruin_pink", "ruin_green"), puff=.01)
    _porthole(b, (-1.74, -1.72, 2.16), (-.22, -1.0, .15), .17, rng, frame="ruin_green")
    for k in range(6):
        t = radians(-112 + 13 * k)
        r = prof(1.36 / 3.3)[0] + .05
        b.box("ruin_green" if k % 2 else "ruin_pink", (r * cos(t), r * .86 * sin(t), 1.36), (.12, r * radians(13) * .92, .36), bevel=.04, rot=(0, 0, atan2(sin(t) * .86, cos(t))))
    # In front: the fan's housing, the capsule on its foot, pipes.
    b.box("ruin_brick", (-.42, -2.36, .36), (.80, .48, .72), bevel=.10)
    _plate(b, "ruin_holes", [(-.72, -2.62, .40), (-.12, -2.62, .40), (-.12, -2.57, .66), (-.72, -2.57, .66)], .04, up=(0, -1, 0))
    _fan(b, (-.42, -2.61, .24), (0, -1, .1), .19, rng, blades=7)
    foot = Shell(_round((1.12, -2.10, 0.0), _profile([(.68, 0.0), (.66, .45), (.46, .72)])), 7, 3, rng)
    foot.draw(b, LIT, puff=.05)
    _disc(b, "ruin_c", foot.ring(3), rng)
    barrel = Shell(_round((1.12, -2.10, .66), _profile([(.40, 0.0), (.44, .3), (.42, 1.10), (.26, 1.42), (.10, 1.50)])), 6, 5, rng, jitter=.12)
    barrel.draw(b, ("ruin_pink", "ruin_pink", "ruin_green"), puff=.015)
    _tube(b, "ruin_pipe", [(1.12, -2.10, 2.08), (1.10, -2.12, 2.46), (1.00, -2.20, 2.66), (.90, -2.28, 2.58)], .10, n=6, mouth=True)
    _tube(b, "ruin_pipe", [(.72, -2.16, 1.12), (.40, -2.32, 1.05), (.32, -2.38, .55), (.10, -2.42, .45)], .11, n=6)
    _tube(b, "ruin_dark", [(-.85, -2.42, .45), (-1.05, -2.45, .50), (-1.12, -2.40, .82)], .09, n=6, mouth=True)
    _drum_scrap(b, (-1.86, -.62, 3.02), .24, .42, (-1.0, -.35, .25), "ruin_dark", rng, hole=True)
    for k in range(5):
        t = radians(-30 + 14 * k)
        _tube(b, "ruin_pink", [(1.86 * cos(t), 1.62 * sin(t), 3.30), (2.05 * cos(t), 1.80 * sin(t), 2.75), (2.12 * cos(t + .1), 1.86 * sin(t + .1), 2.1)], .035, n=4, steps=2)
    return m


def build_fulgoran_ruin_huge_2(profile="zenith"):
    """The chimney: a round tower on a drum, its top broken, a beam out of its side and a small domed drum before it."""
    rng = random.Random(23205)
    m = ClayModel("fulgoran-ruin-huge-2")
    b = m.body
    c = (.45, .35)
    drum = Shell(_round((*c, 0.0), _profile([(2.02, 0.0), (1.98, 1.1), (1.78, 1.55)]), squash=.90), 15, 4, rng)
    drum.draw(b, LIT, puff=.05, groove=.05)
    _disc(b, "ruin_b", drum.ring(4), rng, rise=.03)
    for k in range(9):
        t = radians(-150 + 17 * k)
        _stone(b, "ruin_a" if k % 2 else "ruin_core", (c[0] + 1.92 * cos(t), c[1] + 1.72 * sin(t), 1.22), (.20, .50, .42), rng, (0, -.35, atan2(sin(t) * .9, cos(t))), .05)
    tower = Shell(_round((*c, 1.48), _profile([(1.52, 0.0), (1.34, 1.3), (1.18, 2.7), (1.10, 3.35)]), squash=.92), 11, 8, rng)
    tower.draw(b, LIT, wall=.22, puff=.05, groove=.05, inner="ruin_deep", rim="ruin_sun",
               keep=lambda u, v: v < .90 + .14 * sin(tau * (u + .30)) + .05 * sin(tau * u * 3))
    _disc(b, "ruin_void", [(c[0] + .98 * cos(tau * k / 14), c[1] + .90 * sin(tau * k / 14), 4.15) for k in range(14)], rng)
    _bracket(b, (c[0] + 1.05, c[1] + .10, 4.45), (1.0, -.28, 0.0), 1.55, .50, rng, slots=8)
    # The long pipe down its face, two more over its edge, torn leads.
    _tube(b, "ruin_pipe", [(c[0] - .55, c[1] - 1.02, 4.95), (c[0] - .38, c[1] - 1.24, 4.80), (c[0] - .28, c[1] - 1.42, 4.2), (c[0] - .22, c[1] - 1.60, 2.6),
                           (c[0] - .20, c[1] - 1.98, 1.55), (c[0] - .20, c[1] - 2.02, .30), (c[0] - .45, c[1] - 2.06, .14), (c[0] - 1.35, c[1] - 2.0, .16)], .125, n=7, foot=True)
    for z in (1.9, 2.9, 3.8):
        _lathe(b, (c[0] - .24, c[1] - 1.72 + .16 * (z - 1.9), z), [("ruin_iron", [(.17, -.05), (.17, .05)])], 7)
    _tube(b, "ruin_pipe", [(c[0] - .60, c[1] + .35, 4.2), (c[0] - .58, c[1] + .35, 5.15), (c[0] - .28, c[1] + .30, 5.45), (c[0] - .02, c[1] + .22, 5.42)], .085, n=6, mouth=True)
    _tube(b, "ruin_pipe", [(c[0] + .42, c[1] + .30, 4.2), (c[0] + .44, c[1] + .30, 5.60), (c[0] + .52, c[1] + .26, 5.86)], .08, n=6, mouth=True)
    for k in range(5):
        x = c[0] - .95 - .05 * k
        _tube(b, "ruin_pink", [(x + .35, c[1] - .55, 4.75), (x - .10, c[1] - .92 + .06 * k, 4.72), (x - .22, c[1] - 1.0 + .07 * k, 3.72 + .12 * k)], .035, n=4, steps=3)
    # The small drum with its dome.
    s = (-1.62, -1.12)
    small = Shell(_round((*s, 0.0), _profile([(1.06, 0.0), (1.0, .6), (.88, 1.05)])), 9, 4, rng)
    small.draw(b, LIT, puff=.05, groove=.045)
    _disc(b, "ruin_dark", small.ring(4), rng)
    _band(b, "ruin_holes", (*s, 0.0), .80, 1.02, 1.28, 0.0, tau, n=12)
    dome = Shell(_round((*s, 1.24), lambda v: (.88 * cos(radians(-10 + 92 * v)), .16 + .92 * sin(radians(-10 + 92 * v)))), 8, 5, rng, jitter=.2)
    dome.draw(b, ("ruin_green", "ruin_green", "ruin_pink"), puff=.02)
    for k, (x, z) in enumerate(((-.20, .55), (.08, .62), (.32, .45), (-.02, .35))):
        way = unit((x, -1.0, z))
        _porthole(b, add((*s, 1.40), mul(way, .88)), way, .10, rng, n=6)
    _spike(b, (*s, 2.30), Z, 1.55, rng, r=.13)
    _lathe(b, (*s, 3.18), [("ruin_pipe", [(.03, -.10), (.10, 0.0), (.03, .10)])], 6)
    _rubble(b, [(2.0, -1.2, .5, 4, .22), (-.6, -1.9, .4, 3, .18)], rng)
    return m


def build_fulgoran_ruin_huge_3(profile="zenith"):
    """The basin: a broken ring of clay with a wrecked machine lying in it."""
    rng = random.Random(23305)
    m = ClayModel("fulgoran-ruin-huge-3")
    b = m.body

    def crest(u, v):
        a = 360.0 * u
        high = .34 + .10 * sin(a * .19) + .22 * max(0.0, cos(radians(a - 80.0))) + (.62 if 128.0 < a < 172.0 else 0.0) - (.12 if 285.0 < a < 318.0 else 0.0)
        return v < high

    basin = Shell(_round((0.0, 0.0, 0.0), _profile([(2.78, 0.0), (2.70, .45), (2.42, 1.95)]), squash=.80), 23, 6, rng, jitter=.36)
    basin.draw(b, wall=.42, puff=.07, keep=crest, groove=.05, rim="ruin_core", inner=lambda u, v: "ruin_deep" if v < .2 else "ruin_inner")
    _disc(b, "ruin_deep", [(2.44 * cos(tau * k / 22), 1.95 * sin(tau * k / 22), PIT_FLOOR) for k in range(22)], rng)
    for x, y, z, r, h, way, mat in ((-.55, .10, .15, .55, 1.25, (-.35, .35, .95), "ruin_pink"), (.30, .72, .1, .72, .95, (.2, .1, 1.0), "ruin_dark"),
                                    (1.18, .62, .05, .60, .90, (-.1, .2, 1.0), "ruin_dark"), (.42, -.92, .10, .42, .75, (.55, -.25, .80), "ruin_green")):
        hull = Shell(_round((x, y, z), _profile([(r * .9, 0.0), (r, h * .3), (r * .92, h * .75), (r * .5, h)]), move=_toward(way)), 7, 4, rng, jitter=.28)
        hull.draw(b, (mat, mat, "ruin_green", "ruin_dark"), wall=.05, puff=.03, inner="ruin_deep", rim="ruin_dark", keep=lambda u, v, t=rng.random(): v < .86 + .3 * sin(tau * (u + t)))
        _disc(b, mat, hull.ring(4), rng, up=unit(way))
    for points, r in ((((.55, .95, .75), (.75, 1.10, 1.45), (1.35, 1.05, 1.62), (1.62, .85, 1.40)), .17), (((-.15, .05, .9), (-.10, -.25, 1.15), (.18, -.40, .95), (.22, -.45, .55)), .13),
                      (((.75, -1.15, .35), (1.05, -.75, .65), (1.70, -.55, .72), (2.05, .05, 1.15), (2.42, .32, 1.55)), .16), (((.22, -1.35, .30), (.20, -1.15, .95), (.18, -.90, 1.22)), .13),
                      (((-2.35, -1.25, .10), (-2.20, -.95, .55), (-1.92, -.78, .80)), .16)):
        _tube(b, rng.choice(("ruin_pipe", "ruin_dark", "ruin_pipe")), points, r, n=7, mouth=True, foot=True)
    ball = Shell(_round((.95, -2.22, 0.0), lambda v: (.46 * cos(pi * (v - .5) * .96), .40 + .46 * sin(pi * (v - .5) * .96))), 6, 5, rng, jitter=.15)
    ball.draw(b, ("ruin_dark", "ruin_green"), puff=.02)
    _porthole(b, (.78, -2.62, .22), (-.35, -.9, -.2), .10, rng, frame="ruin_sun")
    _drum_scrap(b, (-2.85, .45, .10), .30, .60, (-.4, .5, .4), "ruin_pink", rng, hole=True)
    for x, y in ((-2.72, -1.15), (-2.55, .82)):
        _stone(b, "ruin_dark", (x, y, .18), (.52, .40, .34), rng, (.1, .2, .5))
    _rubble(b, [(-1.75, -.65, .55, 8, .52), (-2.05, .95, .4, 5, .46), (.15, -1.85, .5, 7, .26), (1.75, -1.0, .5, 5, .40), (1.1, .1, .6, 8, .20)], rng)
    return m


# ---------------------------------------------------------------------------
# Checks and the command line
# ---------------------------------------------------------------------------

BUILDERS = {
    "fulgoran-ruin-vault": build_fulgoran_ruin_vault,
    "fulgoran-ruin-attractor": build_fulgoran_ruin_attractor,
    "fulgoran-ruin-stonehenge": build_fulgoran_ruin_stonehenge,
    "fulgoran-ruin-stonehenge-1": build_fulgoran_ruin_stonehenge_1,
    "fulgoran-ruin-colossal": build_fulgoran_ruin_colossal,
    "fulgoran-ruin-colossal-1": build_fulgoran_ruin_colossal_1,
    "fulgoran-ruin-huge": build_fulgoran_ruin_huge,
    "fulgoran-ruin-huge-1": build_fulgoran_ruin_huge_1,
    "fulgoran-ruin-huge-2": build_fulgoran_ruin_huge_2,
    "fulgoran-ruin-huge-3": build_fulgoran_ruin_huge_3,
}


def variants(name, builders=None):
    """The shapes of one kind: `name` and `name-1`, `name-2`..."""
    return [fn() for key, fn in (builders or BUILDERS).items() if key == name or key.rpartition("-")[0] == name]


def _verify_model(m):
    """Validate zero degenerate tris, unit normals, UVs in [0,1], <=16 swatches & budget."""
    tris = 0
    swatches = set()
    names = [p.name for p in m.parts]
    assert len(names) == len(set(names)), f"duplicate part names in {m.name}: {names}"
    for p in m.parts:
        assert p.groups, f"empty part {p.name} in {m.name}"
        for _, (verts, idxs) in p.groups.items():
            tris += len(idxs) // 3
            for i in range(0, len(idxs), 3):
                a, b, c = [verts[k][0] for k in idxs[i:i + 3]]
                n = cross(sub(b, a), sub(c, a))
                assert dot(n, n) > 1e-20, f"degenerate tri in {m.name}/{p.name}"
            for _, n, uv in verts:
                assert abs(dot(n, n) - 1.0) < 1e-4, f"non-unit normal in {m.name}/{p.name}"
                assert all(0.0 <= v <= 1.0 for v in uv), f"bad uv in {m.name}/{p.name}: {uv}"
                swatches.add(int(finish.GRID * uv[0]) + finish.GRID * int(finish.GRID * uv[1]))
    assert len(swatches) <= 16, f"{m.name} uses {len(swatches)} swatches (>16)"
    budget = BUDGETS.get(m.name, BUDGET)
    assert tris <= budget, f"{m.name} has {tris} tris (> budget {budget})"
    return tris, len(swatches)


def validate():
    """Build and check every model here, returning its triangles, swatches and budget."""
    results = {}
    for fn in BUILDERS.values():
        m = fn()
        tris, sw = _verify_model(m)
        results[m.name] = {"tris": tris, "swatches": sw, "budget": BUDGETS.get(m.name, BUDGET)}
    return results


def build_all(out_dir=PACK):
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    for fn in BUILDERS.values():
        m = fn()
        tris, sw = _verify_model(m)
        m.save(out_dir / f"{m.name}.glb")
        print(f"{m.name:28s}  {tris:6d} / {BUDGETS.get(m.name, BUDGET):5d} tris  {sw:2d} swatches")
    print(f"Exported {len(BUILDERS)} GLBs to {out_dir}")


if __name__ == "__main__":
    import sys
    out = Path(sys.argv[1]) if len(sys.argv) > 1 else PACK
    build_all(out)
