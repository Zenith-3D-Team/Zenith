"""Gleba's plants grown by rule: the farm plants yumako tree and jellystem in four shapes each (`-1` to `-3` beside the
plain one), the boompuff in four, sunnycomb, hairyclubnub, slipstack and stingfrond. gleba.py imports this file; its
other plants grow along their sprites' skeletons (plant_skeletons.py). The models these plants had before are kept as
`<name>-old.glb` for the client's --gleba-plants=old; nothing builds those any more.

Every shape is a few curves and numbers written here, with a seed for the small things, so a new one is a new entry in
YUMAKO, JELLY or BOOM. Sizes follow Factorio's plants from its camera: a plant's top stands as high on the screen as its
pictures' tops do on average (client/tests/gleba_plants_test.gd TOPS). Colours are numbers near what the pictures show in
the light. Two kinds of material (bake_pbr.py bakes them by the start of the name): `flesh_stem_*`, a plant's trunk,
which is darker only in its deepest folds, and `flesh_bloom_*`, what Factorio draws on the harvest layer (fruit, caps,
hair, puffs): clean, without baked darkening.

Nothing here needs Blender: noblender.py builds the same shapes to the vertex.
"""

import math

import bmesh
from mathutils import Vector

import kit
from kit import Part, model
from space_kit import catmull

TAU = math.tau

kit.MATERIALS.update({
    # Yumako tree: dark roots, orange-brown branches, red fruit.
    "flesh_stem_yumako_root": ("5d4a30", 0.8, 0.0, None, 0),
    "flesh_stem_yumako": ("92603a", 0.75, 0.0, None, 0),
    "flesh_bloom_yumako": ("b4362e", 0.45, 0.0, None, 0),
    "flesh_bloom_yumako_dark": ("8e2422", 0.5, 0.0, None, 0),
    # Jellystem: pink fronds from a dark foot, pale fruit along their rims.
    "flesh_stem_jelly": ("9a7076", 0.55, 0.0, None, 0),
    "flesh_stem_jelly_fold": ("5f3c42", 0.65, 0.0, None, 0),
    "flesh_bloom_jelly": ("d8b6b4", 0.45, 0.0, None, 0),
    "flesh_bloom_jelly_seam": ("c49498", 0.5, 0.0, None, 0),
    # Boompuff: a stump, cream at its top, and its puffs from the lowest up in three colourings (Factorio's fourteen
    # pictures are seven in ochre to yellow and the same seven in pink-red).
    "flesh_stem_boom_root": ("5c4630", 0.8, 0.0, None, 0),
    "flesh_stem_boom": ("886c4c", 0.75, 0.0, None, 0),
    "flesh_stem_boom_pale": ("a89470", 0.75, 0.0, None, 0),
    "flesh_bloom_ochre_low": ("a85a26", 0.7, 0.0, None, 0),
    "flesh_bloom_ochre": ("ba7830", 0.7, 0.0, None, 0),
    "flesh_bloom_ochre_top": ("d09a40", 0.7, 0.0, None, 0),
    "flesh_bloom_rose_low": ("9c3c34", 0.7, 0.0, None, 0),
    "flesh_bloom_rose": ("b8543e", 0.7, 0.0, None, 0),
    "flesh_bloom_rose_top": ("c0664e", 0.7, 0.0, None, 0),
    "flesh_bloom_yellow_low": ("a5662c", 0.7, 0.0, None, 0),
    "flesh_bloom_yellow": ("b8803a", 0.7, 0.0, None, 0),
    "flesh_bloom_yellow_top": ("c89440", 0.7, 0.0, None, 0),
    # Sunnycomb: a pale comb full of dark holes under clear yellow cups.
    "flesh_stem_comb": ("85764f", 0.8, 0.0, None, 0),
    "flesh_stem_comb_foot": ("5c5038", 0.85, 0.0, None, 0),
    "flesh_stem_comb_hole": ("3a301e", 0.9, 0.0, None, 0),
    "flesh_bloom_sunny": ("e0b52e", 0.5, 0.0, None, 0),
    "flesh_bloom_sunny_well": ("8c6414", 0.7, 0.0, None, 0),
    # Hairyclubnub: brown coils with wine-red nubs, blue-white hair hanging from the clubs.
    "flesh_stem_club": ("745a3c", 0.75, 0.0, None, 0),
    "flesh_stem_club_root": ("4e3c2a", 0.85, 0.0, None, 0),
    "flesh_stem_nub": ("7c3238", 0.55, 0.0, None, 0),
    "flesh_bloom_club": ("7d6a80", 0.6, 0.0, None, 0),
    "flesh_bloom_hair": ("9fb0d8", 0.45, 0.0, None, 0),
    "flesh_bloom_hair_tip": ("e8ecff", 0.4, 0.0, None, 0),
    # Slipstack: violet tubes, darker towards the ground, glossy domes.
    "flesh_stem_slip_foot": ("4c3038", 0.7, 0.0, None, 0),
    "flesh_stem_slip": ("6c4e74", 0.6, 0.0, None, 0),
    "flesh_stem_slip_top": ("907898", 0.55, 0.0, None, 0),
    "flesh_stem_slip_well": ("241820", 0.9, 0.0, None, 0),
    "flesh_bloom_slip_dome": ("5d7488", 0.2, 0.0, None, 0),
    # Stingfrond: a grey-green stalk. Its tendrils have the colour Factorio shows in the light, and a faint light of
    # their own, about as bright as the brightest of its light picture (stingfrond-harvest-glow.png): without one the
    # client would let them shine in their whole colour, by day too.
    "flesh_stem_sting_root": ("434a3e", 0.85, 0.0, None, 0),
    "flesh_stem_sting": ("6c8478", 0.7, 0.0, None, 0),
    "flesh_stem_sting_frill": ("93b0a4", 0.55, 0.0, None, 0),
    "flesh_cyan": ("8cb4bb", 0.4, 0.0, "2e5a58", 1),
})


# ---------------------------------------------------------------------------------------------
# Shapes.

def taller(points, by):
    """`points` with their heights `by` times as high."""
    return [(x, y, z * by) for x, y, z in points]


def plant_part(name="body", pivot=(0.0, 0.0, 0.0)):
    p = Part(name, pivot)
    p.sharp_angle = 80.0  # few sides, but flesh: shaded round
    return p


def waves(seed, size):
    """A smooth field of -1 to 1 over space, its swells about `size` tiles long (the same with and without Blender)."""
    rnd = kit.rng(seed)
    parts = []
    for _ in range(5):
        d = Vector((rnd.uniform(-1, 1), rnd.uniform(-1, 1), rnd.uniform(-1, 1))).normalized()
        parts.append((d * (rnd.uniform(0.7, 1.4) * math.pi / size), rnd.uniform(0, TAU)))
    return lambda q: sum(math.sin(q.dot(k) + ph) for k, ph in parts) / 3.0


def between(values, t):
    """`values` spread evenly over 0 to 1, read at `t`."""
    at = min(max(t, 0.0), 1.0) * (len(values) - 1)
    i = min(int(at), len(values) - 2)
    return values[i] + (values[i + 1] - values[i]) * (at - i)


def loft(p, rings, mat, start=None, end=None):
    """Quads between `rings` (lists of as many points each), shut at either end by a fan to `start` / `end` (a point;
    None leaves it open). `mat` is a material or a function of the band's and the side's number."""
    of = mat if callable(mat) else (lambda _i, _k: mat)
    bm = bmesh.new()
    verts = [[bm.verts.new(q) for q in ring] for ring in rings]
    n = len(rings[0])
    # Which way round is outwards, from one side of the first band.
    c = sum((Vector(q) for q in rings[0]), Vector((0.0, 0.0, 0.0))) / n
    a, b, up = Vector(rings[0][0]), Vector(rings[0][1]), Vector(rings[1][0])
    out = (b - a).cross(up - a).dot((a + b) / 2 - c) >= 0

    def face(quad, i, k):
        f = bm.faces.new(quad if out else list(reversed(quad)))
        f.material_index = p._mat_index(of(i, k))

    for i in range(len(rings) - 1):
        for k in range(n):
            j = (k + 1) % n
            face([verts[i][k], verts[i][j], verts[i + 1][j], verts[i + 1][k]], i, k)
    if start is not None:
        tip = bm.verts.new(start)
        for k in range(n):
            face([verts[0][(k + 1) % n], verts[0][k], tip], 0, k)
    if end is not None:
        tip = bm.verts.new(end)
        for k in range(n):
            face([verts[-1][k], verts[-1][(k + 1) % n], tip], len(rings) - 2, k)
    bm.normal_update()
    p.merge(bm, None, mats=list(p.mats))
    bm.free()


class Limb:
    """A grown branch through `points`: `radii` are spread evenly along it, `flat` is its thickness as a share of its
    width (a frond), `wide` the way its width lies, `lumpy` how much its skin swells and dips. Its tip is round."""

    def __init__(self, points, radii, segs=7, steps=3, flat=1.0, wide=None, lumpy=0.0, seed=0, swell=0.35):
        self.path = catmull(points, steps)
        self.radii = radii
        self.segs, self.flat, self.lumpy = segs, flat, lumpy
        self.field = waves(seed, swell)
        self.wander = kit.rng(seed).uniform(0, TAU)
        self.frames = []
        side = Vector(wide) if wide is not None else None
        last = len(self.path) - 1
        for i in range(last + 1):
            along = (self.path[min(last, i + 1)] - self.path[max(0, i - 1)]).normalized()
            if side is None:
                side = along.orthogonal()
            across = side - along * side.dot(along)
            if across.length < 1e-5:
                across = along.orthogonal()
            across = across.normalized()
            if wide is None:
                side = across  # carried along, so the skin doesn't twist
            self.frames.append((along, across, along.cross(across)))

    def at(self, t):
        """(place, along, across, up, half width) at the share `t` of its length."""
        x = min(max(t, 0.0), 1.0) * (len(self.path) - 1)
        i = min(int(x), len(self.path) - 2)
        q = self.path[i].lerp(self.path[i + 1], x - i)
        return (q,) + self.frames[int(round(x))] + (between(self.radii, t),)

    def skin(self, t, angle, lift=0.0):
        """(place, outwards) on its skin, `angle` round it from its width's direction."""
        q, along, across, up, r = self.at(t)
        out = across * math.cos(angle) + up * (math.sin(angle) * self.flat)
        s = q + out * (r * self._bump(q + out * r))
        n = (across * (math.cos(angle) * self.flat) + up * math.sin(angle)).normalized()
        return s + n * lift, n

    def _bump(self, q):
        return 1.0 + self.lumpy * self.field(q) if self.lumpy else 1.0

    def draw(self, p, mat, tip=0.7, foot=False):
        """Into part `p`; `mat` a material, or a function of the share of its length. `tip` 0 leaves the end open."""
        n = len(self.path)
        rings = []
        for i, q in enumerate(self.path):
            r = between(self.radii, i / (n - 1))
            rings.append(self._ring(q, self.frames[i], r))
        if callable(mat):  # its border runs a little to and fro round the branch
            wander = [0.05 * math.sin(2.4 * k + self.wander) for k in range(self.segs)]
            of = lambda i, k: mat(min(max((i + 0.5) / (n - 1) + wander[k], 0.0), 1.0))  # noqa: E731
        else:
            of = mat
        end = None
        if tip:
            r = self.radii[-1]
            along = self.frames[-1][0]
            rings.append(self._ring(self.path[-1] + along * (r * tip * 0.6), self.frames[-1], r * 0.7))
            end = self.path[-1] + along * (r * tip)
        loft(p, rings, of, start=self.path[0] if foot else None, end=end)
        return self

    def _ring(self, q, frame, r):
        _, across, up = frame
        ring = []
        for k in range(self.segs):
            a = TAU * k / self.segs
            d = across * math.cos(a) + up * (math.sin(a) * self.flat)
            ring.append(q + d * (r * self._bump(q + d * r)))
        return ring


def ball(p, centre, axis, length, radius, mat, segs=8, rings=5, ribs=0.0):
    """A round body `length` long along `axis`, `radius` about it; `ribs` lets every second side stand back."""
    axis = Vector(axis).normalized()
    u = axis.orthogonal().normalized()
    v = axis.cross(u)
    c = Vector(centre)
    loops = []
    for i in range(1, rings):
        t = math.pi * i / rings
        r = radius * math.sin(t)
        loops.append([c - axis * (math.cos(t) * length / 2)
                      + (u * math.cos(TAU * k / segs) + v * math.sin(TAU * k / segs)) * (r * (1.0 - ribs * (k % 2)))
                      for k in range(segs)])
    loft(p, loops, mat, start=c - axis * (length / 2), end=c + axis * (length / 2))


def spike(p, at, out, length, radius, mat, sides=3):
    """A small cone standing on a skin."""
    out = Vector(out).normalized()
    u = out.orthogonal().normalized()
    v = out.cross(u)
    foot = [at + (u * math.cos(TAU * k / sides) + v * math.sin(TAU * k / sides)) * radius for k in range(sides)]
    bm = bmesh.new()
    tip = bm.verts.new(at + out * length)
    ring = [bm.verts.new(q) for q in foot]
    for k in range(sides):
        bm.faces.new([ring[k], ring[(k + 1) % sides], tip])
    bm.normal_update()
    p.merge(bm, mat)
    bm.free()


def disc(p, at, out, radius, mat, sides=6, squash=1.0):
    """A flat spot on a skin (a hole's dark inside)."""
    out = Vector(out).normalized()
    u = out.orthogonal().normalized()
    v = out.cross(u) * squash
    bm = bmesh.new()
    bm.faces.new([bm.verts.new(at + (u * math.cos(TAU * k / sides) + v * math.sin(TAU * k / sides)) * radius)
                  for k in range(sides)])
    bm.normal_update()
    p.merge(bm, mat)
    bm.free()


def cup(p, at, out, radius, rim, well, sides=6):
    """A small open cup standing on a skin: its wall and lip in `rim`, its hollow in `well`."""
    out = Vector(out).normalized()
    u = out.orthogonal().normalized()
    v = out.cross(u)
    rings = [[at + out * (h * radius) + (u * math.cos(TAU * k / sides) + v * math.sin(TAU * k / sides)) * (r * radius)
              for k in range(sides)] for r, h in ((0.75, -0.3), (1.0, 0.5), (0.55, 0.75))]
    loft(p, rings, rim)
    disc(p, at + out * (0.6 * radius), out, 0.62 * radius, well, sides)


def roots(p, rnd, count, spread, height, thick, mat, segs=5, start=0.12):
    """Roots from a trunk's foot out over the ground, each a little crooked, their ends in it."""
    for i in range(count):
        a = TAU * (i + rnd.uniform(-0.25, 0.25)) / count
        far = spread * rnd.uniform(0.75, 1.1)
        bend = a + rnd.uniform(-0.5, 0.5)
        r = thick * rnd.uniform(0.8, 1.15)
        Limb([(math.cos(a) * start, math.sin(a) * start, height * rnd.uniform(0.8, 1.1)),
              (math.cos(a) * far * 0.45, math.sin(a) * far * 0.45, height * 0.42 + r * 0.4),
              (math.cos(bend) * far * 0.8, math.sin(bend) * far * 0.8, r * 0.45),
              (math.cos(bend) * far, math.sin(bend) * far, -r * 0.4)],
             [r, r * 0.95, r * 0.75, r * 0.45], segs=segs, steps=2, lumpy=0.18, seed=rnd.random()).draw(p, mat, tip=0.5)


# ---------------------------------------------------------------------------------------------
# Yumako tree: a trunk of strands twisting up out of splayed roots, crooked boughs, a fruit on every twig.

# name -> (seed, height and lean of the trunk's head, the boughs: [points from the head, twigs as (share of the bough,
# way out, length)]). Points are (x, y, z) in tiles, their heights YUMAKO_TALL times that.
YUMAKO_TALL = 1.12
YUMAKO = {
    "yumako-tree": (11, (-0.05, 0.05, 2.45), [
        ([(-0.35, 0.1, 0.75), (-0.75, 0.0, 1.45), (-0.62, 0.15, 2.3), (-0.95, 0.05, 3.1)],
         [(0.45, (-0.75, 0.2, 0.55), 0.7), (0.62, (0.7, -0.35, 0.6), 0.75), (0.8, (0.2, 0.75, 0.6), 0.6),
          (0.88, (-0.7, -0.45, 0.4), 0.6)]),
        ([(0.4, -0.1, 0.4), (0.75, 0.05, 0.95), (1.05, -0.15, 1.45)],
         [(0.5, (0.1, 0.6, 0.8), 0.55), (0.68, (0.75, -0.3, 0.35), 0.55), (0.85, (0.0, -0.7, 0.6), 0.5)]),
        ([(0.1, 0.35, 0.5), (0.05, 0.65, 1.1), (0.25, 0.85, 1.7)],
         [(0.6, (-0.5, 0.6, 0.6), 0.5), (0.8, (0.65, 0.4, 0.55), 0.55)]),
    ]),
    "yumako-tree-1": (23, (0.1, 0.0, 2.2), [
        ([(0.35, 0.05, 0.7), (0.8, 0.2, 1.25), (1.35, 0.1, 1.8), (1.55, 0.3, 2.45)],
         [(0.35, (0.2, -0.75, 0.6), 0.65), (0.55, (0.0, 0.8, 0.6), 0.65), (0.7, (0.75, -0.4, 0.3), 0.7),
          (0.85, (-0.6, 0.2, 0.8), 0.6), (0.9, (0.7, 0.4, 0.4), 0.55)]),
        ([(-0.45, 0.0, 0.3), (-0.95, -0.15, 0.5), (-1.35, -0.05, 1.0)],
         [(0.55, (-0.2, 0.6, 0.75), 0.5), (0.75, (-0.4, -0.7, 0.5), 0.5)]),
        ([(-0.1, -0.35, 0.75), (-0.2, -0.65, 1.35)], [(0.7, (-0.6, -0.4, 0.6), 0.5)]),
    ]),
    "yumako-tree-2": (37, (0.0, -0.05, 1.75), [
        ([(-0.5, 0.0, 0.6), (-1.0, 0.2, 1.4), (-1.05, 0.05, 2.35), (-1.5, 0.1, 3.0)],
         [(0.5, (-0.8, -0.2, 0.4), 0.65), (0.7, (0.55, 0.5, 0.65), 0.65), (0.88, (0.3, -0.6, 0.7), 0.6)]),
        ([(0.55, 0.05, 0.55), (1.05, -0.1, 1.2), (1.25, 0.1, 2.0), (1.65, 0.0, 2.6)],
         [(0.45, (0.2, -0.75, 0.55), 0.6), (0.65, (0.8, 0.3, 0.3), 0.65), (0.8, (-0.5, 0.5, 0.7), 0.6),
          (0.92, (0.4, -0.6, 0.6), 0.5)]),
        ([(0.0, 0.5, 0.5), (0.15, 0.85, 1.05)], [(0.75, (-0.6, 0.5, 0.5), 0.5)]),
    ]),
    "yumako-tree-3": (41, (0.05, 0.1, 2.0), [
        ([(0.25, 0.1, 0.9), (0.6, 0.0, 1.8), (0.5, 0.2, 2.6), (0.85, 0.1, 3.4)],
         [(0.4, (0.75, -0.3, 0.5), 0.6), (0.6, (-0.65, 0.3, 0.7), 0.65), (0.78, (0.2, 0.75, 0.55), 0.55),
          (0.9, (-0.5, -0.5, 0.6), 0.55)]),
        ([(-0.45, 0.1, 0.55), (-0.75, -0.1, 1.15), (-1.15, 0.0, 1.6)],
         [(0.55, (0.1, -0.7, 0.65), 0.5), (0.75, (-0.7, 0.45, 0.4), 0.55)]),
        ([(0.2, -0.45, 0.5), (0.5, -0.8, 0.9), (0.6, -1.05, 1.45)], [(0.7, (0.7, -0.1, 0.6), 0.5)]),
    ]),
}


def yumako(name):
    seed, head, boughs = YUMAKO[name]
    rnd = kit.rng(seed)
    p = plant_part()
    head = Vector(taller([head], YUMAKO_TALL)[0])
    root, bark = "flesh_stem_yumako_root", "flesh_stem_yumako"
    roots(p, rnd, 9, 1.0, 0.55, 0.12, root)
    # The trunk: strands that stand apart at the foot and wind round one another up to the head.
    for i in range(6):
        a = TAU * (i + rnd.uniform(-0.2, 0.2)) / 6
        turn = rnd.uniform(0.7, 1.5)
        points = []
        for t in (0.0, 0.3, 0.6, 0.85, 1.0):
            wide = between([0.58, 0.42, 0.25, 0.2, 0.12], t)
            q = head * t
            points.append((q.x + wide * math.cos(a + turn * t), q.y + wide * math.sin(a + turn * t), head.z * t - 0.05))
        r = rnd.uniform(0.11, 0.16)
        Limb(points, [r, r * 0.9, r * 0.95, r], segs=6, steps=2, lumpy=0.22, seed=rnd.random()).draw(
            p, lambda t: root if t < 0.5 else bark)
    for points, twigs in boughs:
        path = [head - Vector((0.0, 0.0, 0.25))] + [head + Vector(q) for q in taller(points, YUMAKO_TALL)]
        bough = Limb(path, [0.18, 0.13, 0.11, 0.07], segs=6, steps=3, lumpy=0.35, seed=rnd.random(), swell=0.22).draw(
            p, bark, tip=0.4)
        # A thinner one that climbs round it.
        turn = rnd.uniform(0, TAU)
        Limb([bough.skin(0.8 * j / 6, turn + 1.25 * j, 0.02)[0] for j in range(7)], [0.075, 0.06, 0.05, 0.035], segs=4, steps=2,
             seed=rnd.random()).draw(p, bark, tip=0.5)
        _fruit(p, bough.path[-1], bough.frames[-1][0], rnd)
        for t, way, length in twigs:
            q, along, _, _, r = bough.at(t)
            way = Vector(way).normalized()
            tip = q + way * length + Vector((0.0, 0.0, 0.1 * length))
            mid = q + way * (length * 0.5) + along * (0.12 * length)
            twig = Limb([q, mid, tip], [r * 0.7, 0.055, 0.04], segs=5, steps=2, seed=rnd.random()).draw(p, bark, tip=0)
            _fruit(p, twig.path[-1], twig.frames[-1][0], rnd)
        # A bare stub or two.
        for _ in range(2):
            t = rnd.uniform(0.25, 0.75)
            at, out = bough.skin(t, rnd.uniform(0, TAU))
            spike(p, at - out * 0.04, out + Vector((0.0, 0.0, rnd.uniform(-0.8, 0.4))), rnd.uniform(0.2, 0.34), 0.045, bark, 4)
    return p


def _fruit(p, at, way, rnd):
    r = rnd.uniform(0.165, 0.2)
    way = (Vector(way) + Vector((0.0, 0.0, 0.4))).normalized()
    # Pitted, as a yumako is: every second patch of its skin darker and a little deeper.
    ball(p, at + way * (r * 0.75), way, 2.0 * r, r,
         lambda i, k: "flesh_bloom_yumako_dark" if (i + k) % 2 and i in (1, 3) else "flesh_bloom_yumako", segs=10, rings=6)


# ---------------------------------------------------------------------------------------------
# Jellystem: a ridged stalk opening into cupped fronds that curl, with pale fruit all along their rims.

# name -> (seed, the stalk's points, its radii, fronds: [points, half widths, the way the width lies, fruits a side]).
# Heights are JELLY_TALL times those.
JELLY_TALL = 1.14
JELLY = {
    "jellystem": (5, [(0.0, 0.0, -0.05), (0.05, 0.0, 0.7), (-0.08, 0.05, 1.5), (0.0, 0.1, 2.1)], [0.52, 0.36, 0.34, 0.42], [
        ([(0.0, 0.1, 1.7), (0.1, 0.1, 2.4), (-0.15, 0.1, 3.2), (0.05, 0.15, 4.0), (0.35, 0.1, 4.7)],
         [0.4, 0.62, 0.72, 0.62, 0.2], (1.0, 0.25, 0.0), 6),
        ([(0.1, -0.05, 1.3), (0.5, -0.2, 1.9), (0.62, -0.35, 2.5)], [0.26, 0.4, 0.16], (0.6, 0.8, 0.2), 3)]),
    "jellystem-1": (17, [(0.0, 0.0, -0.05), (0.0, 0.0, 0.6), (0.12, 0.0, 1.2), (0.35, 0.05, 1.7)], [0.55, 0.4, 0.38, 0.4], [
        ([(0.25, 0.0, 1.35), (0.65, 0.05, 2.0), (1.0, 0.1, 2.8), (1.15, 0.05, 3.6), (0.8, 0.1, 4.2)],
         [0.36, 0.52, 0.6, 0.55, 0.2], (-0.55, 0.7, 0.45), 6),
        ([(0.05, -0.05, 1.1), (-0.4, -0.1, 1.7), (-0.75, 0.0, 2.45), (-0.7, 0.05, 3.0)], [0.3, 0.46, 0.45, 0.16],
         (0.6, 0.75, 0.3), 4)]),
    "jellystem-2": (29, [(0.0, 0.0, -0.05), (0.02, 0.0, 0.7), (0.0, 0.05, 1.3)], [0.55, 0.38, 0.4], [
        ([(-0.05, 0.0, 1.0), (-0.5, 0.05, 1.7), (-0.95, 0.0, 2.5), (-1.25, 0.05, 3.3), (-0.95, 0.1, 3.9)],
         [0.34, 0.5, 0.6, 0.5, 0.2], (0.6, 0.7, 0.3), 5),
        ([(0.05, 0.0, 1.0), (0.5, -0.05, 1.7), (0.95, 0.05, 2.5), (1.2, 0.0, 3.4), (0.9, -0.05, 4.1)],
         [0.34, 0.52, 0.62, 0.52, 0.2], (-0.6, 0.7, 0.3), 5)]),
    "jellystem-3": (43, [(0.0, 0.0, -0.05), (-0.05, 0.0, 0.8), (0.05, 0.05, 1.7), (-0.05, 0.05, 2.5)], [0.58, 0.44, 0.42, 0.46], [
        ([(0.0, 0.05, 1.6), (-0.1, 0.0, 2.5), (-0.4, 0.05, 3.5), (-0.55, 0.1, 4.5), (-0.2, 0.1, 5.2)],
         [0.46, 0.66, 0.74, 0.62, 0.2], (0.95, -0.35, 0.1), 7),
        ([(0.1, 0.0, 1.4), (0.5, 0.2, 2.1), (0.65, 0.3, 2.9), (0.4, 0.3, 3.5)], [0.3, 0.46, 0.46, 0.16],
         (0.7, -0.7, 0.2), 4)]),
}


def jelly(name):
    seed, stalk, radii, fronds = JELLY[name]
    rnd = kit.rng(seed)
    p = plant_part()
    flesh, fold = "flesh_stem_jelly", "flesh_stem_jelly_fold"
    roots(p, rnd, 10, 0.95, 0.45, 0.15, fold)
    trunk = Limb(taller(stalk, JELLY_TALL), radii, segs=12, steps=4, lumpy=0.16, seed=seed, swell=0.3)
    trunk.draw(p, lambda t: fold if t < 0.3 else flesh)
    for k in range(7):  # ridges of flesh running up the stalk
        a = TAU * k / 7 + rnd.uniform(-0.2, 0.2)
        turn = rnd.uniform(-0.5, 0.5)
        Limb([trunk.skin(t, a + turn * t)[0] for t in (0.05, 0.35, 0.7, 0.95)], [0.13, 0.09, 0.08, 0.05], segs=5, steps=2,
             seed=rnd.random()).draw(p, lambda t: fold if t < 0.3 else flesh)
    for points, widths, wide, fruits in fronds:
        frond = Limb(taller(points, JELLY_TALL), widths, segs=10, steps=4, flat=0.36, wide=wide, lumpy=0.12, seed=rnd.random(),
                     swell=0.4)
        frond.draw(p, flesh)
        # A dark midrib on both faces of the frond, and veins from it out to the rim.
        for face in (-math.pi / 2, math.pi / 2):
            Limb([frond.skin(t, face, -0.02)[0] for t in (0.1, 0.35, 0.6, 0.88)], [0.075, 0.07, 0.055, 0.025], segs=4,
                 steps=2).draw(p, fold)
            for k in range(6):
                t = 0.2 + 0.1 * k
                turn = 0.32 * math.pi * (1 if k % 2 else -1)
                Limb([frond.skin(t + 0.05 * j, face + turn * j, -0.012)[0] for j in range(3)], [0.045, 0.035, 0.015], segs=3,
                     steps=1).draw(p, fold, tip=0)
        for i in range(fruits):
            t = 0.2 + 0.75 * (i + rnd.uniform(-0.15, 0.15)) / max(1, fruits - 1)
            for side in (0.0, math.pi):
                _jellynut(p, frond, t + (0.05 if side else 0.0), side, rnd)
        _jellynut(p, frond, 1.0, None, rnd)
    return p


def _jellynut(p, frond, t, side, rnd):
    """One pale fruit on a frond's rim (`side`), or on its tip (None): kernels in rows, pink in the seams between."""
    if side is None:
        at, out = frond.path[-1], frond.frames[-1][0]
    else:
        at, out = frond.skin(min(t, 0.97), side + rnd.uniform(-0.35, 0.35))
    size = rnd.uniform(0.18, 0.23)
    along = frond.at(t)[1]
    axis = (out * 0.75 + along * rnd.uniform(0.3, 0.8) + Vector((0.0, 0.0, 0.2))).normalized()
    ball(p, at + out * (size * 0.35), axis, size * 2.5, size,
         lambda i, k: "flesh_bloom_jelly_seam" if k % 2 else "flesh_bloom_jelly", segs=10, rings=5, ribs=0.14)


# ---------------------------------------------------------------------------------------------
# Boompuff: flattened balls full of short spines on a pale stump, the top one with a crater.

# name -> (seed, colouring, the stump's half width and height, puffs from the lowest: [half width, height, x, y]).
# Each stands for some of Factorio's pictures, in colour, number of puffs and height; where the bridge tells which one a
# boompuff has, the client draws that one's (model_library.gd PICTURE_SHAPES).
BOOM = {
    "boompuff": (3, "ochre", (0.92, 1.35), [(0.9, 1.06, 0.03, 0.0), (0.82, 0.98, -0.04, 0.05), (0.68, 0.86, 0.03, 0.02)]),
    "boompuff-1": (13, "rose", (0.86, 2.25), [(0.86, 1.12, 0.04, 0.03), (0.74, 1.02, -0.05, 0.0)]),
    "boompuff-2": (31, "yellow", (0.74, 1.85), [(0.8, 0.94, 0.05, 0.02)]),
    "boompuff-3": (37, "rose", (0.92, 1.85), [(0.84, 0.98, -0.04, 0.0)]),
}


def boom(name):
    seed, colour, (wide, tall), puffs = BOOM[name]
    rnd = kit.rng(seed)
    p = plant_part()
    roots(p, rnd, 9, wide * 1.25, 0.32, 0.13, "flesh_stem_boom_root", start=wide * 0.6)
    stump = Limb([(0.0, 0.0, -0.06), (0.0, 0.0, tall * 0.35), (0.02, 0.0, tall * 0.7), (0.0, 0.0, tall)],
                 [wide, wide * 0.93, wide * 0.8, wide * 0.55], segs=16, steps=2, lumpy=0.12, seed=seed, swell=0.4)
    stump.draw(p, lambda t: "flesh_stem_boom_root" if t < 0.17 else "flesh_stem_boom" if t < 0.72 else "flesh_stem_boom_pale")
    for _ in range(34):
        at, out = stump.skin(rnd.uniform(0.2, 0.9), rnd.uniform(0, TAU), -0.02)
        spike(p, at, out + Vector((0.0, 0.0, 0.3)), rnd.uniform(0.07, 0.13), 0.055, "flesh_stem_boom_pale", 4)
    z = tall * 0.86
    for i, (r, h, x, y) in enumerate(puffs):
        top = i == len(puffs) - 1
        shade, under = ("_top", "") if top else ("_low", "_low") if i == 0 else ("", "_low")
        _puff(p, Vector((x, y, z)), r, h, top, ["flesh_bloom_%s%s" % (colour, s) for s in (under, shade)], rnd)
        z += h * 0.8
    return p


def _puff(p, foot, r, h, crater, mats, rnd):
    """One ball, wider than high, ribbed as a pumpkin is, with a fur of spines; with `crater` its top is drawn in. `mats`:
    the material of its underside and the rest's."""
    under, mat = mats
    segs = 20
    sides = [(0.3, 0.02), (0.72, 0.06), (0.96, 0.27), (1.0, 0.5), (0.93, 0.74), (0.74, 0.92)]
    sides += [(0.5, 1.0), (0.3, 0.97), (0.18, 0.8)] if crater else [(0.4, 0.98)]
    phase = rnd.uniform(0, TAU)
    ribs = rnd.choice((5, 6, 7))

    def at(share, height, a):
        w = r * share * (1.0 + 0.05 * math.cos(ribs * a + phase) * min(1.0, share))
        return foot + Vector((w * math.cos(a), w * math.sin(a), h * height))

    rings = [[at(s, q, TAU * k / segs) for k in range(segs)] for s, q in sides]
    loft(p, rings, lambda i, _k: under if i < 2 else mat, start=foot, end=foot + Vector((0.0, 0.0, h * (0.62 if crater else 1.0))))
    # Spines in rows, each row set off from the one below, pointing out from the ball's middle.
    middle = foot + Vector((0.0, 0.0, h * 0.45))
    for share, height, count in ((0.88, 0.17, 14), (0.985, 0.36, 18), (0.985, 0.6, 18), (0.86, 0.82, 15), (0.62, 0.96, 10)):
        off = rnd.uniform(0, TAU)
        for k in range(count):
            q = at(share, height, off + TAU * (k + rnd.uniform(-0.25, 0.25)) / count)
            out = (q - middle).normalized()
            spike(p, q - out * 0.015, out, rnd.uniform(0.09, 0.15), 0.045, under if height < 0.3 else mat, 4)


# ---------------------------------------------------------------------------------------------
# Sunnycomb: lumpy columns full of holes, a crown of yellow cups on each and a few down their sides.

@model("sunnycomb")
def sunnycomb():
    """Sunnycomb: a pale porous column that leans and bends, a shorter one beside it and a knob at its foot, all crowned
    with bright yellow cups."""
    rnd = kit.rng(7)
    p = plant_part()
    comb, foot = "flesh_stem_comb", "flesh_stem_comb_foot"
    columns = [
        Limb([(0.05, 0.0, -0.08), (0.12, 0.05, 0.9), (-0.1, 0.1, 2.0), (-0.12, 0.05, 3.1), (0.12, 0.05, 4.1), (0.16, 0.05, 4.5)],
             [0.56, 0.46, 0.4, 0.33, 0.37, 0.36], segs=13, steps=4, lumpy=0.3, seed=2, swell=0.4),
        Limb([(-0.1, 0.0, 0.5), (0.42, -0.12, 1.2), (0.72, -0.15, 2.0), (0.78, -0.12, 2.55)],
             [0.32, 0.3, 0.25, 0.26], segs=10, steps=3, lumpy=0.2, seed=4, swell=0.4),
        Limb([(-0.46, -0.25, -0.05), (-0.55, -0.3, 0.4), (-0.6, -0.32, 0.72)], [0.36, 0.3, 0.24], segs=9, steps=2, lumpy=0.2,
             seed=6, swell=0.4),
    ]
    for c in columns:
        c.draw(p, lambda t, c=c: foot if c.at(t)[0].z < 0.5 else comb)
    # Holes, more of them than the bake could draw.
    for c, count in zip(columns, (150, 52, 20)):
        for _ in range(count):
            at, out = c.skin(rnd.uniform(0.05, 0.93), rnd.uniform(0, TAU), 0.008)
            disc(p, at, out, rnd.uniform(0.045, 0.09), "flesh_stem_comb_hole", 5, rnd.uniform(0.65, 1.0))
    # The crowns, set on the round tip by the golden angle, and cups on their own lower down.
    for c, count, size in zip(columns, (27, 15, 8), (0.115, 0.095, 0.08)):
        q, along, across, up, r = c.at(1.0)
        for i in range(count):
            t = (i + 0.5) / count
            a = i * 2.39996
            lean = 1.75 * math.sqrt(t)  # from the very top to a little under the rim
            out = along * math.cos(lean) + (across * math.cos(a) + up * math.sin(a)) * math.sin(lean)
            cup(p, q + out * (r * (1.02 if lean > 0.6 else 0.86)), out, size * rnd.uniform(0.85, 1.2), "flesh_bloom_sunny",
                "flesh_bloom_sunny_well")
    for c, places in ((columns[0], ((0.42, 0.5), (0.46, 1.2), (0.44, 4.0), (0.72, 2.6), (0.75, 5.5), (0.2, 3.6))),
                      (columns[1], ((0.55, 5.0), (0.7, 1.0)))):
        for t, a in places:
            at, out = c.skin(t, a, -0.02)
            cup(p, at, out, 0.1, "flesh_bloom_sunny", "flesh_bloom_sunny_well")
    return p


# ---------------------------------------------------------------------------------------------
# Hairyclubnub: trunks winding up out of the ground, arms that arch over and end in a club hung with long hair.

@model("hairyclubnub")
def hairyclubnub():
    """Hairyclubnub: thick brown coils up from crooked roots, arms that arch over and hang, wine-red nubs in clusters
    along them, and from the club at each arm's end long blue-white hair."""
    rnd = kit.rng(19)
    p = plant_part()
    bark, root = "flesh_stem_club", "flesh_stem_club_root"
    roots(p, rnd, 7, 1.25, 0.5, 0.17, root)

    def limb(points, radii, segs, seed):
        return Limb(taller(points, 1.07), radii, segs=segs, steps=2, lumpy=0.16, seed=seed)

    coils = [
        limb([(0.3, 0.0, -0.05), (0.4, 0.2, 0.8), (-0.05, 0.35, 1.5), (-0.4, 0.05, 2.2), (-0.1, -0.15, 2.9), (0.15, 0.05, 3.6)],
             [0.3, 0.27, 0.25, 0.22, 0.2, 0.18], 7, 1),
        limb([(-0.3, -0.05, -0.05), (-0.42, -0.25, 0.8), (0.05, -0.3, 1.5), (0.4, 0.05, 2.2), (0.2, 0.25, 2.9)],
             [0.3, 0.27, 0.24, 0.21, 0.18], 7, 2),
        limb([(0.0, 0.3, -0.05), (-0.3, 0.32, 0.9), (-0.35, -0.05, 1.7)], [0.23, 0.2, 0.15], 6, 3),
    ]
    arms = [
        limb([(0.1, 0.0, 3.4), (0.15, 0.1, 4.3), (0.6, 0.15, 5.0), (1.15, 0.1, 5.0), (1.35, 0.05, 4.5)],
             [0.17, 0.16, 0.15, 0.14, 0.13], 6, 4),
        limb([(-0.05, -0.1, 3.1), (-0.5, -0.15, 3.8), (-1.1, -0.1, 4.05), (-1.5, 0.0, 3.7), (-1.55, 0.05, 3.2)],
             [0.17, 0.16, 0.15, 0.14, 0.13], 6, 5),
        limb([(0.3, 0.2, 2.6), (0.75, 0.4, 3.1), (1.3, 0.45, 3.2), (1.65, 0.3, 2.8), (1.65, 0.25, 2.4)],
             [0.16, 0.15, 0.14, 0.13, 0.12], 6, 6),
        limb([(0.0, -0.2, 1.6), (-0.4, -0.7, 2.3), (-0.85, -1.05, 2.4), (-1.05, -1.2, 1.95)],
             [0.16, 0.14, 0.13, 0.12], 6, 7),
        limb([(-0.1, 0.1, 3.2), (-0.35, 0.7, 3.9), (-0.45, 1.2, 4.1), (-0.5, 1.45, 3.7)],
             [0.15, 0.14, 0.13, 0.12], 6, 8),
        limb([(0.2, -0.1, 1.5), (0.7, -0.55, 1.9), (1.1, -0.85, 1.8), (1.2, -0.95, 1.4)],
             [0.15, 0.13, 0.12, 0.11], 6, 9),
    ]
    for c in coils:
        c.draw(p, lambda t: root if t < 0.22 else bark)
    for a in arms:
        a.draw(p, bark, tip=0.4)
    for c, bunches in [(c, 4) for c in coils] + [(a, 3) for a in arms]:
        for i in range(bunches):
            t = 0.2 + 0.65 * (i + rnd.uniform(0.0, 0.5)) / bunches
            a = rnd.uniform(0, TAU)
            for _ in range(3):
                at, out = c.skin(t + rnd.uniform(-0.05, 0.05), a + rnd.uniform(-0.6, 0.6))
                r = rnd.uniform(0.07, 0.1)
                ball(p, at + out * (r * 0.4), out, 2 * r, r, "flesh_stem_nub", segs=4, rings=3)
    for a in arms:
        _hair(p, a.path[-1], a.frames[-1][0], rnd)
    return p


def _hair(p, at, way, rnd):
    """A club and its hair: thin ribbons that spread a little and hang, paler towards their ends."""
    ball(p, at + way * 0.06, way, 0.42, 0.21, "flesh_bloom_club", segs=8, rings=4, ribs=0.12)
    count = 16
    for i in range(count):
        a = i * 2.39996
        out = 0.17 * math.sqrt((i + 0.5) / count)
        d = Vector((math.cos(a), math.sin(a), 0.0))
        q = at + way * 0.16 + d * out
        length = rnd.uniform(0.6, 1.05)
        spread = rnd.uniform(0.6, 1.5) * out + 0.05
        points = [q, q + d * (spread * 0.7) - Vector((0.0, 0.0, length * 0.45)), q + d * spread - Vector((0.0, 0.0, length))]
        Limb(points, [0.045, 0.036, 0.008], segs=3, steps=1, flat=0.5).draw(
            p, lambda t: "flesh_bloom_hair" if t < 0.5 else "flesh_bloom_hair_tip", tip=0)


# ---------------------------------------------------------------------------------------------
# Slipstack: a thick cluster of tubes, the tallest in the middle.

@model("slipstack")
def slipstack():
    """Slipstack: a cluster about as wide as it is high of thick violet tubes, paler towards their ends. The tall ones in
    the middle are shut with glossy slate-blue domes, the short ones round them are open, dark inside."""
    rnd = kit.rng(23)
    p = plant_part()
    count = 31
    for i in range(count):
        t = i / (count - 1)
        a = i * 2.39996 + rnd.uniform(-0.25, 0.25)
        far = 0.16 + 0.86 * math.sqrt(t) * rnd.uniform(0.9, 1.05)
        tall = between([5.5, 4.8, 3.75, 2.55, 1.55, 0.85], t) * rnd.uniform(0.85, 1.12)
        r = between([0.25, 0.24, 0.215, 0.2, 0.185], t) * rnd.uniform(0.92, 1.12)
        lean = 0.09 * tall * (0.4 + far)
        x, y = math.cos(a) * far, math.sin(a) * far
        points = [(x * 0.9, y * 0.9, -0.08), (x * 1.02, y * 1.02, tall * 0.45),
                  (x + math.cos(a) * lean, y + math.sin(a) * lean, tall)]
        tube = Limb(points, [r * 1.08, r, r * 0.92, r * 0.9], segs=8, steps=3, lumpy=0.13, seed=rnd.random(), swell=0.3)
        height = [q.z for q in tube.path]
        tube.draw(p, lambda s, h=height: _slip_shade(between(h, s), tall), tip=0)
        for _ in range(2):  # blue spots
            at, out = tube.skin(rnd.uniform(0.35, 0.95), a + rnd.uniform(-1.2, 1.2), 0.01)
            disc(p, at, out, rnd.uniform(0.03, 0.055), "flesh_bloom_slip_dome", 5)
        q, along, _, _, r = tube.at(1.0)
        if t > 0.55 and i % 3:  # an open pipe: its lip, and the dark inside
            u = along.orthogonal().normalized()
            v = along.cross(u)
            ring = [[q + along * (h * r) + (u * math.cos(TAU * k / 8) + v * math.sin(TAU * k / 8)) * (s * r) for k in range(8)]
                    for s, h in ((1.0, -0.1), (1.16, 0.12), (0.72, 0.2))]
            loft(p, ring, "flesh_stem_slip_top")
            disc(p, q + along * (0.12 * r), along, 0.8 * r, "flesh_stem_slip_well", 8)
        else:
            ball(p, q, along, 1.5 * r, 0.97 * r, "flesh_bloom_slip_dome", segs=8, rings=4)
    return p


def _slip_shade(z, tall):
    """A tube's material at height `z`: the cluster is dark at its foot, each tube pale at its end."""
    if z > tall - 0.5 and z > 1.2:
        return "flesh_stem_slip_top"
    return "flesh_stem_slip_foot" if z < 2.0 else "flesh_stem_slip"


# ---------------------------------------------------------------------------------------------
# Stingfrond: a scaly stalk with frilled collars under a fountain of glassy tendrils that glow.

@model("stingfrond")
def stingfrond():
    """Stingfrond: a grey-green stalk on star-shaped roots, two frilled collars round it, and long thin blue-white
    tendrils that arch out of its head and droop. The tendrils are a part of their own, `anim_glow_on`: they shine
    always, faintly, as Factorio's light picture of them does (draw_as_light), and it shows as it gets dark."""
    rnd = kit.rng(47)
    p = plant_part()
    glow = plant_part("anim_glow_on")
    stem, foot, frill = "flesh_stem_sting", "flesh_stem_sting_root", "flesh_stem_sting_frill"
    roots(p, rnd, 6, 1.0, 0.35, 0.17, foot)
    stalk = Limb([(0.0, 0.0, -0.05), (0.08, 0.02, 0.6), (0.0, 0.05, 1.2), (-0.12, 0.05, 1.85), (-0.08, 0.05, 2.4)],
                 [0.3, 0.24, 0.23, 0.2, 0.24], segs=9, steps=4, lumpy=0.2, seed=12, swell=0.25)
    stalk.draw(p, lambda t: foot if t < 0.1 else stem)
    for _ in range(46):  # scales
        at, out = stalk.skin(rnd.uniform(0.1, 0.97), rnd.uniform(0, TAU), -0.02)
        spike(p, at, out + Vector((0.0, 0.0, 0.7)), rnd.uniform(0.09, 0.16), 0.06, frill if rnd.random() < 0.4 else stem)
    for t, count, reach in ((0.36, 9, 0.42), (0.62, 10, 0.46), (0.93, 9, 0.34)):  # collars
        for k in range(count):
            a = TAU * (k + rnd.uniform(-0.2, 0.2)) / count
            at, out = stalk.skin(t + rnd.uniform(-0.015, 0.015), a, -0.05)
            far = reach * rnd.uniform(0.75, 1.15)
            Limb([at, at + out * (far * 0.6) + Vector((0.0, 0.0, 0.08)), at + out * far + Vector((0.0, 0.0, rnd.uniform(0.1, 0.3)))],
                 [0.1, 0.12, 0.03], segs=4, steps=1, flat=0.35, wide=out.cross(Vector((0.0, 0.0, 1.0)))).draw(p, frill, tip=0.4)
    head = stalk.path[-1]
    ball(glow, head + Vector((0.0, 0.0, 0.12)), (0.0, 0.0, 1.0), 0.5, 0.24, "flesh_cyan", segs=8, rings=4, ribs=0.15)
    count = 19
    for k in range(count):
        a = k * 2.39996
        d = Vector((math.cos(a), math.sin(a), 0.0))
        far = rnd.uniform(0.85, 1.6)
        rise = rnd.uniform(0.3, 0.75)
        fall = rnd.uniform(0.4, 1.25)
        up = Vector((0.0, 0.0, 1.0))
        Limb([head + d * 0.08 + up * 0.15, head + d * (far * 0.4) + up * (0.2 + rise), head + d * (far * 0.8) + up * (0.1 + rise * 0.6),
              head + d * far - up * (fall * 0.5), head + d * (far * 1.04) - up * fall],
             [0.055, 0.05, 0.04, 0.028, 0.01], segs=4, steps=2).draw(glow, "flesh_cyan", tip=0)
        if k % 2:  # every second one forks
            q = head + d * (far * 0.62) + up * (0.12 + rise * 0.85)
            e = Vector((math.cos(a + 0.6), math.sin(a + 0.6), 0.0))
            Limb([q, q + e * (far * 0.3) - up * 0.05, q + e * (far * 0.42) - up * (fall * 0.7)], [0.035, 0.028, 0.009], segs=3,
                 steps=2).draw(glow, "flesh_cyan", tip=0)
    return [p, glow]


for _names, _grow in ((YUMAKO, yumako), (JELLY, jelly), (BOOM, boom)):
    for _name in _names:
        model(_name)(lambda n=_name, g=_grow: g(n))
