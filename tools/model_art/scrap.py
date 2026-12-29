"""Fulgora's scrap on the ground (`scrap`), in four shapes: broken plates, troughs, pipes and hoods lying over each other.

    python tools/model_art/scrap.py [--out FOLDER] [names]

Factorio's heaps are mostly dark iron, with a few plates still in their old blue or red paint and some rust; on average
60, 55, 56. They look coloured because the colours are clean: so there is no baked rust, dirt or wear over ours, and they
are only a tenth metal, or they would mirror the violet sky. Our own shapes and pattern; nothing of a picture is in them.
`-1` to `-3` are drawn beside the plain one by where the tile is (model_library.gd pick_variant).

A file with a picture of its own in a "pbr" pack keeps its own look, so model_library.gd's class "scrap" (rust, dust and
bright metal edges for models without one) doesn't reach these.
"""
from __future__ import annotations

from math import cos, sin, tau
from pathlib import Path
import sys

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from planet_stone import Stone, ball, block, command, loft, outline, outward, plate, rgb, ring, turn  # noqa: E402

BLUE, RED, ORANGE, RUST = rgb("3f62b0"), rgb("862a2c"), rgb("b5521f"), rgb("7a3a1c")
IRON, SOOT, STEEL, INLAY = rgb((52, 56, 55)), rgb((33, 34, 35)), rgb((128, 128, 126)), rgb((198, 174, 116))
MEAN = rgb((60, 55, 56))  # what Factorio's heaps are on average, seen from above
SEEDS = {"scrap": 901, "scrap-1": 917, "scrap-2": 926, "scrap-3": 940}


def worn(points, faces, face, edge, corners):
    """A plate()'s colours: its face, a paler upper rim where the paint has gone, and dark underneath."""
    colours = np.broadcast_to(face, points.shape).copy()
    colours[:corners] = face * .45
    colours[corners:2 * corners] = edge
    colours[3 * corners] = face * .4  # (the middle of the underside)
    return colours


def sheet(length, radius, angle, thick):
    """A bent piece of plate along x, open downwards."""
    a = np.linspace(-angle / 2, angle / 2, 6)
    bow = lambda r, x: np.stack((np.full(6, x), r * np.cos(a) - radius * cos(angle / 2), r * np.sin(a)), axis=1)
    points = np.concatenate((bow(radius, -length / 2), bow(radius, length / 2), bow(radius - thick, -length / 2), bow(radius - thick, length / 2)))
    faces = []
    for k in range(5):
        a0, b0, c0, d0 = k, k + 6, k + 12, k + 18
        faces += [(a0, a0 + 1, b0), (a0 + 1, b0 + 1, b0), (c0, d0, c0 + 1), (c0 + 1, d0, d0 + 1),
                  (a0, c0, a0 + 1), (a0 + 1, c0, c0 + 1), (b0, b0 + 1, d0), (b0 + 1, d0 + 1, d0)]
    for k, side in ((0, 1), (5, -1)):
        q = [(k, k + 6, k + 12), (k + 6, k + 18, k + 12)]
        faces += q if side > 0 else [f[::-1] for f in q]
    return points, np.array(faces)


def pipe(length, radius, hole, n=8):
    """A pipe standing on y = 0."""
    a = np.arange(n) * tau / n
    skin, faces = loft(np.array((ring(a, radius, 0.), ring(a, radius, length), ring(a, hole, length), ring(a, hole, length * .55))))
    colours = np.concatenate((np.full(2 * n, .85), np.full(n, 1.15), np.full(n + 1, .35)))
    return skin, faces, colours


def heap(name):
    stone = Stone(name, crease=.75, density=1.2)
    rng = np.random.default_rng(SEEDS[name])
    dark = []  # which triangles are iron: their brightness makes the average right

    def put(points, faces, colours, at, yaw, tilt=0., roll=0., iron=False):
        points = turn(points, yaw, tilt, roll)
        points = points + (at[0], at[1] - min(0., points[:, 1].min()) * .8, at[2])  # sunk a little where it leans
        stone.add((points, faces), colours, "scrap")
        dark.extend([iron] * len(faces))

    def spot(i, n, near, far):
        a = (i + rng.uniform(-.3, .3)) * tau / n + spin
        d = rng.uniform(near, far)
        return d * cos(a), d * sin(a) * .95

    spin = rng.uniform(0, tau)
    # Iron below: hoods, bent sheets, blocks and pipes.
    for i in range(10):
        x, z = spot(i * 3, 10, .06, .60)
        colour = (IRON, SOOT, IRON, SOOT * 1.2)[i % 4] * rng.uniform(.85, 1.2)
        yaw = rng.uniform(0, tau)
        kind = (i + SEEDS[name]) % 4
        if kind == 0:
            points, faces = sheet(rng.uniform(.30, .48), rng.uniform(.11, .17), rng.uniform(2., 2.8), .02)
            shade = np.where(np.arange(24) < 12, 1., .5)[:, None]
            put(points, faces, np.clip(colour * shade * np.repeat([1.25, 1., 1., 1.], 6)[:, None], 0, 1), (x, 0., z), yaw, 0., rng.uniform(-.25, .25), True)
        elif kind == 1:
            points, faces = plate(outline(rng, 6, rng.uniform(.34, .52), rng.uniform(.26, .38), .15), rng.uniform(.06, .12), .02)
            put(points, faces, worn(points, faces, colour, STEEL * .7, 6), (x, 0., z), yaw, rng.uniform(-.3, .3), rng.uniform(-.3, .3), True)
        elif kind == 2:
            points, faces, shade = pipe(rng.uniform(.12, .26), rng.uniform(.055, .09), .045)
            put(points, faces, np.clip(colour * shade[:, None], 0, 1), (x, .03, z), yaw, rng.uniform(.9, 1.4) * (1 if i % 2 else -1), 0., True)
        else:
            points, faces = ball(2)
            keep = points[faces][:, :, 1].max(axis=1) > .05
            r = rng.uniform(.10, .15)
            put(np.maximum(points, (-9, 0, -9)) * (r, r * .8, r), faces[keep], np.clip(colour * (.8 + .5 * np.maximum(points[:, 1:2], 0)), 0, 1),
                (x, 0., z), yaw, rng.uniform(-.3, .3), 0., True)
    # A rusty trough.
    x, z = spot(1, 5, .25, .45)
    yaw, tilt, roll = rng.uniform(0, tau), rng.uniform(-.2, .2), rng.uniform(-.2, .2)
    long, wide = rng.uniform(.30, .38), rng.uniform(.19, .25)
    rusty = (RUST, RUST * .8 + ORANGE * .2)[SEEDS[name] % 2]
    for (px, pz), (sx, sz), h in (((0, 0), (long, wide), .02), ((0, wide / 2), (long, .025), .10), ((0, -wide / 2), (long, .025), .10),
                                  ((long / 2, 0), (.025, wide), .10), ((-long / 2, 0), (.025, wide), .10)):
        rect = np.array(((sx, -sz), (-sx, -sz), (-sx, sz), (sx, sz))) / 2
        points, faces = plate(rect, h)
        put(turn(points + (px, 0, pz), 0.), faces, np.clip(rusty * np.where(points[:, 1:2] > h / 2, 1.15, .6), 0, 1), (x, .06, z), yaw, tilt, roll)
    # The plates on top, flat: two blue, one red, one rusty, the rest bare.
    count = 6 if SEEDS[name] % 3 else 5
    for i in range(count):
        x, z = spot(i, count, .12, .56)
        long = rng.uniform(.20, .45)
        wide = min(long, rng.uniform(.20, .32))
        colour, bare = ((BLUE, False), (IRON, True), (RED, False), (BLUE, False), (RUST, False), (SOOT, True))[i]
        if colour is RUST:
            wide *= .55
        elif not bare:
            long, wide = long * .8, wide * .8
        corners = outline(rng, 6, long, wide, .14)
        thick = .035
        points, faces = plate(corners, thick, .012)
        edge = colour * 1.3 if colour is RUST else STEEL * .8
        at, yaw = (x, .10 + .035 * i * rng.uniform(.5, 1.), z), rng.uniform(0, tau)
        tilt, roll = rng.uniform(-.38, .38), rng.uniform(-.38, .38)
        put(points, faces, np.clip(worn(points, faces, colour, edge, 6), 0, 1), at, yaw, tilt, roll, bare)
        if i in (0, 2, 3):  # an inlaid band across, plain and straight
            b = rng.uniform(0, tau)
            across = np.array((cos(b), sin(b)))
            side = np.array((-across[1], across[0])) * .014
            off = side / .014 * rng.uniform(-.04, .04)
            reach = .5 * .80 * min(long, wide)
            band = np.array([across * reach + off + side, across * reach + off - side, -across * reach + off - side, -across * reach + off + side])
            band = np.insert(band, 1, thick + .003, axis=1)
            low = turn(points, yaw, tilt, roll)[:, 1].min()
            strip = turn(band, yaw, tilt, roll) + (at[0], at[1] - min(0., low) * .8, at[2])
            quad = np.array(((0, 1, 2), (0, 2, 3)))
            if outward(strip[quad])[0][0, 1] < 0:
                quad = quad[:, ::-1]
            stone.add((strip, quad), INLAY, "scrap")
            dark.extend([False] * 2)
    for i in range(7):  # crumbs
        x, z = spot(i, 7, .45, .74)
        r = rng.uniform(.02, .045)
        points, faces = block(rng, 7, np.array((1.3, .6, 1.)) * r)
        colour, iron = ((SOOT, True), (IRON, True), (RUST, False))[i % 3]
        put(points, faces, colour * rng.uniform(.8, 1.3), (x, 0., z), 0., 0., 0., iron)
    return balanced(stone, np.array(dark))


def balanced(stone, dark):
    """The iron made as bright as it takes for the heap's average, seen from above, to be Factorio's."""
    tris, colours = stone.all()
    n, size = outward(tris)
    seen = np.where(n[:, 1] > .2, size * n[:, 1], 0.)[:, None]
    flat = colours.mean(axis=1) * seen
    k = (MEAN * seen.sum() - flat[~dark].sum(axis=0)) / flat[dark].sum(axis=0)
    if not (.5 < k.min() and k.max() < 1.8):
        raise ValueError("too much or too little paint: the iron would have to be %s times as bright" % k.round(2))
    colours[dark] *= k
    stone._put(tris, np.clip(colours, 0., 1.), stone._kinds)
    stone.drop_below(.002)
    return stone


def _ground(stone):
    """Its foot on the ground, its middle over the origin, as wide as the heap it replaces."""
    lo, hi = stone.bounds()
    stone.fit(1.50, min(.34, hi[1]), 1.38, .02)
    return stone


BUILDERS = {name: (lambda name=name: _ground(heap(name))) for name in SEEDS}

if __name__ == "__main__":
    command(__doc__, BUILDERS)
