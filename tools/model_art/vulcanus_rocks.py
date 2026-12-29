"""Vulcanus: the chimneys, the craters, the slag rocks (cold and hot) and the ground's calcite and tungsten ore.

    python tools/model_art/vulcanus_rocks.py [--out FOLDER] [names]

Colours and proportions follow Factorio's pictures of them under white light: near-black brown walls that melt ran down,
sulfur only on the top sixth of the working chimneys, two low craters with a dark hole, grey-black slag in crusts and
flakes. Our own shapes; nothing of a picture is in them. `-1` beside a name is a second shape, which the client gives to
half of them by where they stand (model_library.gd pick_variant).

The ores' shapes are tools/models/nature/rocks.py's (`splinters`, `slabs`), dressed here in the kit's grain.
"""
from __future__ import annotations

from math import cos, radians, sin, tau
from pathlib import Path
import sys

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from planet_stone import (FOUNDRY, Stone, ball, blend, block, command, cut, linear, loft, noise, outward, rgb, ring, rough, srgb,  # noqa: E402
                          step, surface_from, turn)

# Width, height over the ground, depth in tiles. The tall chimneys' and the rocks' ground is what it was; the rocks are 0.55 of
# their width high, the two craters low.
SHAPES = {
    "vulcanus-chimney": (2.52, 3.92, 2.36), "vulcanus-chimney-faded": (3.52, 4.34, 3.26),
    "vulcanus-chimney-cold": (2.78, 3.76, 2.66), "vulcanus-chimney-short": (1.84, .50, 1.86),
    "vulcanus-chimney-truncated": (2.87, .90, 2.61),
    "big-volcanic-rock": (2.76, 1.52, 2.38), "huge-volcanic-rock": (3.63, 2.00, 3.37),
}

VALLEY, WALL, RIDGE = rgb((45, 35, 33)), rgb((60, 47, 43)), rgb((78, 63, 57))
BAKED = rgb((104, 66, 44))  # the wall under the sulfur
HOLE = rgb((12, 9, 9))
# What lies on the lip of a chimney, bright and in the shade.
LIPS = {"vulcanus-chimney": ((222, 178, 46), (150, 104, 26)), "vulcanus-chimney-faded": ((206, 186, 122), (138, 112, 66)),
        "vulcanus-chimney-cold": ((142, 126, 112), (92, 78, 70))}
SLAG, SLAG_TOP, SLAG_LOW, PIT = rgb((68, 66, 70)), rgb((96, 91, 93)), rgb((46, 43, 46)), rgb((20, 18, 20))
EMBER, CHARRED = rgb((150, 24, 8)), rgb((66, 24, 20))
LAVA = ([.82, .030, .005], 1.2)  # a deep red, and how strongly it shines

RUNNELS = 9
ACROSS = 3  # points a runnel: its ridge and its two sides


def _wall(rng, levels, radii, depth, wander=.16, runnels=RUNNELS):
    """Rings of a wall with runnels: where each point stands round the axis, how far out, and how deep in a runnel it is
    (0 on the ridge, 1 in the valley). The points follow their runnel as it wanders, so its edge stays sharp."""
    n = runnels * ACROSS
    start = (np.arange(runnels) + rng.uniform(-.2, .2, runnels)) * tau / runnels
    phase = rng.uniform(0, tau, (2, runnels))
    angles, out, deep = [], [], []
    for t, r in zip(levels, radii):
        ridge = start + wander * np.sin(phase[0] + 4.2 * t) + .5 * wander * np.sin(phase[1] + 9.1 * t)
        gap = np.mod(np.roll(ridge, -1) - ridge, tau)
        a = np.stack((ridge, ridge + gap * .34, ridge + gap * .6), axis=1).reshape(-1)
        d = np.tile([0., .72, 1.], runnels)
        weight = np.repeat(.65 + .35 * np.sin(phase[1] + 6. * t), ACROSS)
        angles.append(a)
        out.append(r - depth(t) * d * weight)
        deep.append(d * weight)
    return np.array(angles), np.array(out), np.array(deep), n


def _foot(stone, rng, count, radius, size, kind="runnel"):
    """Low lumps of melt round the foot, half in the ground."""
    for i in range(count):
        a = (i + rng.uniform(-.3, .3)) * tau / count
        r = size * rng.uniform(.6, 1.15)
        points, faces = ball(2)
        points = points * (1 + .22 * rough(points * 1.4, rng.integers(1 << 20)))[:, None] * (r, r * rng.uniform(.25, .42), r * .8)
        points = turn(points * (1.5, 1., 1.), a + rng.uniform(-.3, .3)) + (radius * cos(a), 0., -radius * sin(a))
        shade = step(-.1, r * .5, points[:, 1])
        stone.add((points, faces), blend(np.broadcast_to(VALLEY, points.shape), WALL, shade), kind)


def _chimney(name, seed):
    """A leaning cone with a wide ragged foot: 12 rings with nine runnels, its axis bent six to ten degrees, a jagged lip
    and a black mouth."""
    plain = name.removesuffix("-1")
    stone = Stone(name, crease=.62, density=.55)
    rng = np.random.default_rng(seed)
    levels = np.array([0., .045, .10, .17, .26, .36, .47, .58, .69, .80, .90, 1.])
    # The cone, and the skirt it stands in: 1.35 times as wide as the cone's own foot.
    radii = .118 + .190 * (1 - levels) ** 1.2 + .108 * np.exp(-levels / .085)
    angles, out, deep, n = _wall(rng, levels, radii, lambda t: .046 * (1. - .62 * t))
    lean, bend = rng.uniform(0, tau), np.tan(radians(rng.uniform(6., 10.)))
    seeds = rng.integers(1 << 20, size=4)
    rings = []
    for t, a, r in zip(levels, angles, out):
        p = ring(a, r, t)
        r = r * (1 + .13 * rough(p * (1, .45, 1), seeds[0], 8.)) * (1 + .20 * np.exp(-t / .07) * rough(ring(a, 1., 0.), seeds[1], 1.7, 2))
        c = bend * t ** 1.8
        rings.append(ring(a, r, t, (c * cos(lean), -c * sin(lean))))
    # The lip: teeth of crust, higher on the side the chimney leans away from.
    a = angles[-1]
    teeth = .5 + .5 * noise(ring(a, 2.1, 0.), seeds[2])
    rings[-1][:, 1] += -.055 + .085 * teeth + .02 * np.cos(a - lean + 3.1)
    c = bend * np.array((cos(lean), sin(lean)))
    lip = rings[-1]
    middle = np.array((c[0], 0., -c[1]))
    into = lambda k, y: (lip - middle) * (k, 0., k) + middle + np.stack((0 * a, y, 0 * a), axis=1)
    crest = into(.86, lip[:, 1] + .008)
    mouth = into(.66, lip[:, 1] - .028)
    down = into(.52, np.full(n, lip[:, 1].min() - .35 * .25))
    shape = loft(np.array(rings), top=False)
    t = np.repeat(levels, n)
    d = deep.reshape(-1)
    grit = .5 * rough(shape[0], seeds[3], 11.)
    colour = blend(np.broadcast_to(RIDGE, (len(t), 3)), WALL, step(0., .5, d + .5 * grit))
    colour = blend(colour, VALLEY, step(.45, 1., d + .4 * grit))
    colour = blend(colour, VALLEY * .92, step(.12, 0., t))
    bright, dull = (rgb(c) for c in LIPS[plain])
    if plain != "vulcanus-chimney-cold":
        colour = blend(colour, BAKED, step(.58, .86, t + .10 * grit) * .75)
    # Only the top sixth, running down a little in the runnels.
    crusted = step(.80, .88, t + .13 * (d - .45) + .05 * np.sin(3 * np.concatenate(angles) + seed) + .07 * grit)
    colour = blend(colour, blend(np.broadcast_to(dull, colour.shape), bright, step(.84, .97, t + .1 * grit)), crusted)
    stone.add(shape, colour, "runnel")
    inner = loft(np.array((lip, crest, mouth, down)))
    paint = np.concatenate((np.broadcast_to(bright, (2 * n, 3)), np.broadcast_to(dull * .55, (n, 3)), np.broadcast_to(HOLE, (n + 1, 3))))
    stone.add(inner, paint, "runnel")
    _foot(stone, rng, 7, .33, .13)
    stone.drop_below(-.004)
    stone.fit(*SHAPES[plain])
    return stone


def _crater(name, seed):
    """A low crater: the short one a cone with a small deep hole, the truncated one a wide bowl with a broken rim."""
    wide = name.endswith("truncated")
    stone = Stone(name, crease=.42, density=.6)
    rng = np.random.default_rng(seed)
    levels = np.array([0., .07, .15, .25, .37, .50, .63, .76, .89, 1.])
    if wide:
        radii = np.interp(levels, (0., .10, .24, .42, .62, .82, 1.), (1., .945, .885, .825, .775, .735, .70))
    else:
        radii = np.interp(levels, (0., .10, .24, .42, .62, .82, 1.), (1., .90, .79, .68, .575, .48, .395))
    angles, out, deep, n = _wall(rng, levels, radii, lambda t: .085 if wide else .07, .10, 13 if wide else 12)
    seeds = rng.integers(1 << 20, size=4)
    rings = []
    for t, a, r in zip(levels, angles, out):
        p = ring(a, r, t * .3)
        r = r * (1 + .045 * rough(p, seeds[0], 6.)) * (1 + .13 * np.exp(-t / .2) * rough(ring(a, 1., 0.), seeds[1], 1.9, 2))
        rings.append(ring(a, r, t))
    a = angles[-1]
    broken = rough(ring(a, 1.5, 0.), seeds[2], 1., 2)
    rings[-1][:, 1] += (.17 if wide else .12) * broken
    rings[-2][:, 1] += (.06 if wide else .04) * broken
    lip = rings[-1]
    into = lambda k, y: np.stack((lip[:, 0] * k, y, lip[:, 2] * k), axis=1)
    if wide:
        inner = [lip, into(.90, lip[:, 1] - .03), into(.72, lip[:, 1] * .62), into(.46, np.full(n, .33)), into(.20, np.full(n, .20))]
        shades = [RIDGE, RIDGE, WALL, VALLEY, HOLE]
    else:
        inner = [lip, into(.84, lip[:, 1] - .02), into(.66, lip[:, 1] - .22), into(.52, np.full(n, .10))]
        shades = [RIDGE, WALL, VALLEY * .6, HOLE]
    shape = loft(np.array(rings), top=False)
    t, d = np.repeat(levels, n), deep.reshape(-1)
    grit = .5 * rough(shape[0], seeds[3], 9.)
    colour = blend(np.broadcast_to(RIDGE, (len(t), 3)), VALLEY, step(.1, 1., d + .5 * grit))
    colour = blend(colour, SLAG_TOP * .8, step(.75, 1., t + .2 * grit) * .7)
    stone.add(shape, colour, "runnel")
    hole = loft(np.array(inner))
    paint = np.concatenate([np.broadcast_to(c, (n, 3)) for c in shades] + [HOLE[None]])
    if wide:
        paint = np.clip(paint * (1 + .25 * rough(hole[0], seeds[0], 5.))[:, None], 0., 1.)
    stone.add(hole, paint, "runnel")
    stone.fit(*SHAPES[name])
    return stone


def _crusts(stone, rng, centre, radius, height, layers, columns, lean=0., tilt=.12):
    """A lump of slag in crusts: each layer has a torn edge of its own that stands out over the one below, so there are
    ledges, dark gaps under them and a broken top. Then planes cut it, as if it had cracked while it cooled."""
    s = [int(v) for v in rng.integers(1 << 20, size=7)]
    a = (np.arange(columns) + rng.uniform(-.3, .3, columns)) * tau / columns
    corners = np.sort((np.arange(6) + rng.uniform(-.35, .35, 6)) * tau / 6)
    far = rng.uniform(.74, 1.05, 6)
    plan = np.minimum((far / np.maximum(np.cos(a[:, None] - corners), .05)).min(axis=1), 1.2)  # the nearest of six sides
    way = rng.uniform(0, tau)
    rings, colours = [], []

    def level(y, r, colour, k):
        t = y / height
        p = ring(a, r, 0., (lean * t * cos(way), lean * t * sin(way)))
        # The layers wave, so they run into each other and part again.
        p[:, 1] = y + height / layers * .62 * rough(ring(a, 1.25, k * .9), s[0], 1., 2) * min(1., 2.2 * t)
        rings.append(p)
        colours.append(np.clip(colour * (1 + .24 * rough(p, s[1], 5.))[:, None], 0., 1.))

    for j in range(layers):
        lo, thick = j / layers, 1 / layers
        dome = 1 - ((j + .3) / layers) ** 2.4 * .46
        torn = rng.uniform(-.11, .11, columns) + .20 * rough(ring(a, 1.5, j * 3.1), s[2], 1., 2) + rng.uniform(-.06, .06)
        r = plan * dome * (1 + torn)
        gap = np.maximum(.03, .11 + .13 * noise(ring(a, 1.6, j * 2.3), s[3]))
        low = np.broadcast_to(SLAG_LOW, (columns, 3))
        level((lo + .03 * thick) * height, r - gap, blend(low, PIT, step(.10, .2, gap)), j)
        level((lo + rng.uniform(.4, .6) * thick) * height, r, blend(np.broadcast_to(SLAG, low.shape), SLAG_LOW, step(.3, 0., lo + .1 * noise(ring(a, 2., j), s[4]))), j)
        level((lo + .84 * thick) * height, r - .05 - .05 * rng.random(columns), blend(np.broadcast_to(SLAG_TOP, low.shape), SLAG, rng.random(columns) * .8), j)
    inner = rings[-1]
    middle = inner.mean(axis=0)
    for k in (.72, .38):
        p = middle + (inner - middle) * k * rng.uniform(.88, 1.12, columns)[:, None]
        p[:, 1] = middle[1] + height * (.16 * rough(p, s[5], 3.2, 2) + .04)
        rings.append(p)
        colours.append(np.clip(np.broadcast_to(SLAG_TOP, p.shape) * (.86 + .34 * rough(p, s[1], 4.))[:, None], 0., 1.))
    points, faces = loft(np.array(rings))
    colours = np.concatenate(colours + [SLAG[None]])
    for k in rng.choice(np.arange(columns * 2, len(points) - 1), columns // 4, replace=False):  # holes
        points[k] += (middle - points[k]) * (.22, .16, .22)
        colours[k] = PIT
    planes = [((cos(b), rng.uniform(.25, .9), sin(b)), rng.uniform(.80, .98) * (1 + .15 * height)) for b in rng.uniform(0, tau, 2)]
    points = cut(points, planes)
    points[:, (0, 2)] *= radius
    points = turn(points, 0., rng.uniform(-tilt, tilt), rng.uniform(-tilt, tilt)) + (centre[0], 0., centre[1])
    stone.add((points, faces), colours, "clinker")


def _slag(name, seed):
    """A heap of five to seven such lumps, wide and low, with crumbs round it. The hot one is the same rock with a few
    thin cracks at its foot."""
    hot = "-hot" in name
    plain = name.replace("-hot", "")
    base = plain.removesuffix("-1")
    huge = base.startswith("huge")
    stone = Stone(name, crease=.76, density=.6)
    rng = np.random.default_rng(seed)
    _crusts(stone, rng, (0., 0.), .80, .92, 4, 24 if huge else 22, .12, .10)
    lumps = 5 if huge else 4
    for i in range(lumps):
        a = (i + rng.uniform(-.28, .28)) * tau / lumps
        size = rng.uniform(.30, .50)
        away = 1. - size * rng.uniform(.7, 1.)
        _crusts(stone, rng, (away * cos(a), away * sin(a) * .92), size, size * rng.uniform(.8, 1.5), 2, 10, .10, .34)
    for i in range(8 if huge else 6):
        a = (i + rng.uniform(-.4, .4)) * tau / 8
        size = rng.uniform(.05, .11)
        points, faces = block(rng, 8, np.array((1., .6, .8)) * size)
        away = rng.uniform(.98, 1.08)
        stone.add((points + (cos(a) * away, size * .25, sin(a) * away * .92), faces), SLAG_LOW * rng.uniform(.9, 1.35), "clinker")
    stone.drop_below(.004)
    stone.fit(*SHAPES[base])
    if hot:
        _cracks(stone, np.random.default_rng(seed + 1), 9 if huge else 7)
    return stone


def _cracks(stone, rng, count):
    """Thin glowing cracks in the lower half, and the stone beside them charred red."""
    tris = stone.all()[0]
    lo, hi = stone.bounds()
    reach = np.maximum(-lo, hi)
    trodden, strips = [], []
    for i in range(count):
        a = (i + rng.uniform(-.3, .3)) * tau / count
        y, path = hi[1] * rng.uniform(.03, .10), []
        for _ in range(7):
            out = np.array((cos(a) * reach[0], 0., sin(a) * reach[2])) * 1.6
            hit = surface_from(tris, out + (0, y, 0), -out)
            if hit is not None and (not path or np.linalg.norm(hit[0] - path[-1][0]) < .42):
                path.append(hit)
            a += rng.uniform(-.13, .13)
            y += hi[1] * rng.uniform(.02, .085)
        if len(path) < 3:
            continue
        rows = []
        for j, (p, n) in enumerate(path):
            along = path[min(j + 1, len(path) - 1)][0] - path[max(j - 1, 0)][0]
            side = np.cross(n, along)
            side /= np.linalg.norm(side)
            wide = (.024 if 0 < j < len(path) - 1 else .003) * rng.uniform(.7, 1.3)
            rows.append((p + n * .012 - side * wide, p + n * .012 + side * wide))
            trodden.append(p)
        points = np.array(rows).reshape(-1, 3)
        faces = [f for j in range(len(rows) - 1) for f in ((2 * j, 2 * j + 2, 2 * j + 1), (2 * j + 1, 2 * j + 2, 2 * j + 3))]
        faces = np.array(faces)
        flat, _ = outward(points[faces])
        towards = np.repeat([n for _, n in path[:-1]], 2, axis=0)
        faces[np.einsum("ij,ij->i", flat, towards) < 0] = faces[np.einsum("ij,ij->i", flat, towards) < 0][:, ::-1]
        strips.append((points, faces))
    trodden = np.array(trodden)
    stone.tint(lambda p, n, c: blend(c, CHARRED, .85 * step(.26, .04, np.linalg.norm(p[:, None] - trodden, axis=2).min(axis=1))))
    for strip in strips:
        stone.add(strip, EMBER, "clinker", glow=LAVA, name="lava_glow")


def _ore(name):
    """The ground's calcite or tungsten ore: the shapes of tools/models/nature/rocks.py, built without Blender."""
    import build_plain
    registry = build_plain.setup()
    heap, _ = build_plain.build(name, registry)
    return dressed(heap, name)


def _vent():
    """The sulfuric acid vent, which has its place among the other vents."""
    import nauvis_rocks_vents
    return nauvis_rocks_vents.build_sulfuric_acid_geyser()


def dressed(heap, name):
    """A plain_geo.Model as a Stone: the same triangles and colours, with the kit's grain."""
    import noblender
    heap._orient()
    stone = Stone(name, crease=.9, density=1.6)
    for f in heap.bm.faces:
        points = np.array([v.co.v for v in f.verts])
        material = heap.materials[f.material_index]
        corners = np.array([f.colors[k] for k in range(len(points))])[:, :3]
        colour = np.clip(srgb(linear(corners) * np.array(material.linear)), 0., 1.)
        faces = noblender._triangles(points, np.array(f.normal.v))
        # rocks.py builds with z up and north along y; glTF has y up and south along z.
        stone.add((points[:, [0, 2, 1]] * (1, 1, -1), np.array(faces)), colour, "splinter", name=name + "-chunk")
    stone.centre()
    return stone


BUILDERS_ALL = {
    "vulcanus-chimney": lambda: _chimney("vulcanus-chimney", 411), "vulcanus-chimney-1": lambda: _chimney("vulcanus-chimney-1", 424),
    "vulcanus-chimney-faded": lambda: _chimney("vulcanus-chimney-faded", 433),
    "vulcanus-chimney-faded-1": lambda: _chimney("vulcanus-chimney-faded-1", 446),
    "vulcanus-chimney-cold": lambda: _chimney("vulcanus-chimney-cold", 455),
    "vulcanus-chimney-cold-1": lambda: _chimney("vulcanus-chimney-cold-1", 468),
    "vulcanus-chimney-short": lambda: _crater("vulcanus-chimney-short", 477),
    "vulcanus-chimney-truncated": lambda: _crater("vulcanus-chimney-truncated", 488),
    "big-volcanic-rock": lambda: _slag("big-volcanic-rock", 511), "big-volcanic-rock-1": lambda: _slag("big-volcanic-rock-1", 523),
    "big-volcanic-rock-hot": lambda: _slag("big-volcanic-rock-hot", 511),
    "big-volcanic-rock-hot-1": lambda: _slag("big-volcanic-rock-hot-1", 523),
    "huge-volcanic-rock": lambda: _slag("huge-volcanic-rock", 611), "huge-volcanic-rock-1": lambda: _slag("huge-volcanic-rock-1", 624),
    "huge-volcanic-rock-hot": lambda: _slag("huge-volcanic-rock-hot", 611),
    "huge-volcanic-rock-hot-1": lambda: _slag("huge-volcanic-rock-hot-1", 624),
    "sulfuric-acid-geyser": _vent, "calcite": lambda: _ore("calcite"), "tungsten-ore": lambda: _ore("tungsten-ore"),
}
# Those that the Foundry pack has as well (build.py; its acid vent is built there by nauvis_rocks_vents.py).
BUILDERS = {name: BUILDERS_ALL[name] for name in ("vulcanus-chimney", "vulcanus-chimney-cold", "vulcanus-chimney-short",
                                                  "vulcanus-chimney-truncated", "huge-volcanic-rock")}

if __name__ == "__main__":
    command(__doc__, BUILDERS_ALL, {name: (FOUNDRY,) for name in (*BUILDERS, "sulfuric-acid-geyser")})
